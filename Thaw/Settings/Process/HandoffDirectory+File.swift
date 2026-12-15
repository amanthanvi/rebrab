//
//  HandoffDirectory+File.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation

/// The import file in a handoff directory (#428, design r3 §6, r7 §2): the child writes it with `withHandoffFile` and the host
/// reads it once with `readHandoffFile`. Its name comes from a UUID alone, so no text from the other end becomes a path.
nonisolated extension HandoffDirectory {
    /// Writes `count` bytes from a buffer to a descriptor, as `write(2)` does; tests give a failing one.
    typealias Write = (Int32, UnsafeRawPointer, Int) -> Int
    /// Closes a descriptor, as `close(2)` does; tests give a failing one.
    typealias Close = (Int32) -> Int32

    static func fileName(_ id: UUID) -> String {
        "import-\(id.uuidString)"
    }

    static func isHandoffFileName(_ name: String) -> Bool {
        name.hasPrefix("import-") && canonicalUUID(String(name.dropFirst("import-".count))) != nil
    }

    /// Creates `import-<id>` (`O_CREAT | O_EXCL | O_NOFOLLOW`, `0600`), records its identity from the descriptor, writes data
    /// through that descriptor and closes it, and only then runs `during` (r7 §2). An inner `defer` closes the descriptor on
    /// every path; a failed `close` fails the handoff, isn't retried, and the descriptor counts as closed either way. Once the
    /// identity is recorded, a `defer` removes the name on every way out (success, failure, cancellation) only if
    /// `fstatat(NOFOLLOW)` still shows that identity, reading `dirFD` when it runs; `ENOENT`, after the host claimed the file,
    /// is normal. If the first `fstat` fails, nothing is recorded and the name is left for `release` or the sweep.
    func withHandoffFile<T>(
        _ id: UUID,
        writing data: Data,
        write: Write = { Darwin.write($0, $1, $2) },
        close: Close = { Darwin.close($0) },
        during: () async throws -> T
    ) async throws -> T {
        let name = Self.fileName(id)
        let descriptor = openat(dirFD, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Failure.io(errno) }
        var recorded: Identity?
        defer {
            if let recorded { removeFileIfUnchanged(name, recorded: recorded) }
        }
        do {
            var isOpen = true
            defer { if isOpen { _ = close(descriptor) } }
            var info = stat()
            guard fstat(descriptor, &info) == 0 else { throw Failure.io(errno) }
            recorded = Identity(info)
            try Self.writeAll(data, to: descriptor, write: write)
            isOpen = false
            guard close(descriptor) == 0 else { throw Failure.io(errno) }
        }
        return try await during()
    }

    /// Removes `name` only if it is still the file recorded; a different file, or none, is left alone.
    func removeFileIfUnchanged(_ name: String, recorded: Identity) {
        var now = stat()
        if dirFD >= 0, fstatat(dirFD, name, &now, AT_SYMLINK_NOFOLLOW) == 0, Identity(now) == recorded { unlinkat(dirFD, name, 0) }
    }

    /// Writes all of data, again after `EINTR` and on from a short write.
    static func writeAll(_ data: Data, to descriptor: Int32, write: Write) throws(Failure) {
        let failure: Int32? = data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return nil }
            var offset = 0
            while offset < buffer.count {
                let written = write(descriptor, base + offset, buffer.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0, errno == EINTR {
                    continue
                } else {
                    return written < 0 ? errno : EIO
                }
            }
            return nil
        }
        if let failure { throw .io(failure) }
    }

    /// The host's read of `import-<id>`, once (r3 §6). It opens the name `O_RDONLY | O_NONBLOCK | O_NOFOLLOW`, so a FIFO can't
    /// block it, and takes the file only if the descriptor is a regular file of the user's own with no group or other access,
    /// one link and at most maxBytes; `fstatat(NOFOLLOW)` must still show that file. It unlinks the name before it reads, and a
    /// failed unlink refuses. A refusal never unlinks: the name then belongs to something not verified. `betweenOpenAndCompare`
    /// runs after the open (tests swap the name there).
    func readHandoffFile(
        _ id: UUID,
        maxBytes: Int = ProfileImportPolicy.maxBytes,
        betweenOpenAndCompare: () -> Void = {}
    ) throws(Failure) -> Data {
        let name = Self.fileName(id)
        let descriptor = openat(dirFD, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw errno == ENOENT ? .missing : .refused }
        defer { Darwin.close(descriptor) }
        var opened = stat()
        guard fstat(descriptor, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG,
              Self.isAcceptable(mode: opened.st_mode, uid: opened.st_uid, ownerUID: ownerUID), opened.st_nlink == 1
        else { throw .refused }
        guard opened.st_size <= off_t(maxBytes) else { throw .tooLarge }
        betweenOpenAndCompare()
        var named = stat()
        guard fstatat(dirFD, name, &named, AT_SYMLINK_NOFOLLOW) == 0, Identity(opened) == Identity(named) else { throw .refused }
        guard unlinkat(dirFD, name, 0) == 0 else { throw .refused }
        return try Self.readAll(descriptor, maxBytes: maxBytes)
    }

    /// Reads to the end, but no more than maxBytes + 1, so a file that grew past the cap is refused.
    static func readAll(_ descriptor: Int32, maxBytes: Int) throws(Failure) -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while data.count <= maxBytes {
            let wanted = min(buffer.count, maxBytes + 1 - data.count)
            let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, wanted) }
            if count > 0 {
                data.append(contentsOf: buffer[0 ..< count])
            } else if count == 0 {
                return data
            } else if errno != EINTR {
                throw .io(errno)
            }
        }
        throw .tooLarge
    }
}
