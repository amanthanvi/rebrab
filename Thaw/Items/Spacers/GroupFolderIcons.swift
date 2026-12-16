//
//  GroupFolderIcons.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import ImageIO
import UniformTypeIdentifiers

/// The pictures a group's folder icon can show (GRP-003). Each is a PNG Rebrab made from a picked file, under its own
/// support folder, named by a UUID. A saved style names one only by that file name, never by a path, and a name is
/// resolved only inside the folder, so a style from anywhere (an import included) can't make Rebrab read a path of its
/// choosing.
nonisolated enum GroupFolderIcons {
    /// A picked file larger than this is refused before it is read.
    static let maximumFileBytes = 10 * 1024 * 1024
    /// The picture is redrawn at most this many pixels on each side.
    static let maximumPixelSize = 256
    /// A picked image whose header claims more pixels than this on a side, or in all, is refused before it is decoded:
    /// a small file can claim a huge image, and making even a thumbnail decodes all of it.
    static let maximumSourceSide = 8192
    static let maximumSourceArea = 64_000_000

    /// Rebrab's own folder for these pictures, under its support folder.
    static var directory: URL {
        #if DEBUG
            if let directoryForTesting { return directoryForTesting }
        #endif
        return URL.applicationSupportDirectory
            .appending(path: "Rebrab", directoryHint: .isDirectory)
            .appending(path: Constants.bundleIdentifier, directoryHint: .isDirectory)
            .appending(path: "GroupIcons", directoryHint: .isDirectory)
    }

    #if DEBUG
        /// Tests: a scratch folder for the pictures, so a test's are never another test's to sweep. Read when folders
        /// are made, so an app state made inside the scope uses it.
        @TaskLocal static var directoryForTesting: URL?
    #endif

    enum ImportError: LocalizedError, Equatable {
        case tooLarge
        case unreadable
        case couldNotSave

        var errorDescription: String? {
            switch self {
            case .tooLarge: String(localized: "That image is too large. Choose one under 10 MB and 8192 pixels on each side.")
            case .unreadable: String(localized: "That file couldn’t be read as an image.")
            case .couldNotSave: String(localized: "The image couldn’t be saved.")
            }
        }
    }

    /// Re-encodes the picked file as a PNG of at most maximumPixelSize on each side, in directory, and returns its new
    /// name. The original bytes are never kept, and the picked file is never read again.
    static func importImage(from source: URL, into directory: URL = directory) throws -> String {
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max
        guard size <= maximumFileBytes else { throw ImportError.tooLarge }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
            kCGImageSourceShouldCache: false,
        ]
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { throw ImportError.unreadable }
        guard fitsDecodeLimits(width: width, height: height) else { throw ImportError.tooLarge }
        guard let image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary) else {
            throw ImportError.unreadable
        }
        let name = UUID().uuidString + ".png"
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw ImportError.couldNotSave
        }
        let target = directory.appending(path: name, directoryHint: .notDirectory)
        guard let destination = CGImageDestinationCreateWithURL(target as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ImportError.couldNotSave
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ImportError.couldNotSave }
        return name
    }

    /// Whether an image of these pixel dimensions, read from its header, is small enough to decode.
    static func fitsDecodeLimits(width: Int, height: Int) -> Bool {
        guard width > 0, height > 0, width <= maximumSourceSide, height <= maximumSourceSide else { return false }
        return width * height <= maximumSourceArea
    }

    /// Whether name is one Rebrab makes: a UUID and ".png", nothing else, so no separator or "..".
    static func isOwnName(_ name: String) -> Bool {
        guard name.hasSuffix(".png") else { return false }
        let stem = String(name.dropLast(4))
        return UUID(uuidString: stem)?.uuidString == stem
    }

    /// The file a saved name stands for, or nil when the name isn't Rebrab's own or resolves outside directory (a
    /// symlink included).
    static func fileURL(forName name: String, in directory: URL = directory) -> URL? {
        guard isOwnName(name) else { return nil }
        let folder = directory.resolvingSymlinksInPath().standardizedFileURL
        let file = folder.appending(path: name, directoryHint: .notDirectory).resolvingSymlinksInPath().standardizedFileURL
        guard file.deletingLastPathComponent().path == folder.path, FileManager.default.fileExists(atPath: file.path) else {
            return nil
        }
        return file
    }

    /// The picture a saved name stands for, at menu bar size, or nil (then the folder shows its symbol).
    static func image(named name: String, in directory: URL = directory) -> NSImage? {
        guard let url = fileURL(forName: name, in: directory), let image = NSImage(contentsOf: url) else { return nil }
        // About a menu bar glyph's height, as item icons are drawn (MenuBarItemIconChoices.glyphHeight).
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        // A very wide picture must not consume the whole menu bar.
        let scale = min(16 / size.height, 48 / size.width)
        image.size = CGSize(width: size.width * scale, height: size.height * scale)
        return image
    }

    /// Deletes one of Rebrab's own pictures. Any other name is left alone.
    static func remove(_ name: String, in directory: URL = directory) {
        guard let url = fileURL(forName: name, in: directory) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Deletes Rebrab's own pictures that no style names any more, such as a deleted folder's. Only UUID-named PNGs
    /// in directory are touched.
    static func removeUnreferenced(keeping names: Set<String>, in directory: URL = directory) {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in files where isOwnName(name) && !names.contains(name) {
            remove(name, in: directory)
        }
    }

    /// Every one of Rebrab's own pictures in directory, by name, for a set-aside copy (#460): all of them, since a
    /// set-aside can leave any of them unnamed. Throws when one can't be read; none when the folder doesn't exist.
    static func ownPictures(in directory: URL = directory) throws -> [String: Data] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [:] }
        var pictures: [String: Data] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) where isOwnName(name) {
            guard let url = fileURL(forName: name, in: directory) else { continue }
            pictures[name] = try Data(contentsOf: url)
        }
        return pictures
    }
}
