import Foundation
import PVRealm
import RealmSwift

/// Only managed rows enter this initializer. Realm guarantees frozen objects are immutable
/// and readable on any thread. The live source is never retained or exposed by this wrapper.
struct FrozenImportGame: @unchecked Sendable {
    let game: PVGame

    init(_ managed: PVGame) {
        game = managed.freeze()
    }

    /// Metadata lookup mutates its argument. Give it a fresh, unmanaged object without
    /// live links to the system, saves, related files or any other Realm rows.
    func makeDraft() -> PVGame {
        let draft = PVGame()
        draft.id = game.id
        draft.md5Hash = game.md5Hash
        draft.systemIdentifier = game.systemIdentifier
        draft.romPath = game.romPath
        if let url = game.file?.url { draft.file = PVFile(withURL: url) }
        draft.title = game.title
        draft.requiresSync = game.requiresSync
        draft.customArtworkURL = game.customArtworkURL
        draft.originalArtworkURL = game.originalArtworkURL
        draft.romSerial = game.romSerial
        draft.gameDescription = game.gameDescription
        draft.boxBackArtworkURL = game.boxBackArtworkURL
        draft.developer = game.developer
        draft.publisher = game.publisher
        draft.publishDate = game.publishDate
        draft.genres = game.genres
        draft.referenceURL = game.referenceURL
        draft.releaseID = game.releaseID
        draft.regionName = game.regionName
        draft.regionID = game.regionID
        draft.systemShortName = game.systemShortName
        return draft
    }

    /// Merge only fields that still match the imported version. Never resurrect a deleted
    /// row or write metadata to a replacement import of the same ROM.
    func applying(_ changes: ImportedGameMetadata, in realm: Realm) throws -> FrozenImportGame? {
        let updated = try realm.write { () -> PVGame? in
            guard let row = realm.object(ofType: PVGame.self, forPrimaryKey: game.md5Hash),
                  row.id == game.id, row.systemIdentifier == game.systemIdentifier else { return nil }
            changes.apply(to: row, ifUnchangedFrom: game)
            return row
        }
        return updated.map(FrozenImportGame.init)
    }
}

/// Only lookup results cross back to the writer. User state and relationships stay in Realm.
struct ImportedGameMetadata: Sendable {
    let title: String
    let requiresSync: Bool
    let customArtworkURL: String
    let originalArtworkURL: String
    let romSerial: String?
    let gameDescription: String?
    let boxBackArtworkURL: String?
    let developer: String?
    let publisher: String?
    let publishDate: String?
    let genres: String?
    let referenceURL: String?
    let releaseID: String?
    let regionName: String?
    let regionID: Int?
    let systemShortName: String?
    let artworkFile: URL?

    init(_ draft: PVGame) {
        title = draft.title
        requiresSync = draft.requiresSync
        customArtworkURL = draft.customArtworkURL
        originalArtworkURL = draft.originalArtworkURL
        romSerial = draft.romSerial
        gameDescription = draft.gameDescription
        boxBackArtworkURL = draft.boxBackArtworkURL
        developer = draft.developer
        publisher = draft.publisher
        publishDate = draft.publishDate
        genres = draft.genres
        referenceURL = draft.referenceURL
        releaseID = draft.releaseID
        regionName = draft.regionName
        regionID = draft.regionID
        systemShortName = draft.systemShortName
        artworkFile = draft.originalArtworkFile?.url
    }

    func apply(to row: PVGame, ifUnchangedFrom original: PVGame) {
        func merge<Value: Equatable>(_ field: ReferenceWritableKeyPath<PVGame, Value>, _ value: Value) {
            if row[keyPath: field] == original[keyPath: field], row[keyPath: field] != value {
                row[keyPath: field] = value
            }
        }

        merge(\.title, title)
        merge(\.requiresSync, requiresSync)
        merge(\.customArtworkURL, customArtworkURL)
        merge(\.romSerial, romSerial)
        merge(\.gameDescription, gameDescription)
        merge(\.boxBackArtworkURL, boxBackArtworkURL)
        merge(\.developer, developer)
        merge(\.publisher, publisher)
        merge(\.publishDate, publishDate)
        merge(\.genres, genres)
        merge(\.referenceURL, referenceURL)
        merge(\.releaseID, releaseID)
        merge(\.regionName, regionName)
        merge(\.regionID, regionID)
        merge(\.systemShortName, systemShortName)
        if row.originalArtworkFile == nil, row.originalArtworkURL == original.originalArtworkURL {
            row.originalArtworkURL = originalArtworkURL
            if let artworkFile {
                row.originalArtworkFile = PVImageFile(withURL: artworkFile, relativeRoot: .documents)
            }
        }
    }
}
