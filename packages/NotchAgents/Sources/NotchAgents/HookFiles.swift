//
//  HookFiles.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation

/// Captured by Preview. Matching the inode as well as the bytes prevents an editor's
/// save-by-replacement from silently changing the target or its permissions.
struct HookFile: Equatable, Sendable {
    let bytes: Data
    let device: dev_t
    let inode: ino_t
    let mode: mode_t
    let group: gid_t
    let modified: timespec

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.device == rhs.device && lhs.inode == rhs.inode && lhs.mode == rhs.mode && lhs.group == rhs.group
            && lhs.modified.tv_sec == rhs.modified.tv_sec && lhs.modified.tv_nsec == rhs.modified.tv_nsec && lhs.bytes == rhs.bytes
    }
}

/// Open the containing directory once. All checks, reads, swaps and cleanup
/// during a commit are relative to this descriptor.
final class HookDirectory {
    struct Identity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
    }

    let identity: Identity
    let url: URL
    private let fd: Int32

    init(_ url: URL, privateOnly: Bool = false) throws {
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw HookProblem.unsafeTarget }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o022 == 0,
              !privateOnly || info.st_mode & 0o777 == 0o700
        else {
            close(descriptor)
            throw HookProblem.unsafeTarget
        }
        identity = Identity(device: info.st_dev, inode: info.st_ino)
        self.url = url
        fd = descriptor
    }

    deinit {
        close(fd)
    }

    static func backups(_ parent: URL, owner: String, create: Bool) throws -> HookDirectory? {
        var url = parent
        for component in ["AgentHooks", owner, "Backups"] {
            url = url.appending(path: component)
            if create, mkdir(url.path, 0o700) != 0, errno != EEXIST { throw HookProblem.backup }
            var info = stat()
            if !create, lstat(url.path, &info) < 0, errno == ENOENT { return nil }
            _ = try HookDirectory(url, privateOnly: true)
        }
        return try HookDirectory(url, privateOnly: true)
    }

    func snapshot(_ name: String) throws -> HookFile? {
        let file = openat(fd, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        if file < 0, errno == ENOENT { return nil }
        guard file >= 0 else { throw HookProblem.unsafeTarget }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_uid == geteuid(), info.st_mode & 0o022 == 0, info.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) == 0 else { throw HookProblem.unsafeTarget }
        guard info.st_size <= 1 << 20 else { throw HookProblem.tooLarge }
        var data = Data()
        var block = [UInt8](repeating: 0, count: 16384)
        while true {
            let count = read(file, &block, block.count)
            guard count >= 0, data.count + count <= 1 << 20 else { throw HookProblem.changed }
            if count == 0 { break }
            data.append(contentsOf: block.prefix(count))
        }
        guard data.count == info.st_size else { throw HookProblem.changed }
        return HookFile(bytes: data, device: info.st_dev, inode: info.st_ino, mode: info.st_mode, group: info.st_gid, modified: info.st_mtimespec)
    }

    /// On an intervening write, retain any version we can't prove is ours.
    /// Renaming a new file never replaces an unexpectedly created one.
    func replace(_ name: String, expected: HookFile?, with replacement: Data?, stagingName: String? = nil) throws {
        let temporary = stagingName ?? ".rebrab-hook-\(UUID().uuidString)"
        if let replacement {
            try stage(replacement, as: temporary, copying: expected == nil ? nil : name)
        }
        var ownsTemporary = replacement != nil
        defer { if ownsTemporary { unlinkat(fd, temporary, 0) } }
        guard try snapshot(name) == expected else { throw HookProblem.changed }
        if replacement == nil {
            guard expected != nil, renameatx_np(fd, name, fd, temporary, UInt32(RENAME_EXCL)) == 0 else { throw HookProblem.changed }
        } else {
            let flag = expected == nil ? RENAME_EXCL : RENAME_SWAP
            guard renameatx_np(fd, temporary, fd, name, UInt32(flag)) == 0 else { throw HookProblem.changed }
            ownsTemporary = false
        }
        if let expected {
            try verifySwap(name, temporary: temporary, expected: expected, replacement: replacement)
        }
        guard try snapshot(name)?.bytes == replacement else { throw HookProblem.changed }
    }

    /// Half-written private backups have a deterministic name. A recovery click
    /// can discard that exact file even after a crash between staging and rename.
    func discardBackup(_ name: String, expected: HookFile) throws {
        guard try snapshot(name) == expected else { throw HookProblem.changed }
        if name.hasSuffix(".pending") {
            guard unlinkat(fd, name, 0) == 0 else { throw HookProblem.backup }
        } else {
            try replace(name, expected: expected, with: nil, stagingName: name + ".pending")
        }
    }

    private func verifySwap(_ name: String, temporary: String, expected: HookFile, replacement: Data?) throws {
        let recovery = HookProblem.recovery(url.appending(path: temporary).path)
        guard (try? snapshot(temporary)) == expected else {
            // A second save after our swap must never be overwritten by a rollback.
            guard (try? snapshot(name))?.bytes == replacement else { throw recovery }
            let flag = replacement == nil ? RENAME_EXCL : RENAME_SWAP
            guard renameatx_np(fd, temporary, fd, name, UInt32(flag)) == 0 else { throw recovery }
            if let replacement {
                guard (try? snapshot(temporary))?.bytes == replacement, unlinkat(fd, temporary, 0) == 0 else { throw recovery }
            }
            throw HookProblem.changed
        }
        guard (try? snapshot(name))?.bytes == replacement, unlinkat(fd, temporary, 0) == 0 else { throw recovery }
    }

    private func stage(_ data: Data, as temporary: String, copying name: String?) throws {
        let output = openat(fd, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard output >= 0 else { throw HookProblem.write }
        var complete = false
        defer {
            close(output)
            if !complete { unlinkat(fd, temporary, 0) }
        }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let count = write(output, base.advanced(by: offset), raw.count - offset)
                guard count > 0 else { throw HookProblem.write }
                offset += count
            }
        }
        if let name {
            let input = openat(fd, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard input >= 0 else { throw HookProblem.changed }
            defer { close(input) }
            let flags = copyfile_flags_t(COPYFILE_SECURITY | COPYFILE_XATTR)
            guard fcopyfile(input, output, nil, flags) == 0 else { throw HookProblem.write }
        }
        guard fsync(output) == 0 else { throw HookProblem.write }
        complete = true
    }
}
