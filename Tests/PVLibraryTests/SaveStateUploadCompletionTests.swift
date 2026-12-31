import Foundation
@testable import PVLibrary
import RxSwift
import Testing

struct SaveStateUploadCompletionTests {
    private func makeFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1]).write(to: url)
        return url
    }

    @Test
    func failedAndDeferredUploadsKeepLocalData() async throws {
        let file = try makeFile()
        defer { try? FileManager.default.removeItem(at: file) }
        for error in [CloudSyncError.pausedForEmulation, .networkUnavailable, .gameNotFound("save")] {
            await #expect(throws: CloudSyncError.self) {
                try await SaveStateUpload.perform(.error(error), localFile: file, deleteAfterUpload: { true })
            }
            #expect(try Data(contentsOf: file) == Data([1]))
        }
    }

    @Test
    func subscribesBeforeRemovingTheUploadedFile() async throws {
        let file = try makeFile()
        defer { try? FileManager.default.removeItem(at: file) }
        try await confirmation("Subscribed exactly once") { subscribed in
            let request = Completable.deferred {
                subscribed()
                #expect(FileManager.default.fileExists(atPath: file.path))
                return .empty()
            }
            try await SaveStateUpload.perform(request, localFile: file, deleteAfterUpload: { true })
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test
    func aReplacementSaveAndOptedOutFilesArePreserved() async throws {
        let file = try makeFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let request = Completable.deferred {
            try Data([2]).write(to: file, options: .atomic)
            return .empty()
        }
        try await SaveStateUpload.perform(request, localFile: file, deleteAfterUpload: { true })
        #expect(try Data(contentsOf: file) == Data([2]))
        try await SaveStateUpload.perform(.empty(), localFile: file, deleteAfterUpload: { false })
        #expect(try Data(contentsOf: file) == Data([2]))
    }
}
