import Foundation
@testable import PVLibrary
import Testing

struct ImportQueueIsolationTests {
    @Test
    func concurrentManifestUpdatesKeepEveryUniqueEntry() async {
        let base = FileManager.default.temporaryDirectory
        let item = ImportQueueItem(url: base.appendingPathComponent("disc.cue"))
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<128 {
                group.addTask {
                    item.addExpectedAssociatedFileName("track-\(index % 32).bin")
                    item.appendResolvedFile(base.appendingPathComponent("file-\(index % 64).bin"))
                }
            }
        }
        #expect(item.expectedAssociatedFileNames?.count == 32)
        #expect(item.resolvedAssociatedFileURLs.count == 64)
        #expect(Set(item.resolvedAssociatedFileURLs).count == 64)
    }

    @Test
    func concurrentResolutionsKeepPendingTracksAndLateArrivals() async {
        let base = FileManager.default.temporaryDirectory
        let item = ImportQueueItem(url: base.appendingPathComponent("disc.cue"))
        let original = base.appendingPathComponent("one.bin")
        let moved = base.appendingPathComponent("library/one.bin")
        item.appendResolvedFile(original)
        let beforeMove = item.resolvedAssociatedFileURLs
        for index in 0..<64 { item.addExpectedAssociatedFileName("TRACK-\(index).bin") }
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<64 {
                group.addTask {
                    item.removeExpectedFiles(["track-\(index).BIN"])
                    item.addExpectedAssociatedFileName("later-\(index).bin")
                    item.appendResolvedFile(base.appendingPathComponent("track-\(index).bin"))
                }
            }
        }
        item.replaceResolvedFiles(beforeMove, with: [moved])
        #expect(item.resolvedAssociatedFileURLs.first == moved)
        #expect(item.resolvedAssociatedFileURLs.count == 65)
        #expect(Set(item.expectedAssociatedFileNames ?? []) == Set((0..<64).map { "later-\($0).bin" }))
    }
}
