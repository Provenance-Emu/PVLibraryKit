@testable import PVLibrary
import Testing

struct DirectoryDelayTests {
    @Test
    func cancellingStartSkipsTheWatcher() async {
        let task = Task {
            try await delay(2) { Issue.record("Cancelled watcher was started") }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test
    func startupErrorsReachTheCaller() async {
        struct StartupError: Error {}
        await #expect(throws: StartupError.self) {
            try await delay(0) { throw StartupError() }
        }
    }
}
