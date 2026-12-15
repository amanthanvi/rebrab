//
//  SetAsideCopy.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import MenuBarControlCore

/// A copy of saved data this build can't read, made before Rebrab saves anything in its place (#460): the group and
/// folder stores when the user sets them aside, and the retained-snapshot list when Rebrab does so itself.
///
/// One binary property list per copy, in `SetAside` beside `LayoutBackups`, never inside it (that folder's ring prune
/// deletes any `layout-*.json` past ten). The top level is an array holding one record, so `defaults import`, which
/// replaces a whole domain, refuses the file. A copy counts only once it has been read back equal to what was
/// collected. Nothing reads a copy back into the app: it's kept for a later version, or for a person to look at.
nonisolated enum SetAsideCopy {
    static let formatVersion = 1
    /// Rebrab's own copies kept, newest first by name. The user's are never pruned.
    static let keepAutomatic = 3

    /// Where copies go instead, for tests (`.scratchDefaults` sets it).
    @TaskLocal static var directoryOverride: URL?

    #if DEBUG
        /// Writes a copy's bytes in place of the atomic write, so a test can make the read-back disagree.
        @TaskLocal static var writeForTesting: (@Sendable (Data, URL) throws -> Void)?
    #endif

    /// Who made the copy, which is also its file name's prefix.
    enum Kind: String, Sendable {
        case user
        case automatic = "auto"

        var prefix: String {
            "unreadable-\(rawValue)-"
        }
    }

    enum Failure: Error, Equatable, Sendable {
        /// What was collected isn't a property list.
        case encodeFailed
        /// The folder or the file couldn't be written, or a test run named no folder (directory()).
        case writeFailed
        /// The file read back differs from what was collected, or can't be read.
        case readBackFailed
    }

    /// What a copy holds: the parts it was made for (fixed words), each defaults value by key, as stored, and any
    /// files by name.
    struct Contents {
        var parts: [String]
        var defaults: [String: Any]
        var pictures: [String: Data] = [:]
    }

    /// ~/Library/Application Support/Rebrab/<bundle ID>/SetAside, beside LayoutBackups.
    static func defaultDirectory(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        bundleID: String? = Bundle.main.bundleIdentifier
    ) -> URL {
        LayoutBackups.directory(home: home, bundleID: bundleID)
            .deletingLastPathComponent()
            .appending(path: "SetAside", directoryHint: .isDirectory)
    }

    /// The variables Xcode sets in a test host, as TestHostEnvironment reads them. Any one means a test run here, with
    /// no build gate: a test run's copy is refused, which is the safe side (#460, N-R2).
    static let testHostKeys = ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"]

    /// The folder copies go to: the override, else the default. None under a test run that named no folder (#460, N6):
    /// a test's copies go only to its own scratch folder (`.scratchDefaults`), so a copy is refused there, and the store
    /// it was for stays as it is. That covers a test host's own startup too.
    static func directory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        if let directoryOverride { return directoryOverride }
        if testHostKeys.contains(where: { environment[$0] != nil }) { return nil }
        return defaultDirectory()
    }

    /// Writes contents to a new file in folder and reads it back. Throws, leaving no file, unless the file read back
    /// equals what was written.
    @discardableResult
    static func write(_ contents: Contents, kind: Kind, in folder: URL?, now: Date = Date(), build: String = BuildIdentity.current) throws -> URL {
        guard let folder else { throw Failure.writeFailed }
        let record: [String: Any] = [
            "format": formatVersion,
            "created": now,
            "build": build,
            "parts": contents.parts,
            "defaults": contents.defaults,
            "pictures": contents.pictures,
        ]
        let payload: [Any] = [record]
        guard PropertyListSerialization.propertyList(payload, isValidFor: .binary),
              let data = try? PropertyListSerialization.data(fromPropertyList: payload, format: .binary, options: 0)
        else { throw Failure.encodeFailed }
        let name = "\(kind.prefix)\(LayoutBackups.fileStamp(now))-\(UUID().uuidString.prefix(8).lowercased()).plist"
        let url = folder.appending(path: name, directoryHint: .notDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let attributes = try FileManager.default.attributesOfItem(atPath: folder.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw Failure.writeFailed }
            try writeFile(data, to: url)
            try syncDirectory(folder)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw Failure.writeFailed
        }
        guard let checked = readBack(url), checked.isEqual(NSArray(array: payload)) else {
            try? FileManager.default.removeItem(at: url)
            throw Failure.readBackFailed
        }
        if kind == .automatic { prune(folder, sparing: url) }
        return url
    }

    /// The copy at url as written, or nil when it isn't a binary property list holding an array.
    static func readBack(_ url: URL) -> NSArray? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        var format = PropertyListSerialization.PropertyListFormat.xml
        guard let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: &format),
              format == .binary
        else { return nil }
        return object as? NSArray
    }

    private static func writeFile(_ data: Data, to url: URL) throws {
        #if DEBUG
            if let writeForTesting { return try writeForTesting(data, url) }
        #endif
        try AtomicFile.write(data, to: url, permissions: 0o600)
    }

    /// The rename is synced before anything is saved in the stores' place.
    private static func syncDirectory(_ folder: URL) throws {
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Keeps the newest keepAutomatic of Rebrab's own copies, by name (they start with the time).
    private static func prune(_ folder: URL, sparing: URL) {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix(Kind.automatic.prefix) && $0.hasSuffix(".plist") }
            .sorted(by: >)
        for name in names.dropFirst(keepAutomatic) where name != sparing.lastPathComponent {
            try? FileManager.default.removeItem(at: folder.appending(path: name, directoryHint: .notDirectory))
        }
    }
}
