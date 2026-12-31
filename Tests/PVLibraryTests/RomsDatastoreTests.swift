import Foundation
import PVPrimitives
import PVRealm
import RealmSwift
import Testing
@testable import PVLibrary

struct RomsDatastoreTests {
    private func save(md5: String) -> SaveState {
        let file = FileInfo(fileName: "game.rom")
        let game = Game(id: md5, title: "Game", file: file, systemIdentifier: "test.system", md5: md5, crc: "",
                        isFavorite: false, playCount: 0, lastPlayed: nil, gameDescription: nil, boxBackArtworkURL: nil,
                        developer: nil, publisher: nil, publishDate: nil, genres: nil, referenceURL: nil,
                        releaseID: nil, regionName: nil, regionID: nil, systemShortName: nil, language: nil)
        let project = CoreProject(name: "Fixture", url: URL(fileURLWithPath: "/fixture"), version: "1")
        let core = Core(identifier: "test.core", principleClass: "Fixture", systems: [], project: project)
        return SaveState(id: "save", game: game, core: core, file: FileInfo(fileName: "game.sav"),
                         date: Date(), lastOpened: nil, image: nil, isAutosave: false)
    }

    @Test @RealmActor
    func repairKeepsLocalChangesAndRequiresMatchingGame() async throws {
        let config = Realm.Configuration(inMemoryIdentifier: UUID().uuidString)
        let realm = try await Realm.open(configuration: config)
        let store = try await RomsDatastore(configuration: config)
        let existing = PVSaveState()
        existing.id = "save"
        existing.isAutosave = true
        let system = PVSystem()
        system.identifier = "test.system"
        let game = PVGame()
        game.md5Hash = "ABCD"
        game.system = system
        try await realm.asyncWrite { realm.add(existing) }

        let payload = save(md5: "abcd")
        let missing = try await store.importSave(payload)
        #expect(missing == .unchanged)
        #expect(existing.game == nil)
        try await realm.asyncWrite { realm.add(game) }
        let repaired = try await store.importSave(payload)
        #expect(repaired == .repaired)
        #expect(existing.game?.md5Hash == "ABCD")
        let duplicate = try await store.importSave(save(md5: "OTHER"))
        #expect(duplicate == .unchanged)
        #expect(existing.game?.md5Hash == "ABCD")
        #expect(existing.isAutosave)
    }

    @Test @RealmActor
    func duplicateImportInsertsOnlyOnce() async throws {
        let config = Realm.Configuration(inMemoryIdentifier: UUID().uuidString)
        let realm = try await Realm.open(configuration: config)
        let store = try await RomsDatastore(configuration: config)
        let system = PVSystem()
        system.identifier = "test.system"
        try await realm.asyncWrite { realm.add(system) }
        let payload = save(md5: "ABCD")
        async let first = store.importSave(payload)
        async let second = store.importSave(payload)
        let results = try await [first, second]
        #expect(results.filter { $0 == .inserted }.count == 1)
        #expect(results.filter { $0 == .unchanged }.count == 1)
        #expect(realm.objects(PVSaveState.self).count == 1)
    }

    @Test @RealmActor
    func deletingByImageLeavesOtherSavesIntact() async throws {
        let config = Realm.Configuration(inMemoryIdentifier: UUID().uuidString)
        let realm = try await Realm.open(configuration: config)
        let store = try await RomsDatastore(configuration: config)
        let target = PVSaveState()
        target.image = PVImageFile(withPartialPath: "Saves/Game/one.jpg")
        let other = PVSaveState()
        other.image = PVImageFile(withPartialPath: "Saves/Other/one.jpg")
        try await realm.asyncWrite { realm.add([target, other]) }

        let image = URL(fileURLWithPath: "/Saves/Game/one.jpg")
        try await store.deleteSaveState(file: image)
        try await store.deleteSaveState(file: image)
        #expect(target.isInvalidated)
        #expect(!other.isInvalidated)
    }
}
