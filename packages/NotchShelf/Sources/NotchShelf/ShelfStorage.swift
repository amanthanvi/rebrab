//
//  ShelfStorage.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CryptoKit
import Darwin
import Foundation

/// Where the shelf's files live on disk: bookmarks to the user's files, and the shelf folder for
/// promised files an app wrote for it, under `~/Library/Application Support/Rebrab/Shelf`
/// (ADR 0016 §3), one subfolder per app identity so a Debug and a Release build never sweep each
/// other's files. It deletes only what it wrote into that folder, and only paths that resolve
/// strictly inside it; it never touches a bookmarked original.
public struct ShelfStorage: Sendable {
    public let folder: URL

    public init(folder: URL = ShelfStorage.defaultFolder) {
        self.folder = folder
    }

    public static var defaultFolder: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return support
            .appendingPathComponent("Rebrab/Shelf", isDirectory: true)
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "app", isDirectory: true)
    }

    // MARK: Bookmarks

    /// A bookmark to a file the user dropped: security-scoped where the system makes one, plain
    /// otherwise (an app outside the sandbox may be refused a scoped one).
    public func bookmark(for url: URL) throws -> ShelfItem.Source {
        if let scoped = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
            return .bookmark(scoped, scoped: true)
        }
        return try .bookmark(url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil), scoped: false)
    }

    /// The item's file now, and a fresh source when its bookmark went stale; nil when the file is
    /// gone, in the Trash, on a volume that isn't mounted (resolving never mounts one, nor asks),
    /// or a stored path that doesn't resolve inside the shelf folder.
    public func resolve(_ item: ShelfItem) -> (url: URL, refreshed: ShelfItem.Source?)? {
        switch item.source {
        case let .stored(path):
            guard let url = contained(path), FileManager.default.fileExists(atPath: url.path) else { return nil }
            return (url, nil)
        case let .bookmark(data, scoped):
            var stale = false
            guard let url = try? URL(
                resolvingBookmarkData: data,
                options: scoped ? [.withSecurityScope, .withoutUI, .withoutMounting] : [.withoutUI, .withoutMounting],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ), FileManager.default.fileExists(atPath: url.path), !Self.isInTrash(url) else { return nil }
            guard stale else { return (url, nil) }
            // A fresh bookmark is made inside the file's security scope.
            let started = url.startAccessingSecurityScopedResource()
            defer {
                if started {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            return (url, try? bookmark(for: url))
        }
    }

    /// Whether a file sits in the user's Trash, which counts as gone from the shelf.
    static func isInTrash(_ url: URL) -> Bool {
        var relationship = FileManager.URLRelationship.other
        try? FileManager.default.getRelationship(&relationship, of: .trashDirectory, in: .userDomainMask, toItemAt: url)
        return relationship == .contains
    }

    /// Runs body with the item's file reachable, inside its security scope when it has one.
    public func withAccess<Result>(to item: ShelfItem, _ body: (URL) -> Result) -> Result? {
        guard let url = resolve(item)?.url else { return nil }
        let started = url.startAccessingSecurityScopedResource()
        defer {
            if started {
                url.stopAccessingSecurityScopedResource()
            }
        }
        return body(url)
    }

    /// A file's SHA-256 in hex, read in 1 MiB pieces so a large file isn't held in memory; nil
    /// when it can't be read.
    public static func contentHash(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        return contentHash(reading: handle)
    }

    static func contentHash(reading handle: FileHandle) -> String? {
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            // nil, or an empty piece, is the end of the file; only a thrown error fails.
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
        } catch {
            return nil
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: The shelf folder

    /// A new folder for one promise's files, created now. Each promise gets its own, so a failed
    /// one never takes another's files, and two files with one name never meet.
    public func newPromiseFolder() throws -> URL {
        let name = UUID().uuidString
        let url = folder.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        let stamped = name.withCString { bytes in
            setxattr(url.path, Self.promiseAttribute, bytes, name.utf8.count, 0, XATTR_CREATE | XATTR_NOFOLLOW)
        }
        guard stamped == 0 else {
            let code = errno
            _ = rmdir(url.path)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        return url
    }

    private static let promiseAttribute = "com.rebrab.shelf.promise"

    /// Creation and reservation share the main actor with sweeping.
    @MainActor
    func beginReceivingPromise() throws -> ShelfTransfer {
        let url = try newPromiseFolder()
        guard let root = ShelfDirectory(resolvedFolder),
              let directory = ShelfDirectory(url.lastPathComponent, in: root)
        else { throw CocoaError(.fileReadNoSuchFile) }
        return ShelfTransfer(directory: directory)
    }

    @MainActor
    func protectCopy(_ item: ShelfItem) -> ShelfTransfer? {
        guard case let .stored(path) = item.source, let entry = ownedEntry(at: path) else { return nil }
        return ShelfTransfer(directory: entry.parent, source: entry)
    }

    /// The shelf folder with every link resolved.
    private var resolvedFolder: URL {
        folder.resolvingSymlinksInPath().standardizedFileURL
    }

    /// A stored path's file, only when the path resolves strictly inside the shelf folder: never
    /// the folder itself, an empty path, or anything a `..` or a link takes outside it. A name that
    /// merely contains two dots, such as `draft..final.pdf`, is fine.
    func contained(_ path: String) -> URL? {
        guard !path.isEmpty, path != ".", !path.hasPrefix("/") else { return nil }
        let base = resolvedFolder.path
        let candidate = folder.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL
        guard candidate.path.hasPrefix(base + "/") else { return nil }
        return candidate
    }

    /// The relative spelling of a copy in the configured Shelf folder.
    public func storedPath(of file: URL) -> String? {
        [folder.standardizedFileURL, resolvedFolder].lazy.compactMap { root -> String? in
            let base = root.path + "/"
            let path = file.standardizedFileURL.path
            guard path.hasPrefix(base) else { return nil }
            return String(path.dropFirst(base.count))
        }.first { ownedEntry(at: $0) != nil }
    }

    /// A saved copy lives below a UUID-named promise directory, including pre-stamp copies.
    /// Traverse the saved spelling without following links below the configured Shelf root.
    func ownedEntry(at path: String) -> ShelfEntry? {
        let components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard components.count >= 2, let first = components.first, UUID(uuidString: first) != nil,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              let name = components.last, var parent = ShelfDirectory(resolvedFolder) else { return nil }
        for component in components.dropLast() {
            guard let directory = ShelfDirectory(component, in: parent) else { return nil }
            parent = directory
        }
        guard let entry = ShelfEntry(name, in: parent), entry.isCopy else { return nil }
        return entry
    }

    /// Deletes a verified copy of a promised file. Bookmarks and linked entries are left alone.
    public func deleteOwned(_ item: ShelfItem) {
        guard case let .stored(path) = item.source, let entry = ownedEntry(at: path) else { return }
        ShelfTransfer.delete(entry, deferringIfReserved: true)
    }

    /// Reclaims only stamped promise directories which no saved item or active transfer uses.
    /// Legacy folders and unfamiliar files stay on disk. A linked leaf is never swept.
    @discardableResult
    @MainActor
    public func sweepOrphans(keeping items: [ShelfItem]) -> Int {
        let root = open(folder.standardizedFileURL.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { return 0 }
        defer { close(root) }
        let shelf = resolvedFolder
        let base = shelf.path + "/"
        let kept = Set(items.compactMap { item -> String? in
            guard case let .stored(path) = item.source, let url = contained(path) else { return nil }
            return topLevelName(of: url, base: base)
        })
        let names = (try? FileManager.default.contentsOfDirectory(atPath: shelf.path)) ?? []
        var swept = 0
        for name in names where !kept.contains(name) {
            guard !ShelfTransfer.protectsFolder(shelf.appendingPathComponent(name)),
                  Self.removePromiseFolder(name, in: root) else { continue }
            swept += 1
        }
        return swept
    }

    private static func removePromiseFolder(_ name: String, in root: Int32) -> Bool {
        // A descriptor pins the verified root, and neither open follows a leaf symlink.
        let child = openat(root, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard child >= 0 else { return false }
        defer { close(child) }
        var stamp = [UInt8](repeating: 0, count: name.utf8.count)
        let size = fgetxattr(child, promiseAttribute, &stamp, stamp.count, 0, 0)
        guard size == stamp.count, stamp.elementsEqual(name.utf8) else { return false }

        // Remove contents through the verified directory. Removing the leaf by name can only
        // remove an empty directory, and only after checking that the name still refers to it.
        let flags = removefile_flags_t(REMOVEFILE_RECURSIVE | REMOVEFILE_KEEP_PARENT)
        guard removefileat(child, ".", nil, flags) == 0 else { return false }
        var opened = stat()
        var current = stat()
        guard fstat(child, &opened) == 0, fstatat(root, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              opened.st_dev == current.st_dev, opened.st_ino == current.st_ino else { return false }
        return unlinkat(root, name, AT_REMOVEDIR) == 0
    }

    private func topLevelName(of url: URL, base: String) -> String? {
        url.path.dropFirst(base.count).split(separator: "/").first.map(String.init)
    }
}
