import Foundation
@testable import PVLibrary
import Testing

struct BackupProgressIsolationTests {
    @Test @MainActor
    func cancellingAndRestartingKeepsOnlyTheNewBackup() async throws {
        let coordinator = BackupCoordinator.shared
        defer { coordinator.cancelBackup() }
        coordinator.startBackup(contents: [])
        coordinator.cancelBackup()
        #expect(coordinator.backupState == .idle)
        coordinator.startBackup(contents: [])
        for _ in 0..<200 {
            guard case .inProgress = coordinator.backupState else { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(coordinator.backupState == .done)
        let url = try #require(coordinator.backupURL)
        #expect(FileManager.default.fileExists(atPath: url.path))
        coordinator.cleanupAfterShare()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(coordinator.backupState == .idle)
    }
}
