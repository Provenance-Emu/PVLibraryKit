import Darwin
import Foundation
import os
import PVLogging
import RxSwift

/// Subscribe to a cold upload before reporting success or applying local cleanup.
enum SaveStateUpload {
    static func perform(_ request: Completable, localFile: URL?, deleteAfterUpload: () -> Bool) async throws {
        try Task.checkCancellation()
        let original = deleteAfterUpload() ? localFile.flatMap(FileVersion.init) : nil
        try await request.value
        try Task.checkCancellation()

        // A quick save can replace the slot while CloudKit is using its previous contents.
        guard let localFile, let original, original.matches(localFile), deleteAfterUpload() else { return }
        removeUnchangedFile(localFile, matching: original)
    }

    /// Detach the candidate from the public slot before inspecting or unlinking it.
    /// A writer can then replace the slot without its new file being deleted.
    static func removeUnchangedFile(_ localFile: URL, matching original: FileVersion) {
        guard !Task.isCancelled else { return }
        withStagedFile(for: localFile) { staged in
            if !Task.isCancelled, FileVersion(staged) == original {
                do {
                    try FileManager.default.removeItem(at: staged)
                    DLOG("Deleted local save state file: \(localFile.lastPathComponent)")
                    return
                } catch {
                    CloudSyncManager.syncLog.event(.delete, item: "save-state/local-file", status: .failed, detail: error.localizedDescription)
                }
            }

            // Never overwrite a third save written while the candidate was being inspected.
            if !moveExclusively(staged, to: localFile) {
                ELOG("Save slot already occupied or unavailable. Retained local save at \(staged.path)")
            }
        }
    }

    private static let activeStages = OSAllocatedUnfairLock(initialState: Set<String>())

    /// Publish ownership before the rename. No lock is held across filesystem operations.
    static func withStagedFile(for file: URL, _ inspect: (URL) throws -> Void) rethrows {
        let staged = pendingFile(for: file)
        let token = staged.deletingPathExtension().pathExtension
        activeStages.withLock { _ = $0.insert(token) }
        defer { activeStages.withLock { _ = $0.remove(token) } }
        guard moveExclusively(file, to: staged) else { return }
        try inspect(staged)
    }

    private static let cleanupExtension = "pv-upload-pending"

    static func pendingFile(for save: URL) -> URL {
        save.appendingPathExtension(UUID().uuidString).appendingPathExtension(cleanupExtension)
    }

    /// A process exit during cleanup must leave a recoverable save, even offline.
    /// The exclusive rename also protects a newer save already occupying the slot.
    static func recoverInterruptedCleanup(in directory: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for pending in files {
            let isPending = pending.pathExtension == cleanupExtension
            guard isPending || pending.pathExtension == "pv-upload-retained" else { continue }
            let candidate = pending.deletingPathExtension()
            let token = candidate.pathExtension
            let original = candidate.deletingPathExtension()
            guard UUID(uuidString: token) != nil,
                  !activeStages.withLock({ $0.contains(token) }), FileVersion(pending) != nil else { continue }
            if isPending, moveExclusively(pending, to: original) {
                ILOG("Recovered interrupted save cleanup for \(original.lastPathComponent)")
            } else if !isPending || FileVersion(original) != nil {
                // The game-specific orphan scan imports .svs files. Keep the old
                // version playable without ever reclaiming the newer save's slot.
                let recovered = directory.appendingPathComponent("Recovered-\(token).svs")
                if moveExclusively(pending, to: recovered) {
                    ILOG("Recovered the earlier save at \(recovered.path)")
                }
            }
        }
    }

    private static func moveExclusively(_ source: URL, to destination: URL) -> Bool {
        source.withUnsafeFileSystemRepresentation { from in
            destination.withUnsafeFileSystemRepresentation { to in
                guard let from, let to else { return false }
                return renamex_np(from, to, UInt32(RENAME_EXCL)) == 0
            }
        }
    }

    /// Tie the upload lifetime to the Rx subscription, including cancellation of a waiting Swift task.
    static func start(_ operation: @escaping () async -> Void) -> Disposable {
        let upload = Task { await operation() }
        return Disposables.create { upload.cancel() }
    }

    struct FileVersion: Equatable, Sendable {
        func matches(_ url: URL?) -> Bool {
            url.flatMap(FileVersion.init) == self
        }

        let number: UInt64
        let modified: Date
        let bytes: UInt64

        init?(_ url: URL) {
            guard url.isFileURL,
                  let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let number = attributes[.systemFileNumber] as? NSNumber,
                  let modified = attributes[.modificationDate] as? Date,
                  let size = attributes[.size] as? NSNumber else { return nil }
            self.number = number.uint64Value
            self.modified = modified
            self.bytes = size.uint64Value
        }
    }
}
