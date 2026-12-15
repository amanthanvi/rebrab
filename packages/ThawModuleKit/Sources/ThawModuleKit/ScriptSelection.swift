//
//  ScriptSelection.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CryptoKit
import Darwin
import Foundation

/// Permission to run one file automatically, held only by the setting for which the person picked it.
/// Never encode this with a path. Restoring preferences, even from this Mac, must require a new choice.
public struct ScriptSelection: Hashable, Sendable {
    /// A new choice, even of the same file, must not inherit a queued run or a previous reading.
    public let id = UUID()
    private let path: String
    private let file: FileIdentity
    private let digest: SHA256.Digest

    /// Use only for the result of an explicit file choice.
    public init?(choosing url: URL) {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.contains("\0"),
              let file = Self.identity(at: url.path),
              let digest = Self.digest(at: url.path, matching: file) else { return nil }
        path = url.path
        self.file = file
        self.digest = digest
    }

    /// A quick status check for the editor. The runner must also check the contents with `allows`.
    public func isCurrent(for path: String) -> Bool {
        path.utf8.elementsEqual(self.path.utf8) && Self.identity(at: path) == file
    }

    /// Check the exact path that will be passed to the runner, immediately before each execution.
    public func allows(_ path: String) -> Bool {
        isCurrent(for: path) && Self.digest(at: path, matching: file) == digest
    }

    private struct FileIdentity: Hashable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let changed: time_t
        let nanoseconds: Int

        init?(_ info: stat) {
            // A script bundle has other files we can't authenticate. Bound the work on each run too.
            guard info.st_mode & S_IFMT == S_IFREG, (0 ... 32 * 1024 * 1024).contains(info.st_size) else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            changed = info.st_ctimespec.tv_sec
            nanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    private static func identity(at path: String) -> FileIdentity? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return FileIdentity(info)
    }

    private static func digest(at path: String, matching file: FileIdentity) -> SHA256.Digest? {
        let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, FileIdentity(info) == file else { return nil }
        var hash = SHA256()
        var remaining = Int(file.size)
        while remaining > 0 {
            guard !Task.isCancelled, let data = try? handle.read(upToCount: min(remaining, 65536)), !data.isEmpty else { return nil }
            hash.update(data: data)
            remaining -= data.count
        }
        guard identity(at: path) == file else { return nil }
        return hash.finalize()
    }
}
