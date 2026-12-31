import Foundation
import PVRealm
import RealmSwift
import Testing

struct SaveSizeIsolationTests {
    @Test @MainActor
    func managedFileSizesCanBeReadAndInvalidated() async throws {
        let realm = try await Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("slot.sav")
        let image = directory.appendingPathComponent("slot.jpg")
        try Data([1, 2]).write(to: file)
        try Data([3, 4, 5]).write(to: image)
        let save = PVSaveState()
        save.file = PVFile(withURL: file)
        save.image = PVImageFile(withURL: image, relativeRoot: .platformDefault)
        try realm.write { realm.add(save) }
        defer { save.clearSizeCache() }
        let size = await save.sizeAsync()
        #expect(size == 5)
        #expect(save.size == 5)
        try realm.write { save.image = nil }
        save.clearSizeCache()
        let updated = await save.sizeAsync()
        #expect(updated == 2)
    }
}
