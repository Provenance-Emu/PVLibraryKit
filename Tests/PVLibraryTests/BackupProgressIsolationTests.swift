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

    @Test @MainActor
    func inFlightRestoreCannotBeResetOrReplaced() async throws {
        let coordinator = BackupCoordinator.shared
        defer { coordinator.resetRestoreState() }
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        coordinator.startRestore(from: missing, contents: [])
        coordinator.resetRestoreState()
        #expect(coordinator.restoreState == .inProgress(.restoring))
        coordinator.startRestore(from: missing.appendingPathExtension("second"), contents: [])
        for _ in 0..<200 {
            guard case .inProgress = coordinator.restoreState else { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard case .error = coordinator.restoreState else {
            Issue.record("The missing restore archive must report an error")
            return
        }
        coordinator.resetRestoreState()
        #expect(coordinator.restoreState == .idle)
    }
}
