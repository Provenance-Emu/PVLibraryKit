import Foundation
@testable import PVLibrary
import Testing

struct SkinImportCleanupTests {
    private struct Importer: SkinImporterServicing {
        func importSkin(from url: URL) async throws {
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
    }

    @Test(arguments: ["Imports", "MyImports"])
    func cleanupRequiresAnImporterAndAnImportFolder(_ folder: String) async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let directory = base.appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("skin.deltaskin")
        try Data([1]).write(to: url)
        let injector = SkinImporterInjector()
        await #expect(throws: GameImporterError.self) { try await injector.importSkin(from: url) }
        #expect(FileManager.default.fileExists(atPath: url.path))
        injector.service = Importer()
        try await injector.importSkin(from: url)
        #expect(FileManager.default.fileExists(atPath: url.path) == (folder != "Imports"))
    }
}
