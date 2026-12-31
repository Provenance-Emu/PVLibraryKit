import Foundation
@testable import PVLibrary
import PVRealm
import RealmSwift
import Testing

struct FrozenImportGameTests {
    @Test
    func deferredMetadataPreservesConcurrentEdits() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let game = PVGame()
        game.md5Hash = "rom-key"
        game.title = "Before"
        try realm.write { realm.add(game) }
        let saved = FrozenImportGame(game)
        #expect(saved.game.isFrozen)
        let draft = saved.makeDraft()
        #expect(draft.realm == nil)
        draft.title = "Automatic"
        draft.developer = "Publisher"
        draft.requiresSync = false
        try realm.write {
            game.title = "My title"
            game.isFavorite = true
        }
        let result = try saved.applying(ImportedGameMetadata(draft), in: realm)
        let updated = try #require(result)
        #expect(updated.game.title == "My title")
        #expect(updated.game.isFavorite)
        #expect(updated.game.developer == "Publisher")
        #expect(!updated.game.requiresSync)
        #expect(saved.game.title == "Before")
    }

    @Test
    func deletedAndReimportedRowsAreUntouched() throws {
        let realm = try Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString))
        let game = PVGame()
        game.md5Hash = "rom-key"
        try realm.write { realm.add(game) }
        let saved = FrozenImportGame(game)
        let changes = ImportedGameMetadata(saved.makeDraft())
        try realm.write { realm.delete(game) }
        #expect(try saved.applying(changes, in: realm) == nil)
        let replacement = PVGame()
        replacement.md5Hash = "rom-key"
        try realm.write { realm.add(replacement) }
        #expect(try saved.applying(changes, in: realm) == nil)
    }
}
