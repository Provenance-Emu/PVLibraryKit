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

    private actor PausingUploader {
        private(set) var attempts = 0
        private var continuation: CheckedContinuation<Void, Never>?

        func upload() async throws {
            attempts += 1
            if attempts == 1 {
                await withCheckedContinuation { continuation = $0 }
                throw CloudSyncError.pausedForEmulation
            }
        }

        func finishFirstAttempt() {
            continuation?.resume()
            continuation = nil
        }
    }

    @Test
    func gameplayPauseRequeuesTheSameSaveUntilResume() async throws {
        let uploader = PausingUploader()
        let queue = CloudKitUploadQueueActor { _ in try await uploader.upload() }
        let id = await queue.enqueueSaveStateUpload(saveStateID: "save", gameTitle: "Game")
        for _ in 0..<200 {
            if await uploader.attempts == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(await uploader.attempts == 1)
        await queue.setEmulatorSessionUploadsPaused(true)
        await uploader.finishFirstAttempt()
        for _ in 0..<200 {
            if case .queued = await queue.getUploadStatus(taskId: id) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let stats = await queue.getQueueStats()
        #expect(stats.queued == 1)
        #expect(stats.failed == 0)
        #expect(stats.uploading == 0)
        await queue.setEmulatorSessionUploadsPaused(false)
        for _ in 0..<200 {
            if case .completed = await queue.getUploadStatus(taskId: id) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await uploader.attempts == 2)
        #expect(await queue.getQueueStats().completed == 1)
    }
}
