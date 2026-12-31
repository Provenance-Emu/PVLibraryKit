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
}
