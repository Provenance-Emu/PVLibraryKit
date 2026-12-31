import Foundation
import os
import PVRealm
import RealmSwift
import Testing
@testable import PVLibrary

struct BIOSWatcherTests {
    @Test @MainActor
    func missingDatabaseDoesNotCrashStartupScan() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".realm")
        let config = Realm.Configuration(fileURL: url, readOnly: true)
        #expect(BIOSWatcher.missingNames(configuration: config).isEmpty)
        #expect(BIOSWatcher.attachedNames(configuration: config) == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test
    func matchUsesCanonicalKeyAndKeepsInputOrder() {
        let files = ["two.bin", "ignore.bin", "ONE.BIN"].map { URL(fileURLWithPath: "/bios/\($0)") }
        let matches = BIOSWatcher.matches(files, missing: ["One.bin", "TWO.bin", "two.bin"])
        #expect(matches.map { $0.0 } == ["TWO.bin", "One.bin"])
        #expect(matches.map { $0.1 } == [files[0], files[2]])
    }

    @Test @MainActor
    func matchDoesNotReplaceAConcurrentAttachmentOrRecreateDeletedRows() throws {
        let realm = try Realm(configuration: Realm.Configuration(inMemoryIdentifier: UUID().uuidString))
        let bios = PVBIOS()
        bios.expectedFilename = "One.bin"
        try realm.write { realm.add(bios) }
        let file = URL(fileURLWithPath: "/bios/one.bin")
        try BIOSWatcher.attachIfMissing("One.bin", file: file, in: realm)
        #expect(bios.isDownloaded)
        #expect(BIOSWatcher.attachedNames(configuration: realm.configuration) == ["one.bin"])
        #expect(BIOSWatcher.missingNames(configuration: realm.configuration).isEmpty)
        #expect(bios.file?.fileName == "one.bin")
        try BIOSWatcher.attachIfMissing("One.bin", file: URL(fileURLWithPath: "/bios/other.bin"), in: realm)
        #expect(bios.file?.fileName == "one.bin")
        try realm.write { realm.delete(bios) }
        try BIOSWatcher.attachIfMissing("One.bin", file: file, in: realm)
        #expect(realm.objects(PVBIOS.self).isEmpty)
    }

    @Test
    func startupScanWaitsForRestoredDatabaseAndSupportsCancellation() async {
        let center = NotificationCenter()
        let ready = OSAllocatedUnfairLock(initialState: false)
        let (checks, continuation) = AsyncStream<Void>.makeStream()
        let scan = Task {
            await BIOSWatcher.waitForDatabase(center: center) {
                let value = ready.withLock { $0 }
                continuation.yield()
                return value
            }
        }
        var iterator = checks.makeAsyncIterator()
        _ = await iterator.next()
        ready.withLock { $0 = true }
        center.post(name: .RomDatabaseInitialized, object: nil)
        #expect(await scan.value)
        #expect(await BIOSWatcher.waitForDatabase(center: center, isReady: { true }))

        let cancelled = Task { await BIOSWatcher.waitForDatabase(center: center, isReady: { false }) }
        cancelled.cancel()
        #expect(await cancelled.value == false)
    }
}
