//
//  RomsDatastore.swift
//  PVLibrary
//
//  Created by Joseph Mattiello on 4/29/25.
//

import Foundation
import RealmSwift
import PVPrimitives

/// Owns the actor-bound Realm. Only values and identifiers cross the sync boundary.
@RealmActor
final class RomsDatastore {
    private let realm: Realm
    private let fileManager: FileManager

    init(configuration: Realm.Configuration = .defaultConfiguration) async throws {
        realm = try await Realm.open(configuration: configuration)
        fileManager = .default
    }

    enum ImportResult: Sendable {
        case inserted, repaired, unchanged
    }

    /// Preserve existing saves, restoring a missing game link when the ROM is available.
    func importSave(_ save: SaveState) async throws -> ImportResult {
        let md5 = save.game.md5Hash.uppercased()
        if let existing = realm.object(ofType: PVSaveState.self, forPrimaryKey: save.id),
           existing.game?.system != nil || realm.object(ofType: PVGame.self, forPrimaryKey: md5) == nil {
            return .unchanged
        }

        // Acquiring the write can suspend and refresh the Realm. Resolve both rows again inside it.
        return try await realm.asyncWrite {
            if let existing = realm.object(ofType: PVSaveState.self, forPrimaryKey: save.id) {
                guard existing.game?.system == nil,
                      let game = realm.object(ofType: PVGame.self, forPrimaryKey: md5) else {
                    return .unchanged
                }
                existing.game = game
                return .repaired
            }
            let newSave = realm.buildSaveState(from: save)
            realm.add(newSave, update: .all)
            DLOG("Added new save \(newSave.debugDescription)")
            return .inserted
        }
    }

    /// deletes all saves that do NOT exist in the file system, but exist in the database. this will happen when the user deletes on a different device, or outside of the app and the app is opened. the app won't get a notification in this case, we have to manually do this check
    func deleteSaveStatesRemoveWhileApplicationClosed() async throws {
        try await realm.asyncWrite {
            realm.objects(PVSaveState.self).forEach { save in
                guard let file = save.file,
                      let url = file.url
                else {
                    return
                }
                let saveUrl = url.appendingPathExtension("json").pathDecoded
                if !fileManager.fileExists(atPath: saveUrl) {
                    ILOG("save: \(saveUrl) does NOT exist, removing from datastore")
                    realm.delete(save)
                }
            }
        }
    }
    
    /// tries to delete save state from the database
    /// - Parameter file: file is used to query for the save state in the database attempt to delete
    func deleteSaveState(file: URL) async throws {
        DLOG("attempting to query PVSaveState by file: \(file)")
        let gameDirectory = file.parentPathComponent
        let savesDirectory = file.deletingLastPathComponent().parentPathComponent
        let partialPath = "\(savesDirectory)/\(gameDirectory)/\(file.lastPathComponent)"
        let imageField = NSExpression(forKeyPath: \PVSaveState.image.self).keyPath
        let partialPathField = NSExpression(forKeyPath: \PVImageFile.partialPath.self).keyPath
        let predicate = NSPredicate(format: "\(imageField).\(partialPathField) CONTAINS[c] %@", partialPath)
        let results = realm.objects(PVSaveState.self).filter(predicate)
        DLOG("saves found: \(results.count)")
        guard let save: PVSaveState = results.first
        else {
            return
        }
        ILOG("""
        removing save: \(partialPath)
        full file: \(file)
        """)
        try await realm.asyncWrite {
            guard !save.isInvalidated else { return }
            realm.delete(save)
        }
    }
    
    /// deletes all games that do NOT exist in the file system, but exist in the database. this will happen when the user deletes on a different device, or outside of the app and the app is opened. the app won't get a notification in this case, we have to manually do this check
    /// - Parameter romsPath: rull ROMs path
    func deleteGamesDeletedWhileApplicationClosed(romsPath: URL) async {
        for (_, game) in RomDatabase.gamesCache {
            let gameUrl = romsPath.appendingPathComponent(game.romPath)
            DLOG("""
            rom partial path: \(game.romPath)
            full game URL: \(gameUrl)
            """)
            guard !fileManager.fileExists(atPath: gameUrl.pathDecoded)
            else {
                continue
            }
            do {
                if let gameToDelete = realm.object(ofType: PVGame.self, forPrimaryKey: game.md5Hash) {
                    ILOG("\(gameUrl) does NOT exists, removing from datastore")
                    try await deleteGame(gameToDelete)
                }
            } catch {
                ELOG("error deleting \(gameUrl), \(error)")
            }
        }
    }
    
    /// tries to delete game from database
    /// - Parameter md5Hash: hash used to query for the game in the database
    func deleteGame(md5Hash: String) async throws {
        guard let game: PVGame = realm.object(ofType: PVGame.self, forPrimaryKey: md5Hash.uppercased())
        else {
            return
        }
        ILOG("deleting \(game.fileName) from datastore")
        try await deleteGame(game)
    }
    
    /// helper to delete saves/cheats/recentPlays/screenShots related to the game
    /// - Parameter game: game entity to delete related entities
    private func deleteGame(_ game: PVGame) async throws {
        // Make a frozen copy of the game before deletion to use for cache removal
        let frozenGame = game.freeze()
        
        try await realm.asyncWrite {
            guard !game.isInvalidated else { return }
            // Delete related objects if they exist
            if !game.saveStates.isInvalidated {
                game.saveStates.forEach { save in
                    if !save.isInvalidated {
                        realm.delete(save)
                    }
                }
            }
            if !game.cheats.isInvalidated {
                game.cheats.forEach { cheat in
                    if !cheat.isInvalidated {
                        realm.delete(cheat)
                    }
                }
            }
            if !game.recentPlays.isInvalidated {
                game.recentPlays.forEach { play in
                    if !play.isInvalidated {
                        realm.delete(play)
                    }
                }
            }
            if !game.screenShots.isInvalidated {
                game.screenShots.forEach { screenshot in
                    if !screenshot.isInvalidated {
                        realm.delete(screenshot)
                    }
                }
            }
            realm.delete(game)
            
            // Use the more efficient cache removal instead of reloading the entire cache
            RomDatabase.removeGameFromCache(frozenGame)
        }
    }
}

