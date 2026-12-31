//
//  PVSaveState.swift
//  Provenance
//
//  Created by Joseph Mattiello on 3/11/18.
//  Copyright © 2018 James Addyman. All rights reserved.
//

import Foundation
import os
import PVSupport
import RealmSwift
import PVLogging
import PVPrimitives
import PVMediaCache

@objcMembers
public final class PVSaveState: RealmSwift.Object, Identifiable, Filed, LocalFileProvider {
    @Persisted(wrappedValue: UUID().uuidString, primaryKey: true) public var id: String
    @Persisted public var game: PVGame!
    @Persisted public var core: PVCore!
    @Persisted public var file: PVFile?
    @Persisted public var date: Date = Date()
    @Persisted public var lastOpened: Date?
    @Persisted public var image: PVImageFile?
    @Persisted public var isAutosave: Bool = false

    @Persisted public var isPinned: Bool = false
    @Persisted public var isFavorite: Bool = false

    @Persisted public var userDescription: String? = nil
    
    // CloudKit sync properties
    @Persisted public var cloudRecordID: String? // CloudKit record ID for on-demand downloads
    @Persisted public var isDownloaded: Bool = true // Whether the file is downloaded locally
    @Persisted public var fileSize: Int = 0 // File size in bytes
    @Persisted public var lastUploadedDate: Date?
    
    @Persisted public var createdWithCoreVersion: String!

    /// Keep the dictionary inside its lock so access never requires unsafe isolation.
    private static let sizeCache = OSAllocatedUnfairLock(initialState: [String: UInt64]())

    public convenience init(withGame game: PVGame, core: PVCore, file: PVFile, date: Date = Date(), image: PVImageFile? = nil, isAutosave: Bool = false, isPinned: Bool = false, isFavorite: Bool = false, userDescription: String? = nil, createdWithCoreVersion: String? = nil) {
        self.init()
        self.game = game
        self.file = file
        self.image = image
        self.date = date
        self.isAutosave = isAutosave
        self.isPinned = isPinned
        self.isFavorite = isFavorite
        self.userDescription = userDescription
        self.core = core
        self.createdWithCoreVersion = createdWithCoreVersion ?? core.projectVersion
    }

    public static func == (lhs: PVSaveState, rhs: PVSaveState) -> Bool {
        return lhs.file?.url == rhs.file?.url
    }
}

public extension PVSaveState {
    /// Synchronous size calculation - returns the combined size of the save state file and image
    var size: UInt64 {
        let saveID = id
        // Check cache first
        if let cachedSize = PVSaveState.sizeCache.withLock({ $0[saveID] }) {
            return cachedSize
        }

        // Calculate size if not cached
        let calculatedSize = (file?.size ?? 0) + (image?.size ?? 0)

        // Store in cache
        PVSaveState.sizeCache.withLock { $0[saveID] = calculatedSize }

        return calculatedSize
    }

    /// Asynchronous size calculation - calculates the size on a background thread
    /// - Returns: The combined size of the save state file and image
    func sizeAsync(isolation: isolated (any Actor)? = #isolation) async -> UInt64 {
        let saveID = id
        if let cachedSize = PVSaveState.sizeCache.withLock({ $0[saveID] }) {
            return cachedSize
        }

        // Snapshot Realm fields on the caller's executor before moving filesystem reads off it.
        let sources = [file, image].compactMap { $0?.sizeSource }
        let calculatedSize = await Task.detached(priority: .utility) {
            sources.reduce(UInt64.zero) { $0 + ($1.bytes ?? 0) }
        }.value
        PVSaveState.sizeCache.withLock { $0[saveID] = calculatedSize }
        return calculatedSize
    }

    /// Clear the size cache for this save state
    func clearSizeCache() {
        let saveID = id
        _ = PVSaveState.sizeCache.withLock { $0.removeValue(forKey: saveID) }
    }

    /// Clear the entire size cache
    static func clearAllSizeCaches() {
        PVSaveState.sizeCache.withLock { $0.removeAll() }
    }
}
