//
//  SyncFolder.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation

/// Only the local enrollment holds a bookmark. Resolving it must never mount a volume, ask for access or
/// fall back to another directory when a provider is offline.
nonisolated struct SyncFolder: Codable, Equatable, Sendable {
    let name: String
    let bookmark: Data
    let scoped: Bool

    init(_ url: URL) throws {
        guard url.isFileURL, try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw SyncFailure.offline
        }
        name = url.lastPathComponent
        if let data = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) {
            bookmark = data
            scoped = true
        } else {
            bookmark = try url.bookmarkData(includingResourceValuesForKeys: nil, relativeTo: nil)
            scoped = false
        }
    }

    /// Rereads what was reviewed before publishing. A concurrent writer on another Mac creates a separate
    /// revision, so a late arrival at the provider will still appear as a conflict on the next check.
    @concurrent
    func revisions(publishing change: SyncRevision? = nil, expecting prior: [SyncRevision]? = nil) async throws -> [SyncRevision] {
        var stale = false
        var options: URL.BookmarkResolutionOptions = [.withoutMounting, .withoutUI]
        if scoped { options.insert(.withSecurityScope) }
        let url = try URL(resolvingBookmarkData: bookmark, options: options, relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale, url.isFileURL else { throw SyncFailure.offline }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        let folder = try SyncDirectory(url)
        let peers = try folder.latest(at: url)
        if let prior, prior != peers { throw SyncFailure.changed }
        guard let change else { return peers }
        try Task.checkCancellation()
        try folder.save(change)
        return try folder.latest(at: url)
    }
}

/// Open only direct, regular children of the selected folder. The same bounded, exclusive writes protect
/// the local recovery folder. A file from another author never supplies a path component.
nonisolated final class SyncDirectory {
    private let descriptor: Int32

    init(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw SyncFailure.offline }
        descriptor = fd
    }

    deinit { close(descriptor) }

    func latest(at url: URL) throws -> [SyncRevision] {
        var newest = [UUID: Int]()
        for item in try FileManager.default.contentsOfDirectory(atPath: url.path) {
            // A provider may evict old revisions. Only the newest one from each writer is needed.
            let placeholder = item.hasPrefix(".\(SyncRevision.prefix)") && item.hasSuffix(".icloud")
            let name = placeholder ? String(item.dropFirst().dropLast(".icloud".count)) : item
            guard name.hasPrefix(SyncRevision.prefix) else { continue }
            let parts = name.dropFirst(SyncRevision.prefix.count).dropLast(5).split(separator: " ")
            guard parts.count == 2, let writer = UUID(uuidString: String(parts[0])), let sequence = Int(parts[1]),
                  sequence > 0, name == SyncRevision.filename(author: writer, sequence: sequence)
            else { throw SyncFailure.invalid }
            newest[writer] = max(sequence, newest[writer, default: 0])
            guard newest.count <= SyncRevision.peerLimit else { throw SyncFailure.invalid }
        }
        var remaining = ProfileImportPolicy.maxBytes * 2
        return try newest.keys.sorted { $0.uuidString < $1.uuidString }.map { author in
            let name = SyncRevision.filename(author: author, sequence: newest[author, default: 0])
            var info = stat()
            guard fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw SyncFailure.offline }
            let child = url.appendingPathComponent(name)
            let values = try child.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .ubiquitousItemHasUnresolvedConflictsKey])
            guard values.ubiquitousItemDownloadingStatus != .notDownloaded, values.ubiquitousItemHasUnresolvedConflicts != true
            else { throw SyncFailure.offline }
            let data = try read(name)
            remaining -= data.count
            guard remaining >= 0 else { throw SyncFailure.invalid }
            let revision = try SyncRevision.read(data)
            guard revision.filename == name else { throw SyncFailure.invalid }
            return revision
        }
    }

    func recover(_ id: UUID) throws -> SyncRevision {
        let revision = try SyncRevision.read(read(SyncRevision.filename(author: id, sequence: 1)))
        guard revision.author == id, revision.sequence == 1 else { throw SyncFailure.invalid }
        return revision
    }

    func read(_ name: String, limit: Int = ProfileImportPolicy.maxBytes) throws -> Data {
        guard !name.contains("/"), !name.utf8.contains(0) else { throw SyncFailure.invalid }
        let fd = openat(descriptor, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw SyncFailure.offline }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size <= limit else { throw SyncFailure.invalid }
        let data = try HandoffDirectory.readAll(fd, maxBytes: limit)
        guard data.count == info.st_size else { throw SyncFailure.changed }
        return data
    }

    /// Publish only a completed file. A collision, even with an unexpected symlink, never replaces its target.
    func save(_ revision: SyncRevision) throws {
        try revision.validate()
        try save(revision.encoded(), named: revision.filename)
    }

    func save(_ data: Data, named name: String) throws {
        guard !name.contains("/"), !name.utf8.contains(0) else { throw SyncFailure.invalid }
        let temporary = ".rebrab-\(UUID().uuidString)"
        let fd = openat(descriptor, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SyncFailure.offline }
        var closed = false
        defer { if !closed { close(fd) } }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw SyncFailure.offline }
        defer {
            if unchanged(temporary, info) { unlinkat(descriptor, temporary, 0) }
        }
        try HandoffDirectory.writeAll(data, to: fd, write: { Darwin.write($0, $1, $2) })
        guard fsync(fd) == 0 else { throw SyncFailure.offline }
        try Task.checkCancellation()
        closed = true
        guard close(fd) == 0, unchanged(temporary, info),
              renameatx_np(descriptor, temporary, descriptor, name, UInt32(RENAME_EXCL)) == 0,
              try read(name) == data else { throw SyncFailure.changed }
    }

    /// Only discard a previously verified local backup. Never prune the user's shared folder.
    func prune(_ name: String, matching data: Data) {
        guard !name.contains("/"), !name.utf8.contains(0) else { return }
        var info = stat()
        guard fstatat(descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              (try? read(name, limit: data.count)) == data, unchanged(name, info) else { return }
        unlinkat(descriptor, name, 0)
    }

    private func unchanged(_ name: String, _ info: stat) -> Bool {
        var now = stat()
        return fstatat(descriptor, name, &now, AT_SYMLINK_NOFOLLOW) == 0
            && info.st_dev == now.st_dev && info.st_ino == now.st_ino && now.st_nlink == 1
    }
}
