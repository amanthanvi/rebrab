//
//  ShelfEntry.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation

/// An open shelf directory. Each child is opened relative to its parent without following links.
final class ShelfDirectory: Sendable {
    let url: URL
    let descriptor: Int32
    private let parent: ShelfDirectory?

    init?(_ root: URL) {
        let descriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        self.descriptor = descriptor
        url = root
        parent = nil
    }

    init?(_ name: String, in parent: ShelfDirectory) {
        let descriptor = openat(parent.descriptor, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        self.descriptor = descriptor
        self.parent = parent
        url = parent.url.appendingPathComponent(name, isDirectory: true)
    }

    deinit {
        close(descriptor)
    }

    var isAttached: Bool {
        var opened = stat()
        var current = stat()
        guard fstat(descriptor, &opened) == 0 else { return false }
        if let parent {
            guard parent.isAttached, fstatat(parent.descriptor, url.lastPathComponent, &current, AT_SYMLINK_NOFOLLOW) == 0 else { return false }
        } else {
            guard lstat(url.path, &current) == 0 else { return false }
        }
        return opened.st_dev == current.st_dev && opened.st_ino == current.st_ino
    }

    /// Removes an empty child directory only while its original name still points to it.
    func removeIfEmpty() {
        guard let parent, isAttached else { return }
        _ = unlinkat(parent.descriptor, url.lastPathComponent, AT_REMOVEDIR)
    }
}

/// A specific entry in a pinned directory. A saved cleanup cannot follow links or remove a
/// replacement that took its name while the original was reserved.
struct ShelfEntry: Sendable {
    struct Identity: Hashable, Sendable {
        let path: String
        let device: dev_t
        let inode: ino_t
    }

    let parent: ShelfDirectory
    let name: String
    let identity: Identity
    private let kind: mode_t

    var url: URL { parent.url.appendingPathComponent(name) }
    var isCopy: Bool { kind == S_IFREG || kind == S_IFDIR }
    var isLink: Bool { kind == S_IFLNK }

    init?(_ name: String, in parent: ShelfDirectory) {
        var info = stat()
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              parent.isAttached, fstatat(parent.descriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        self.parent = parent
        self.name = name
        kind = info.st_mode & S_IFMT
        identity = Identity(path: parent.url.appendingPathComponent(name).path, device: info.st_dev, inode: info.st_ino)
    }

    var stillExists: Bool {
        var current = stat()
        return parent.isAttached && fstatat(parent.descriptor, name, &current, AT_SYMLINK_NOFOLLOW) == 0 && matches(current)
    }

    func contentHash() -> String? {
        guard kind == S_IFREG else { return nil }
        let descriptor = openat(parent.descriptor, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, matches(info) else { return nil }
        return ShelfStorage.contentHash(reading: handle)
    }

    /// Single entries are unlinked by name. Directory contents are removed through the verified
    /// descriptor, and the directory itself is removed only if it is still attached and empty.
    func remove() {
        guard stillExists else { return }
        if kind == S_IFDIR {
            guard let directory = ShelfDirectory(name, in: parent) else { return }
            var opened = stat()
            guard fstat(directory.descriptor, &opened) == 0, matches(opened) else { return }
            let flags = removefile_flags_t(REMOVEFILE_RECURSIVE | REMOVEFILE_KEEP_PARENT)
            guard removefileat(directory.descriptor, ".", nil, flags) == 0 else { return }
            directory.removeIfEmpty()
        } else {
            _ = unlinkat(parent.descriptor, name, 0)
        }
    }

    private func matches(_ info: stat) -> Bool {
        identity.device == info.st_dev && identity.inode == info.st_ino
    }
}
