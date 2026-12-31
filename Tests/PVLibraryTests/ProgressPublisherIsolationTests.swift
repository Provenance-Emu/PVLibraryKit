import Combine
import Foundation
@testable import PVLibrary
import XCTest

final class ProgressPublisherIsolationTests: XCTestCase {
    func testConcurrentSetDeliversOrderedSnapshotsOnMain() async {
        let values = await ConcurrentSet(fromSet: Set([1]))
        let received = expectation(description: "Initial count and both changes")
        received.expectedFulfillmentCount = 3
        let updated = expectation(description: "Both set snapshots")
        updated.expectedFulfillmentCount = 2
        var expectedCounts = [1, 2, 1].makeIterator()
        var expectedSets = [Set([1, 2]), Set([2])].makeIterator()
        let counts = await values.countPublisher.sink { count in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(count, expectedCounts.next())
            received.fulfill()
        }
        let snapshots = await values.publisher.sink { value in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(value, expectedSets.next())
            updated.fulfill()
        }
        await values.insert(2)
        _ = await values.remove(1)
        await fulfillment(of: [received, updated], timeout: 5)
        withExtendedLifetime((counts, snapshots)) {}
    }

    func testFileCopyReplaysCurrentOperationAndDeliversUpdates() async {
        let tracker = FileCopyProgressTracker.shared
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let id = await tracker.startCopyOperation(sourceURL: file, destinationURL: file.appendingPathExtension("copy"))
        let started = expectation(description: "Current operation")
        let copied = expectation(description: "Updated operation")
        let token = tracker.progressPublisher.sink { operations in
            guard let operation = operations.first(where: { $0.id == id }) else { return }
            switch operation.status {
            case .pending: started.fulfill()
            case .copying where operation.copiedBytes == 8: copied.fulfill()
            default: break
            }
        }
        await tracker.updateProgress(operationId: id, copiedBytes: 8, status: .copying)
        await fulfillment(of: [started, copied], timeout: 5, enforceOrder: true)
        token.cancel()
        await tracker.cancelCopyOperation(operationId: id)
    }
}
