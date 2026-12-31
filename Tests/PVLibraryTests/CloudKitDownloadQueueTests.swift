import Foundation
import XCTest
@testable import PVLibrary

final class CloudKitDownloadQueueTests: XCTestCase {
    @MainActor
    private func enqueue(_ queue: CloudKitDownloadQueue, _ key: String, onDemand: Bool = false) async throws {
        try await queue.queueDownload(md5: key, title: key, fileSize: 1, systemIdentifier: "test", onDemand: onDemand)
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Queue did not reach its expected state")
    }

    @MainActor
    func testAutomaticSelectionAndFailureReleaseSlotForRetry() async throws {
        let tracker = SyncProgressTracker()
        var calls = 0
        let queue = CloudKitDownloadQueue(progressTracker: tracker) { _ in
            calls += 1
            if calls == 1 { throw CloudSyncError.missingDependency }
        }
        try await enqueue(queue, "A")
        XCTAssertEqual(queue.queueCount, 1)
        XCTAssertEqual(calls, 0)
        tracker.databaseSynced = true
        try await waitUntil { queue.failedCount == 1 }
        queue.retryDownload(md5: "A")
        try await waitUntil { calls == 2 && queue.activeCount == 0 }
        XCTAssertEqual(queue.failedCount, 0)
        XCTAssertEqual(queue.queueCount, 0)
    }

    @MainActor
    func testCancelThenRetryUsesSeparateTask() async throws {
        let tracker = SyncProgressTracker()
        tracker.databaseSynced = true
        var calls = 0
        let queue = CloudKitDownloadQueue(progressTracker: tracker) { _ in
            calls += 1
            if calls == 1 { try await Task.sleep(for: .seconds(30)) }
        }
        try await enqueue(queue, "A")
        try await waitUntil { calls == 1 }
        queue.cancelDownload(md5: "A")
        XCTAssertEqual(queue.failedCount, 1)
        queue.retryDownload(md5: "A")
        try await waitUntil { calls == 2 && queue.activeCount == 0 }
        XCTAssertTrue(tracker.failedDownloads.isEmpty)
    }

    @MainActor
    func testPauseAndConcurrencyLimit() async throws {
        let tracker = SyncProgressTracker()
        tracker.databaseSynced = true
        let queue = CloudKitDownloadQueue(progressTracker: tracker) { _ in
            try await Task.sleep(for: .seconds(30))
        }
        queue.pause(reason: .emulation)
        for key in ["A", "B", "C", "D"] {
            try await enqueue(queue, key)
        }
        XCTAssertEqual(queue.activeCount, 0)
        queue.resume(reason: .emulation)
        #if os(tvOS)
        XCTAssertEqual(queue.activeCount, 2)
        #else
        XCTAssertEqual(queue.activeCount, 3)
        #endif
        XCTAssertEqual(queue.queueCount + queue.activeCount, 4)
        queue.cancelAllDownloads()
        XCTAssertEqual(queue.activeCount + queue.queueCount, 0)
    }

    @MainActor
    func testOnDemandCanStartBeforeAutomaticDownloads() async throws {
        let tracker = SyncProgressTracker()
        var requests: [String] = []
        let queue = CloudKitDownloadQueue(progressTracker: tracker) { requests.append($0.title) }
        try await enqueue(queue, "A")
        try await enqueue(queue, "B", onDemand: true)
        XCTAssertTrue(tracker.isActive)
        XCTAssertFalse(tracker.currentOperation.isEmpty)
        try await waitUntil { requests == ["B"] }
        XCTAssertEqual(queue.queueCount, 1)
        queue.cancelAllDownloads()
    }

    @MainActor
    func testRetryWaitsForCanceledWriterToFinish() async throws {
        let tracker = SyncProgressTracker()
        tracker.databaseSynced = true
        var calls = 0
        var finishing: CheckedContinuation<Void, Never>?
        let queue = CloudKitDownloadQueue(progressTracker: tracker) { _ in
            calls += 1
            if calls == 1 { await withCheckedContinuation { finishing = $0 } }
        }
        try await enqueue(queue, "A")
        try await waitUntil { finishing != nil }
        queue.cancelDownload(md5: "A")
        queue.retryDownload(md5: "A")
        XCTAssertEqual(queue.queueCount, 1)
        XCTAssertEqual(queue.activeCount, 0)
        finishing?.resume()
        try await waitUntil { calls == 2 && queue.activeCount == 0 }
        XCTAssertEqual(queue.failedCount, 0)
    }
}
