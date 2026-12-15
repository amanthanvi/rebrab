//
//  HostItemImageCache.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import os
import ThawModuleKit

/// The pictures of other apps' menu bar items, as Rebrab itself took them for Layout.
///
/// On macOS 27 an app has no window for another app's menu bar item: MenuBarAgent draws every item. Rebrab
/// takes the pictures by the item's frame on the bar, through its own capture pipeline, and keeps them in
/// its image cache file. A widget's "another item's image" step only reads that file, read-only. It starts
/// no capture and asks for no permission.
///
/// The file outlives the permission, so the host says whether its pictures are valid: it writes `validKey` as false
/// when Screen Recording is missing or revoked or app icons are turned on, and as true otherwise. It deletes the file
/// only when Screen Recording is missing or revoked: with app icons on the file is still its own cache.
///
/// The cache is saved only when a capture changes something, and captures happen only while Search, Layout or the
/// Rebrab Bar is shown, so its age says nothing and the last saved picture is shown however old. A file from a
/// format this build doesn't know, a host that hasn't said its pictures are valid, or Rebrab set to draw app icons
/// instead of pictures, gives no picture.
enum HostItemImageCache {
    /// The most of the file that is read: a cache bigger than this is ignored.
    static let sizeLimit = 64 * 1024 * 1024
    /// The host's key that says its pictures are valid: written true while Screen Recording is on and app icons are
    /// off, false otherwise. Pinned to `ItemImageValidity.key` in the app by a test. Missing reads as not valid.
    static let validKey = "RebrabItemImagesValid"
    /// The format of the file this build reads. Rebrab bumps it when the pictures change in a way old ones would mislead;
    /// a file of another version is not read. Pinned to MenuBarItemImageCacheDiskStore.cacheVersion by a test in the app.
    static let supportedVersion = 12
    /// The host's setting that draws app icons instead of pictures, which makes the cache not what is on the bar.
    static let appIconsKey = "AlwaysUseAppIconForMenuBarItems"

    /// Where Rebrab keeps the cache: its bundle's folder in Caches.
    static func fileURL(host: String, caches: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first) -> URL? {
        caches?.appending(path: host, directoryHint: .isDirectory).appending(path: "imageCache.plist", directoryHint: .notDirectory)
    }

    /// What the file says: its pictures by item identifier (`bundle:title`).
    struct Parsed: Equatable, Sendable {
        var images: [String: Data]
    }

    /// Reads the cache's plist. Nothing for a file that isn't the cache's own, or of another version, so a bad or
    /// foreign file gives no picture and does no harm.
    static func parse(_ data: Data) -> Parsed? {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              root["version"] as? Int == supportedVersion,
              let images = root["images"] as? [String: [String: Any]]
        else { return nil }
        return Parsed(images: images.compactMapValues { $0["png"] as? Data }.filter { isPNG($0.value) })
    }

    /// The pictures in the file, by item identifier, without the host's say-so, for tests of the format.
    static func images(in data: Data) -> [String: Data] {
        parse(data)?.images ?? [:]
    }

    private static func isPNG(_ data: Data) -> Bool {
        data.starts(with: [0x89, 0x50, 0x4E, 0x47]) && data.count <= 4 * 1024 * 1024
    }

    /// Reads the cache now, with every rule. Empty when there is no file, it is too big, unreadable or of another
    /// version, when the host hasn't said its pictures are valid, or when app icons are on. `isValid` and
    /// `usesAppIcons` stand in for the host's defaults in tests.
    static func read(
        host: String? = ModuleLaunchEnvironment.hostBundleIdentifier(),
        file: URL? = nil,
        isValid: Bool? = nil,
        usesAppIcons: Bool? = nil
    ) -> [String: Data] {
        shared.read(host: host, file: file, isValid: isValid, usesAppIcons: usesAppIcons)
    }

    private struct Stamp: Equatable {
        var url: URL
        var modified: Date
        var size: Int
    }

    /// The reader every call goes through, so an unchanged file is parsed once.
    static let shared = Reader()

    /// Parses the file again only when its modification date or size changed.
    final class Reader: @unchecked Sendable {
        private let state = OSAllocatedUnfairLock<(stamp: Stamp?, parsed: Parsed?)>(initialState: (nil, nil))
        /// How many times the file was parsed, for tests.
        private let parses = OSAllocatedUnfairLock(initialState: 0)
        var parseCount: Int { parses.withLock { $0 } }

        func read(host: String?, file: URL?, isValid: Bool?, usesAppIcons: Bool?) -> [String: Data] {
            let defaults = host.flatMap(UserDefaults.init(suiteName:))
            let appIcons = usesAppIcons ?? defaults?.bool(forKey: HostItemImageCache.appIconsKey) ?? false
            // The host's say-so is read each time (a defaults read costs nothing); the file only when it changed.
            let valid = isValid ?? defaults?.bool(forKey: HostItemImageCache.validKey) ?? false
            guard valid, !appIcons, let url = file ?? host.flatMap({ HostItemImageCache.fileURL(host: $0) }),
                  let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = values.fileSize, size <= HostItemImageCache.sizeLimit, let modified = values.contentModificationDate
            else { return [:] }
            let stamp = Stamp(url: url, modified: modified, size: size)
            // An unchanged file is not read again, whether or not it held a cache.
            let hit: Parsed?? = state.withLock { held in held.stamp == stamp ? .some(held.parsed) : nil }
            let parsed: Parsed?
            if let hit {
                parsed = hit
            } else {
                parsed = (try? Data(contentsOf: url)).flatMap(HostItemImageCache.parse)
                parses.withLock { $0 += 1 }
                state.withLock { $0 = (stamp, parsed) }
            }
            return parsed?.images ?? [:]
        }
    }
}
