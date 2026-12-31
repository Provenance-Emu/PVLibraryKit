import Foundation
import PVRealm
import RealmSwift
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

    @Test
    func replacementBetweenCheckAndCleanupIsRestored() throws {
        let file = try makeFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let original = try #require(SaveStateUpload.FileVersion(file))
        try Data([3, 4]).write(to: file, options: .atomic)
        #expect(!original.matches(file))
        SaveStateUpload.removeUnchangedFile(file, matching: original)
        #expect(try Data(contentsOf: file) == Data([3, 4]))
    }

    @Test
    func cancellationDisposesTheUnderlyingUploadAndRetainsTheFile() async throws {
        let file = try makeFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let (events, continuation) = AsyncStream.makeStream(of: String.self)
        defer { continuation.finish() }
        let request = Completable.create { observer in
            SaveStateUpload.start {
                continuation.yield("started")
                do {
                    try await Task.sleep(for: .seconds(5))
                    observer(.completed)
                } catch {
                    continuation.yield("cancelled")
                    observer(.error(error))
                }
                continuation.finish()
            }
        }
        let upload = Task { try await SaveStateUpload.perform(request, localFile: file, deleteAfterUpload: { true }) }
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next() == "started")
        upload.cancel()
        await #expect(throws: CancellationError.self) { try await upload.value }
        #expect(await iterator.next() == "cancelled")
        #expect(try Data(contentsOf: file) == Data([1]))
    }

    @Test
    func interruptedCleanupRecoversOfflineAndNeverOverwritesANewSlot() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let save = directory.appendingPathComponent("slot.svs")
        let pending = SaveStateUpload.pendingFile(for: save)
        try Data([1]).write(to: pending)
        SaveStateUpload.recoverInterruptedCleanup(in: directory)
        #expect(try Data(contentsOf: save) == Data([1]))
        try Data([2]).write(to: pending)
        SaveStateUpload.recoverInterruptedCleanup(in: directory)
        #expect(try Data(contentsOf: save) == Data([1]))
        let retained = pending.deletingPathExtension().appendingPathExtension("recovered.svs")
        #expect(try Data(contentsOf: retained) == Data([2]))
        try await SaveStateUpload.perform(.empty(), localFile: save, deleteAfterUpload: { true })
        SaveStateUpload.recoverInterruptedCleanup(in: directory)
        #expect(!FileManager.default.fileExists(atPath: save.path))
        #expect(try Data(contentsOf: retained) == Data([2]))
    }

    @Test
    func recoverySkipsAnActiveCleanupAndExposesOlderRetainedFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let save = directory.appendingPathComponent("slot.svs")
        try Data([1]).write(to: save)
        try SaveStateUpload.withStagedFile(for: save) { staged in
            SaveStateUpload.recoverInterruptedCleanup(in: directory)
            #expect(!FileManager.default.fileExists(atPath: save.path))
            #expect(try Data(contentsOf: staged) == Data([1]))
            try FileManager.default.removeItem(at: staged)
        }
        let retained = SaveStateUpload.pendingFile(for: save).deletingPathExtension().appendingPathExtension("pv-upload-retained")
        try Data([2]).write(to: retained)
        SaveStateUpload.recoverInterruptedCleanup(in: directory)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        let recovered = try #require(files.first)
        #expect(recovered.pathExtension == "svs")
        #expect(recovered.lastPathComponent != save.lastPathComponent)
        #expect(try Data(contentsOf: recovered) == Data([2]))
    }

    @Test
    func recoveredCopyUsesSlotMetadataAndRegistersOnlyOnce() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let save = directory.appendingPathComponent("slot.svs")
        let pending = SaveStateUpload.pendingFile(for: save)
        try Data([1]).write(to: pending)
        try Data([2]).write(to: save)
        SaveStateUpload.recoverInterruptedCleanup(in: directory)
        let copy = pending.deletingPathExtension().appendingPathExtension("recovered.svs")
        let realm = try Realm(configuration: Realm.Configuration(inMemoryIdentifier: UUID().uuidString))
        let game = PVGame()
        game.md5Hash = "game"
        let core = PVCore()
        core.identifier = "test-core"
        try realm.write {
            realm.add(game)
            realm.add(core)
        }
        #expect(RomDatabase.recoveredUpload(at: copy, in: realm) == nil)
        let metadata = """
        {"id":"slot","date":1,"game":{"md5":"game","systemIdentifier":"system","title":"Game"},
         "core":{"identifier":"test-core","project":{"version":"1","name":"Core"}},
         "file":{"md5":"hash","fileName":"slot.svs","size":1}}
        """
        try Data(metadata.utf8).write(to: save.appendingPathExtension("json"))
        let recovered = try #require(RomDatabase.recoveredUpload(at: copy, in: realm))
        try realm.write { realm.add(recovered) }
        #expect(recovered.id != "slot")
        #expect(recovered.game?.md5Hash == "game")
        #expect(recovered.core?.identifier == "test-core")
        #expect(recovered.cloudRecordID == nil)
        #expect(RomDatabase.recoveredUpload(at: copy, in: realm) == nil)
        #expect(try Data(contentsOf: save) == Data([2]))
    }
}
