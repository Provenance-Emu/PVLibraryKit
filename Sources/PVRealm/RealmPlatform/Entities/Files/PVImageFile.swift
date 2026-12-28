//
//  PVImageFile.swift
//  PVLibrary
//
//  Created by Joseph Mattiello on 7/23/18.
//  Copyright © 2018 Provenance Emu. All rights reserved.
//

import Foundation
import PVSupport
import RealmSwift
import PVRealm
#if canImport(UIKit)
import UIKit
#else
import AppKit
import CoreGraphics
#endif
import PVLogging
import PVFileSystem

@objcMembers
public final class PVImageFile: PVFile {
    @Persisted public internal(set) dynamic var _cgsize: String!
    @Persisted public var ratio: Float = 0.0
    @Persisted public var width: Int = 0
    @Persisted public var height: Int = 0
    @Persisted public var layout: String = ""

    public convenience init(withPartialPath partialPath: String, relativeRoot: RelativeRoot = RelativeRoot.platformDefault) {
        self.init()
        self.relativeRoot = relativeRoot
        self.partialPath = partialPath
//        Task {
//            await calculateSizeData()
//        }
        calculateSizeData()
    }

    public convenience init(withURL url: URL, relativeRoot: RelativeRoot = RelativeRoot.platformDefault) {
        self.init()
        self.relativeRoot = relativeRoot
        let partialPath = relativeRoot.createRelativePath(fromURL: url)
        self.partialPath = partialPath

        calculateSizeData()
//        Task{
//            await calculateSizeData()
//        }
    }

    private func calculateSizeData() {
        guard let path = url?.path, FileManager.default.fileExists(atPath: path) else {
            cgsize = .zero
            return
        }
        #if canImport(UIKit)
        let image = UIImage(contentsOfFile: path)
        #else
        let image = NSImage(contentsOfFile: path)
        #endif
        guard let image else {
            ELOG("Failed to load image from path <\(path)>")
            cgsize = .zero
            return
        }
        cgsize = image.size
    }

    public private(set) var cgsize: CGSize {
        get {
            guard let stored = _cgsize else { return .zero }
            #if os(macOS)
            return NSSizeFromString(stored)
            #else
            return NSCoder.cgSize(for: stored)
            #endif
        }
        set {
            width = Int(newValue.width)
            height = Int(newValue.height)
            layout = newValue.width > newValue.height ? "landscape" : "portrait"
            let shorterSide = min(newValue.width, newValue.height)
            ratio = shorterSide > 0 ? Float(max(newValue.width, newValue.height) / shorterSide) : 0
            #if os(macOS)
            _cgsize = NSStringFromSize(newValue)
            #else
            _cgsize = NSCoder.string(for: newValue)
            #endif
        }
    }
}
