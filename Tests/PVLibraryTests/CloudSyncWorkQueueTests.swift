import Foundation
import XCTest
@testable import PVLibrary

final class CloudSyncWorkQueueTests: XCTestCase {
    func testRunningQueueAdmitsWork() async {
        let queue = OperationQueue()
        let admitted = await queue.admitCloudSyncWork()
        XCTAssertTrue(admitted)
    }

    func testQueueCancellationResumesWaiterWithoutRunningWork() async throws {
        let queue = OperationQueue()
        queue.isSuspended = true
        defer { queue.isSuspended = false }
        let done = expectation(description: "Canceled ticket")
        let task = Task {
            let admitted = await queue.admitCloudSyncWork()
            XCTAssertFalse(admitted)
            done.fulfill()
        }
        defer { task.cancel() }
        for _ in 0..<500 where queue.operationCount == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(queue.operationCount, 1)
        queue.cancelAllOperations()
        queue.isSuspended = false
        await fulfillment(of: [done], timeout: 5)
    }

    func testTaskCancellationDoesNotRequireQueueToResume() async throws {
        let queue = OperationQueue()
        queue.isSuspended = true
        defer { queue.isSuspended = false }
        let done = expectation(description: "Canceled caller")
        let task = Task {
            let admitted = await queue.admitCloudSyncWork()
            XCTAssertFalse(admitted)
            done.fulfill()
        }
        for _ in 0..<500 where queue.operationCount == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(queue.operationCount, 1)
        task.cancel()
        await fulfillment(of: [done], timeout: 5)
    }
}
