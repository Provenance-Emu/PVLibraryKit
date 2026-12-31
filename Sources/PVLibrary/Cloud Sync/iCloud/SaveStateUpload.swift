import Foundation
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
        guard let localFile, let original, deleteAfterUpload() else { return }
        removeUnchangedFile(localFile, matching: original)
    }

    private static func removeUnchangedFile(_ localFile: URL, matching original: FileVersion) {
        guard !Task.isCancelled, FileVersion(localFile) == original else { return }
        do {
            try FileManager.default.removeItem(at: localFile)
            DLOG("Deleted local save state file: \(localFile.lastPathComponent)")
        } catch {
            CloudSyncManager.syncLog.event(
                .delete, item: "save-state/local-file", status: .failed, detail: error.localizedDescription
            )
        }
    }

    private struct FileVersion: Equatable {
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
