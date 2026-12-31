//
//  CloudKitDownloadQueue.swift
//  PVLibrary
//
//  Created by AI Assistant
//  Copyright © 2025 Provenance Emu. All rights reserved.
//

import Foundation
import CloudKit
import Combine
import PVLogging
import PVPrimitives
import PVSettings
import Defaults
import RealmSwift
import PVRealm
import RxSwift

/// Manages CloudKit asset downloads with space checking, queuing, and progress tracking
@MainActor
public class CloudKitDownloadQueue: ObservableObject {

    // MARK: - Singleton
    public static let shared: CloudKitDownloadQueue = {
        let queue = CloudKitDownloadQueue(progressTracker: .shared)
        BackgroundServiceRegistry.shared.register(queue)
        return queue
    }()

    // MARK: - Properties
    private let progressTracker: SyncProgressTracker
    private let download: (@MainActor (SyncProgressTracker.QueuedDownload) async throws -> Void)?
    private let maxConcurrentDownloads: Int
    private var activeDownloadTasks: [String: Task<Void, Never>] = [:]
    private var onDemandKeys = Set<String>()
    private var cancellables = Set<AnyCancellable>()

    /// Active reasons the service is paused (PausableService conformance)
    @MainActor public private(set) var activePauseReasons = Set<ServiceLifecycleReason>()

    // MARK: - Published Properties for UI
    @Published public var isProcessingQueue = false
    @Published public var queueCount: Int = 0
    @Published public var activeCount: Int = 0
    @Published public var failedCount: Int = 0

    // MARK: - Initialization
    init(progressTracker: SyncProgressTracker,
         download: (@MainActor (SyncProgressTracker.QueuedDownload) async throws -> Void)? = nil) {
        self.progressTracker = progressTracker
        self.download = download
        #if os(tvOS)
        // More conservative on tvOS due to limited storage
        self.maxConcurrentDownloads = 2
        #else
        self.maxConcurrentDownloads = 3
        #endif

        // Listen to progress tracker changes
        progressTracker.$queuedDownloads
            .map { $0.count }
            .assign(to: &$queueCount)

        progressTracker.$activeDownloads
            .map { $0.count }
            .assign(to: &$activeCount)

        progressTracker.$failedDownloads
            .map { $0.count }
            .assign(to: &$failedCount)

        progressTracker.$downloadQueueStatus
            .map { status in
                switch status {
                case .downloading: return true
                default: return false
                }
            }
            .assign(to: &$isProcessingQueue)

        progressTracker.$databaseSynced
            .removeDuplicates()
            .sink { [weak self] synced in
                guard let self = self, synced else { return }
                Task {
                    self.startProcessingQueue()
                }
            }
            .store(in: &self.cancellables)
        ILOG("CloudKit Download Queue initialized with max concurrent downloads: \(maxConcurrentDownloads)")

    }

    // MARK: - Public Methods

    /// Queue a ROM download with space checking
    public func queueDownload(
        md5: String,
        title: String,
        fileSize: Int64,
        systemIdentifier: String,
        priority: SyncProgressTracker.DownloadPriority = .normal,
        onDemand: Bool = false
    ) async throws {
        try await enqueueDownload(
            kind: .rom(md5: md5),
            title: title,
            fileSize: fileSize,
            systemIdentifier: systemIdentifier,
            priority: priority,
            onDemand: onDemand
        )
    }

    /// Queue a save-state download
    public func queueSaveStateDownload(
        recordID: String,
        title: String,
        fileSize: Int64,
        systemIdentifier: String,
        priority: SyncProgressTracker.DownloadPriority = .normal
    ) async throws {
        try await enqueueDownload(
            kind: .saveState(recordID: recordID),
            title: title,
            fileSize: fileSize,
            systemIdentifier: systemIdentifier,
            priority: priority,
            onDemand: false
        )
    }

    private func enqueueDownload(
        kind: SyncProgressTracker.DownloadKind,
        title: String,
        fileSize: Int64,
        systemIdentifier: String,
        priority: SyncProgressTracker.DownloadPriority,
        onDemand: Bool
    ) async throws {
        ILOG("Queuing download: \(title) [\(kind.description)] - Size: \(ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file))")

        // Check space before queuing
        switch kind {
        case .rom(let md5):
            try progressTracker.queueDownload(
                md5: md5,
                title: title,
                fileSize: fileSize,
                systemIdentifier: systemIdentifier,
                priority: priority
            )
        case .saveState(let recordID):
            try progressTracker.queueSaveStateDownload(
                recordID: recordID,
                title: title,
                fileSize: fileSize,
                systemIdentifier: systemIdentifier,
                priority: priority
            )
        }

        if onDemand, case .rom = kind, progressTracker.queuedDownloads.contains(where: { $0.kind == kind }) {
            onDemandKeys.insert(kind.identifier)
        }
        startProcessingQueue()
    }

    /// The tracker removes the item as it moves to active. Selection must not dequeue it first.
    private func startProcessingQueue() {
        guard activePauseReasons.isEmpty else { return }
        if case .paused = progressTracker.downloadQueueStatus { return }
        while let next = progressTracker.queuedDownloads.first(where: { item in
            guard activeDownloadTasks[item.identifier] == nil else { return false }
            return onDemandKeys.contains(item.identifier)
                || (progressTracker.databaseSynced && activeDownloadTasks.count < maxConcurrentDownloads)
        }) {
            guard let item = progressTracker.startDownload(kind: next.kind) else { break }
            if activeDownloadTasks.isEmpty {
                progressTracker.startTracking(operation: "Processing Download Queue")
            }
            onDemandKeys.remove(item.identifier)
            startIndividualDownload(item)
        }
    }

    private func startIndividualDownload(_ item: SyncProgressTracker.QueuedDownload) {
        let key = item.identifier
        let kind = item.kind
        activeDownloadTasks[key] = Task { [weak self] in
            guard let self else { return }
            // Keep the key until CloudKit and any file writes have actually returned.
            // A retry can queue during cancellation, but cannot run alongside the old writer.
            defer {
                activeDownloadTasks[key] = nil
                startProcessingQueue()
            }
            guard !Task.isCancelled else { return }
            do {
                if let download {
                    try await download(item)
                } else {
                    try await executeDownload(item)
                }
                guard !Task.isCancelled else { return }
                progressTracker.completeDownload(kind: kind)
            } catch {
                guard !Task.isCancelled else { return }
                let failure = error as? CloudSyncError ?? .genericError(error.localizedDescription)
                progressTracker.failDownload(kind: kind, error: failure)
            }
        }
    }

    /// Execute the actual download
    private func executeDownload(_ download: SyncProgressTracker.QueuedDownload) async throws {
        ILOG("Executing download: \(download.title) [\(download.kind.description)]")

        switch download.kind {
        case .rom(let md5):
            guard let romsSyncer = CloudSyncManager.shared.romsSyncer as? CloudKitRomsSyncer else {
                throw CloudSyncError.missingDependency
            }

            // Cap the time-based estimate at 95% until CloudKit confirms completion.
            let progressTask = Task { [progressTracker] in
                let start = Date()
                let duration = max(TimeInterval(download.fileSize) / 1_000_000, 10)
                while !Task.isCancelled,
                      progressTracker.activeDownloads.contains(where: { $0.kind == download.kind }) {
                    let fraction = min(0.95, Date().timeIntervalSince(start) / duration)
                    let bytes = Int64(Double(download.fileSize) * fraction)
                    progressTracker.updateDownloadProgress(kind: download.kind, bytesDownloaded: bytes)
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
            defer { progressTask.cancel() }
            try await romsSyncer.downloadGame(md5: md5)

        case .saveState(let recordID):
            guard let saveStateSyncer = CloudSyncManager.shared.saveStatesSyncer as? CloudKitSaveStatesSyncer else {
                throw CloudSyncError.missingDependency
            }

            let frozenSaveState = try? await RealmContext.withRealm { realm -> PVSaveState? in
                let state = realm.objects(PVSaveState.self)
                    .filter("cloudRecordID == %@", recordID)
                    .first ?? realm.object(ofType: PVSaveState.self, forPrimaryKey: recordID)
                return state?.freeze()
            }

            guard let saveState = frozenSaveState else {
                throw CloudSyncError.genericError("Save state not found for recordID \(recordID)")
            }
            try await saveStateSyncer.performSaveDownload(for: saveState, isUserInitiated: true)

        }
        try Task.checkCancellation()
        progressTracker.updateDownloadProgress(kind: download.kind, bytesDownloaded: download.fileSize)
        ILOG("Download completed successfully: \(download.title) [\(download.kind.description)]")
    }

    /// Cancel a specific download
    public func cancelDownload(md5: String) {
        cancel(.rom(md5: md5))
    }

    public func cancelSaveStateDownload(recordID: String) {
        cancel(.saveState(recordID: recordID))
    }

    private func cancel(_ kind: SyncProgressTracker.DownloadKind) {
        onDemandKeys.remove(kind.identifier)
        if let task = activeDownloadTasks[kind.identifier], !task.isCancelled {
            task.cancel()
            progressTracker.failDownload(kind: kind, error: .downloadCancelled)
            startProcessingQueue()
        } else {
            progressTracker.queuedDownloads.removeAll { $0.kind == kind }
        }
    }

    public func cancelAllDownloads() {
        // Cancel active tasks
        for (_, task) in activeDownloadTasks {
            task.cancel()
        }
        onDemandKeys.removeAll()

        // Clear queue
        progressTracker.cancelAllDownloads()
        isProcessingQueue = false
        ILOG("Cancelled all downloads")
    }

    /// Legacy convenience — delegates to `pause(reason: .emulation)`
    public func pauseQueue() {
        pause(reason: .emulation)
    }

    /// Legacy convenience — delegates to `resume(reason: .emulation)`
    public func resumeQueue() {
        resume(reason: .emulation)
    }

    /// Retry a failed download
    public func retryDownload(md5: String) {
        progressTracker.retryFailedDownload(md5: md5)
        startProcessingQueue()
        ILOG("Retrying download: \(md5)")
    }

    /// Get download status for a specific MD5
    public func downloadStatus(for md5: String) async -> DownloadStatus {
        if progressTracker.activeDownloads.contains(where: { $0.kind == .rom(md5: md5) }) {
            return .downloading
        } else if progressTracker.queuedDownloads.contains(where: { $0.kind == .rom(md5: md5) }) {
            return .queued
        } else if progressTracker.failedDownloads.contains(where: { $0.kind == .rom(md5: md5) }) {
            return .failed
        } else {
            return .notQueued
        }
    }

    /// Download status enumeration
    public enum DownloadStatus {
        case notQueued
        case queued
        case downloading
        case failed
    }

}

// MARK: - PausableService

extension CloudKitDownloadQueue: PausableService {

    nonisolated public var serviceName: String { "CloudKitDownloadQueue" }

    @MainActor
    public func pause(reason: ServiceLifecycleReason) {
        guard !activePauseReasons.contains(reason) else { return }
        let wasRunning = activePauseReasons.isEmpty
        activePauseReasons.insert(reason)

        guard wasRunning else { return }

        ILOG("CloudKitDownloadQueue: Pausing (reason: \(reason.rawValue))")
        progressTracker.pauseDownloads()
    }

    @MainActor
    public func resume(reason: ServiceLifecycleReason) {
        guard activePauseReasons.contains(reason) else { return }
        activePauseReasons.remove(reason)

        guard activePauseReasons.isEmpty else {
            ILOG("CloudKitDownloadQueue: Cleared reason \(reason.rawValue) but still paused for: \(activePauseReasons.map(\.rawValue))")
            return
        }

        ILOG("CloudKitDownloadQueue: Resuming (cleared: \(reason.rawValue))")
        progressTracker.resumeDownloads()
        startProcessingQueue()
    }
}

// MARK: - Extensions

private extension Array {
    /// Split array into chunks of specified size
    func chunked(into size: Int) -> [[Element]] {
        return stride(from: 0, to: count, by: size).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}
