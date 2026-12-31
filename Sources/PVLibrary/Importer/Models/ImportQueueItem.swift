//
//  ImportStatus.swift
//  PVLibrary
//
//  Created by David Proskin on 11/3/24.
//

import SwiftUI
import os
import PVPrimitives
import PVSystems
import PVHashing


// ImportItem model to hold each file's metadata and progress
//@Observable
public final class ImportQueueItem: Identifiable, ObservableObject, Sendable {
    // Enum to track processing state
    public enum ProcessingState: Sendable {
        case idle
        case processing
    }

    // Enum to define file types for each import
    public enum FileType: Sendable {
        case bios, artwork, game, cdRom, unknown, skin, zip, folder, patch
    }

    /// Optional explicit MD5 override for this item.
    ///
    /// This is particularly important for `.folder` imports (e.g., MAME),
    /// where hashing the underlying path via `FileHandle(forReadingFrom:)`
    /// will fail because the URL points to a directory rather than a file.
    ///
    /// Higher-level import logic can set this to a stable identifier such as
    /// `systemIdentifier + "/" + folderName`, and MD5-based duplicate checks
    /// should prefer this value when present instead of attempting to hash
    /// the filesystem entry.
    public var md5Override: String? {
        get { state.withLock { $0.md5Override } }
        set { state.withLock { $0.md5Override = newValue } }
    }
    // Enum to define the possible statuses of each import
    public enum ImportStatus: CustomStringConvertible, Sendable {
        case conflict  // Indicates additional action needed by user after successful import

        case partial(expectedFiles: [String]) //indicates the item is waiting for associated files before it could be processed
        case processing
        case extracting  // Indicates archive is being extracted/unarchived

        case queued

        case failure(error: Error)

        case success

        public var description: String {
            switch self {
                case .queued: return "Queued"
                case .processing: return "Processing"
                case .extracting: return "Extracting"
                case .success: return "Completed"
                case .failure(let error): return "Failed: \(error.localizedDescription)"
                case .conflict: return "Conflict"
                case .partial: return "Partial"
            }
        }

        public var color: Color {
            switch self {
                case .queued: return .gray
                case .processing: return .blue
                case .extracting: return .orange
                case .success: return .green
                case .failure: return .red
                case .conflict: return .yellow
                case .partial: return .yellow
            }
        }

        public var isFailure: Bool {
            if case .failure = self {
                return true
            }
            return false
        }

        public var isSuccess: Bool {
            if case .success = self {
                return true
            }
            return false
        }

        public var isPartial: Bool {
            if case .partial = self {
                return true
            }
            return false
        }

        /// Indicates whether items in this state should block duplicate entries in the queue
        public var blocksDuplicateProcessing: Bool {
            switch self {
            case .queued, .processing, .extracting, .partial, .conflict:
                return true
            case .success, .failure:
                return false
            }
        }

        public var isIdle: Bool {
            switch self {
            case .queued, .processing, .extracting, .success, .conflict, .partial: return true
            default: return false
            }
        }

        public var canBeRequeued: Bool {
            switch self {
            case .failure, .conflict, .partial: return true
            default: return false
            }
        }
    }

    public let id = UUID()
    /// Workers and the import UI share an item. Never publish, requeue, hash or read the disk under this lock.
    private struct State: Sendable {
        var url: URL
        var fileType: FileType
        var systems: [SystemIdentifier] = []
        var resolvedSystem: SystemIdentifier?
        var userChosenSystem: SystemIdentifier?
        var destinationUrl: URL?
        var errorValue: String?
        var expectedAssociatedFileNames: [String]?
        var resolvedAssociatedFileURLs: [URL] = []
        var gameDatabaseID: String?
        var requiresContentBasedDuplicateCheck = false
        var verifiedGameSetMembers: [URL]?
        var childQueueItems: [ImportQueueItem] = []
        var status: ImportStatus = .queued
        var md5Override: String?
        var md5: String?
        var identityMD5: String?
        var cachedFileSize: Int64?
    }

    private let state: OSAllocatedUnfairLock<State>

    public var url: URL {
        get { state.withLock { $0.url } }
        set {
            state.withLock {
                $0.url = newValue
                $0.cachedFileSize = nil
            }
        }
    }

    public var fileType: FileType {
        get { state.withLock { $0.fileType } }
        set { state.withLock { $0.fileType = newValue } }
    }
    public var systems: [SystemIdentifier] {
        get { state.withLock { $0.systems } }
        set { state.withLock { $0.systems = newValue } }
    }
    /// Last system selected by the user, persisted for display even after import completes
    public var resolvedSystem: SystemIdentifier? {
        get { state.withLock { $0.resolvedSystem } }
        set { state.withLock { $0.resolvedSystem = newValue } }
    }

    public var userChosenSystem: SystemIdentifier? {
        get { state.withLock { $0.userChosenSystem } }
        set {
            let shouldRequeue = state.withLock { state -> Bool in
                state.userChosenSystem = newValue
                guard let newValue else { return false }
                state.resolvedSystem = newValue
                // Re-detect files for partial imports after a manual system choice.
                switch state.status {
                case .conflict, .failure, .partial:
                    processingClaim.resetForRetry()
                    state.status = .queued
                    return true
                default:
                    return false
                }
            }
            guard shouldRequeue else { return }
            publishStatusChange()
            Task {
                NotificationCenter.default.post(name: .GameImporterQueueItemRequeued, object: self)
            }
        }
    }

    public var destinationUrl: URL? {
        get { state.withLock { $0.destinationUrl } }
        set { state.withLock { $0.destinationUrl = newValue } }
    }
    public var errorValue: String? {
        get { state.withLock { $0.errorValue } }
        set { state.withLock { $0.errorValue = newValue } }
    }

    /// Filenames (e.g., "Track02.wav") expected to be associated with this import item, often parsed from a manifest like a .cue sheet.
    public var expectedAssociatedFileNames: [String]? {
        get { state.withLock { $0.expectedAssociatedFileNames } }
        set { state.withLock { $0.expectedAssociatedFileNames = newValue } }
    }
    /// URLs of associated files that have been successfully located and confirmed for this import item.
    public var resolvedAssociatedFileURLs: [URL] {
        get { state.withLock { $0.resolvedAssociatedFileURLs } }
        set { state.withLock { $0.resolvedAssociatedFileURLs = newValue } }
    }

    /// The database ID (e.g., PVGame.id) of the game once it has been successfully imported and created.
    public var gameDatabaseID: String? {
        get { state.withLock { $0.gameDatabaseID } }
        set { state.withLock { $0.gameDatabaseID = newValue } }
    }

    /// Verified external receives must compare ROM identity; a cached basename alone
    /// cannot reject a distinct image before the collision-safe file mover runs.
    public var requiresContentBasedDuplicateCheck: Bool {
        get { state.withLock { $0.requiresContentBasedDuplicateCheck } }
        set { state.withLock { $0.requiresContentBasedDuplicateCheck = newValue } }
    }

    /// A complete disc or arcade set verified by the caller before queueing the primary file.
    public var verifiedGameSetMembers: [URL]? {
        get { state.withLock { $0.verifiedGameSetMembers } }
        set { state.withLock { $0.verifiedGameSetMembers = newValue } }
    }

    //this is used when a single import has child items - e.g., m3u, cue, directory
    public var childQueueItems: [ImportQueueItem] {
        get { state.withLock { $0.childQueueItems } }
        set { state.withLock { $0.childQueueItems = newValue } }
    }

    // Observable status for individual imports
    public var status: ImportStatus {
        get { state.withLock { $0.status } }
        set {
            state.withLock {
                if case .queued = newValue { processingClaim.resetForRetry() }
                $0.status = newValue
            }
            if case .failure = newValue { updateSystems() }
            publishStatusChange()
        }
    }

    /// A pending auto-copy may be cancelled without deleting its staged file.
    /// A worker that has already claimed it keeps ownership and finishes.
    let processingClaim = ImportQueueClaim()

    /// Latches cancellation synchronously, including before asynchronous queue admission.
    /// A worker that already claimed the item retains ownership until completion.
    public func cancelPendingProcessing() {
        _ = processingClaim.cancelPending()
    }

    @discardableResult
    func cancelBeforeProcessing() -> Bool {
        guard processingClaim.cancelPending() || processingClaim.isCancelled else { return false }
        status = .failure(error: CancellationError())
        return true
    }

    /// Notify SwiftUI observers that `status` changed.
    ///
    /// Without this, in-place status mutation published nothing: the only thing
    /// that reached the UI was reassignment of `GameImporter.queue`, whose last
    /// emission happens while the item is still `.queued`. A long `.extracting`
    /// phase therefore rendered as a frozen "Queued" row.
    ///
    /// This is a manual `objectWillChange.send()` rather than `@Published`
    /// because `status` is written from non-main contexts too (e.g.
    /// `GameImporter.findAndProcessFileInQueue`, `requeue()`, the
    /// `userChosenSystem` didSet). `@Published` would publish straight from
    /// those threads and trip SwiftUI's "publishing changes from background
    /// threads" trap; hopping to the main actor keeps the publish legal
    /// wherever the write originates.
    private func publishStatusChange() {
        if Thread.isMainThread {
            objectWillChange.send()
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.objectWillChange.send()
            }
        }
    }


    public func requeue() -> ImportQueueItem {
        self.status = .queued
        return self
    }

    private func updateSystems() {
        Task { @MainActor in
            systems = PVEmulatorConfiguration.availableSystemIdentifiers
        }
    }

    private let md5Provider: MD5Provider

    public init(url: URL, fileType: FileType = .unknown, md5Provider: MD5Provider = FileManager.default) {
        self.state = OSAllocatedUnfairLock(initialState: State(url: url, fileType: fileType))
        self.md5Provider = md5Provider
    }

    /// Preserve concurrent discoveries instead of performing a separate read and write of the array.
    func appendResolvedFile(_ url: URL) {
        state.withLock {
            guard !$0.resolvedAssociatedFileURLs.contains(url) else { return }
            $0.resolvedAssociatedFileURLs.append(url)
        }
    }

    /// Commit only the files processed by a move. Other discoveries may have arrived during I/O.
    func replaceResolvedFiles(_ processed: [URL], with destinations: [URL]) {
        let replaced = Set(processed)
        state.withLock { state in
            var seen = Set<URL>()
            let remaining = state.resolvedAssociatedFileURLs.filter { !replaced.contains($0) }
            state.resolvedAssociatedFileURLs = (destinations + remaining).filter { seen.insert($0).inserted }
        }
    }

    /// Moving a directory also moves tracks discovered after verification.
    func relocateResolvedFiles(from directory: URL, to destination: URL, verified: [URL], installed: [URL]) {
        let prefix = directory.standardizedFileURL.path + "/"
        let processed = Set(verified)
        state.withLock { state in
            let additions = state.resolvedAssociatedFileURLs.compactMap { url -> URL? in
                guard !processed.contains(url) else { return nil }
                let path = url.standardizedFileURL.path
                guard path.hasPrefix(prefix) else { return url }
                return destination.appendingPathComponent(String(path.dropFirst(prefix.count)))
            }
            var seen = Set<URL>()
            state.resolvedAssociatedFileURLs = (installed + additions).filter { seen.insert($0).inserted }
        }
    }

    /// Only clear the names checked by this import pass.
    func removeExpectedFiles(_ names: [String]) {
        let checked = Set(names.map { $0.lowercased() })
        state.withLock { state in
            state.expectedAssociatedFileNames?.removeAll { checked.contains($0.lowercased()) }
            if state.expectedAssociatedFileNames?.isEmpty == true { state.expectedAssociatedFileNames = nil }
        }
    }

    /// Normalize the current manifest without replacing tracks discovered by other workers.
    func normalizeAssociatedFiles(adding names: [String] = []) {
        state.withLock { state in
            var seen = Set<URL>()
            state.resolvedAssociatedFileURLs.removeAll { !seen.insert($0).inserted }
            let resolved = Set(state.resolvedAssociatedFileURLs.map { $0.lastPathComponent.lowercased() })
            let expected = Set(((state.expectedAssociatedFileNames ?? []) + names).map { $0.lowercased() }).subtracting(resolved)
            state.expectedAssociatedFileNames = expected.isEmpty ? nil : expected.sorted()
        }
    }

    /// Append a filename to `expectedAssociatedFileNames`, initialising the array on first use,
    /// and only adding the name when it isn't already present (case-sensitive).
    public func addExpectedAssociatedFileName(_ fileName: String) {
        state.withLock {
            guard $0.expectedAssociatedFileNames?.contains(fileName) != true else { return }
            if $0.expectedAssociatedFileNames == nil { $0.expectedAssociatedFileNames = [] }
            $0.expectedAssociatedFileNames?.append(fileName)
        }
    }

    public var md5: String? {
        if let cached = cachedMD5 {
            return cached
        } else {
            let computed = md5Provider.md5ForFile(at: url, fromOffset: 0)
            state.withLock { if $0.md5 == nil { $0.md5 = computed } }
            return computed
        }
    }

    /// The MD5 ONLY if it has already been computed — never triggers the blocking
    /// full-file hash that `md5` does. Use this from actor-isolated / latency-
    /// sensitive code (e.g. ImportQueueActor dedup): reading `md5` there blocks the
    /// actor on a multi-GB disk hash, serializing the whole queue. A nil result
    /// means "not hashed yet" — callers should fall back to URL/filename dedup and
    /// let MD5 dedup happen on the later async import pass.
    public var cachedMD5: String? {
        state.withLock { $0.md5 }
    }

    /// A cue, gdi or m3u. Its MD5 is only that of a track listing, which different games
    /// share byte for byte, so it never identifies a game on its own (`MultiFileSetIdentity`).
    public var isMultiFileIndex: Bool {
        MultiFileIndexKind(fileName: url.lastPathComponent) != nil
    }

    /// `cachedMD5` when it identifies the file's content; nil for an index file. Queue
    /// de-duplication compares this, so two sets with the same index text both import.
    public var cachedContentMD5: String? {
        isMultiFileIndex ? nil : cachedMD5
    }

    /// The game's identity (`PVGame.md5Hash`) once the database import has worked it out,
    /// so a set's data track is hashed once per import.
    public var gameIdentityMD5: String? {
        get { state.withLock { $0.identityMD5 } }
        set { state.withLock { $0.identityMD5 = newValue } }
    }

    /// The MD5 to report for this item: its game's identity when known, else the file's MD5.
    public func gameMD5Async() async -> String? {
        if let identity = gameIdentityMD5 {
            return identity
        }
        return await md5Async()
    }

    /// Non-blocking async variant that computes MD5 off the main thread
    public func md5Async() async -> String? {
        if let cached = cachedMD5 {
            return cached
        }
        let computed = try? await md5Provider.md5ForFileAsync(at: url, fromOffset: 0)
        state.withLock { if $0.md5 == nil { $0.md5 = computed } }
        return computed
    }

    public func targetSystem() -> SystemIdentifier? {
        state.withLock { state in
            if state.systems.count == 1 { return state.systems.first }
            guard let choice = state.userChosenSystem else { return nil }
            return state.systems.first { $0 == choice }
        }
    }

    /// The candidate systems for this item once the user's manual pick is applied to what
    /// detection found. Detection runs again each time an item is requeued, and it knows
    /// nothing of the user's choice: for a file it cannot identify (a homebrew ROM, a
    /// multi-file disc set) it finds nothing, and the item would fail again whatever
    /// system was picked. A pick that detection also found changes nothing, because
    /// `targetSystem()` already honours it among several candidates.
    public func systems(applyingUserChoiceTo determined: [SystemIdentifier]) -> [SystemIdentifier] {
        guard let chosen = userChosenSystem, !determined.contains(chosen) else {
            return determined
        }
        return [chosen]
    }

    public func fileSize() -> Int64? {
        let (source, cached) = state.withLock { ($0.url, $0.cachedFileSize) }
        if let cached { return cached }
        let attributes = try? FileManager.default.attributesOfItem(atPath: source.path)
        let size = attributes?[.size] as? Int64
        state.withLock {
            if $0.url == source { $0.cachedFileSize = size }
        }
        return size
    }

    public func invalidateFileSizeCache() {
        state.withLock { $0.cachedFileSize = nil }
    }

    public func getStatusForItem() -> ImportStatus {
        let children = childQueueItems
        guard !children.isEmpty else {
            //if there's no children, just return the status for this item
            return self.status
        }

        var current:ImportStatus = .queued

        for child in children {
            current = child.getStatusForItem()
            if case .partial = current {
                break
            }
        }

        return current
    }
}

extension ImportQueueItem: Equatable {
    public static func == (lhs: ImportQueueItem, rhs: ImportQueueItem) -> Bool {
        return lhs.url == rhs.url
    }
}

extension ImportQueueItem: Hashable {
    public func hash(into hasher: inout Hasher) {
        hasher.combine(url)
    }
}

extension ImportQueueItem.ImportStatus: Equatable {
    public static func == (lhs: ImportQueueItem.ImportStatus, rhs: ImportQueueItem.ImportStatus) -> Bool {
        switch (lhs, rhs) {
        case (.conflict, .conflict):
            return true
        case (.partial, .partial):
            return true
        case (.processing, .processing):
            return true
        case (.extracting, .extracting):
            return true
        case (.queued, .queued):
            return true
        case (.failure(let lhsError), .failure(let rhsError)):
            // Comparing errors can be tricky. For now, let's compare their localized descriptions.
            // This might not be robust for all error types but is a common approach.
            return (lhsError as NSError).domain == (rhsError as NSError).domain && (lhsError as NSError).code == (rhsError as NSError).code && lhsError.localizedDescription == rhsError.localizedDescription
        case (.success, .success):
            return true
        default:
            return false
        }
    }
}
