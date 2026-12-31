import Combine
import Foundation
import PVRealm
import RealmSwift
import XCTest
@testable import PVLibrary

final class InitialSyncProgressTests: XCTestCase {
    private actor Source {
        @Published var snapshot = CloudKitInitialSyncProgress()

        func publishBatch() {
            snapshot.romsCompleted = 2
            snapshot.saveStatesCompleted = 3
            snapshot.screenshotsCompleted = 4
            snapshot.isComplete = true
        }

        private var token: AnyCancellable?

        func listen(_ receive: @escaping @Sendable ([CloudKitInitialSyncProgress]) -> Void) {
            token = CloudKitInitialSyncer.progressPublisher(for: $snapshot)
                .collect(5)
                .sink(receiveValue: receive)
        }
    }

    func testMainQueueSnapshotsAreOrderedAndRetainEarlierCounts() async {
        let source = Source()
        let done = expectation(description: "Received completion")
        await source.listen { values in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(values.map(\.romsCompleted), [0, 2, 2, 2, 2])
            XCTAssertEqual(values.map(\.saveStatesCompleted), [0, 0, 3, 3, 3])
            XCTAssertEqual(values.map(\.screenshotsCompleted), [0, 0, 0, 4, 4])
            XCTAssertEqual(values.map(\.isComplete), [false, false, false, false, true])
            done.fulfill()
        }
        await source.publishBatch()
        await fulfillment(of: [done], timeout: 5)
    }

    func testDeletedBIOSDoesNotLeaveProgressIncomplete() {
        var progress = CloudKitInitialSyncProgress()
        progress.biosTotal = 2
        progress.biosCompleted = 1
        progress.excludePendingBIOS()
        XCTAssertEqual(progress.biosTotal, 1)
        XCTAssertEqual(progress.overallProgress, 1)
        progress.excludePendingBIOS()
        XCTAssertEqual(progress.biosTotal, progress.biosCompleted)
    }

    @MainActor
    func testNextSaveUsesCurrentCloudRecordAndSkipsDeletedRows() throws {
        let realm = try Realm(configuration: Realm.Configuration(inMemoryIdentifier: UUID().uuidString))
        let save = PVSaveState()
        let id = save.id
        try realm.write { realm.add(save) }
        let first = try XCTUnwrap(CloudKitInitialSyncer.currentSave(id: id, in: realm))
        XCTAssertTrue(first.isFrozen)
        try realm.write { save.cloudRecordID = "uploaded" }
        XCTAssertNil(first.cloudRecordID)
        XCTAssertEqual(CloudKitInitialSyncer.currentSave(id: id, in: realm)?.cloudRecordID, "uploaded")
        try realm.write { realm.delete(save) }
        XCTAssertNil(CloudKitInitialSyncer.currentSave(id: id, in: realm))
    }

    func testVanishedAndYieldedSavesDoNotLeaveProgressIncomplete() {
        var progress = CloudKitInitialSyncProgress()
        progress.saveStatesTotal = 5
        progress.saveStatesCompleted = 2
        progress.excludePendingSaves()
        XCTAssertEqual(progress.saveStatesTotal, 4)
        progress.excludePendingSaves(2)
        XCTAssertEqual(progress.overallProgress, 1)
        progress.excludePendingSaves()
        XCTAssertEqual(progress.saveStatesTotal, progress.saveStatesCompleted)
    }
}
