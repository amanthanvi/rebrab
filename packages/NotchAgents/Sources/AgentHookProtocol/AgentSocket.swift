//
//  AgentSocket.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation

/// The helper and app share the kernel's per-user temporary folder even when the
/// agent overrides TMPDIR. Each app identity has its own node.
package struct AgentSocket: Sendable {
    package let directory: String
    package var path: String { directory + "/agent.sock" }

    package init?(owner: HookOwner) {
        var bytes = [CChar](repeating: 0, count: Int(PATH_MAX))
        let count = confstr(_CS_DARWIN_USER_TEMP_DIR, &bytes, bytes.count)
        guard count > 1, count <= bytes.count else { return nil }
        guard let directory = String(bytes: bytes.prefix(count - 1).map { UInt8(bitPattern: $0) }, encoding: .utf8) else { return nil }
        self.init(directory: URL(filePath: directory).appending(path: owner.rawValue).path)
    }

    package init(directory: String) {
        self.directory = directory
    }

    package var privateDirectory: Bool {
        var info = stat()
        return lstat(directory, &info) == 0 && info.st_uid == geteuid() && info.st_mode == S_IFDIR | 0o700
    }

    package var node: stat? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_uid == geteuid(), info.st_mode == S_IFSOCK | 0o600 else { return nil }
        return info
    }

    package func unlinkIfUnchanged(_ original: stat) {
        guard let current = node, current.st_dev == original.st_dev, current.st_ino == original.st_ino else { return }
        unlink(path)
    }

    package static func prepare(_ fd: Int32, willWrite: Bool = true) -> Bool {
        var one: Int32 = 1
        let flags = fcntl(fd, F_GETFL)
        return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0
            && fcntl(fd, F_SETFD, FD_CLOEXEC) == 0
            && (!willWrite || setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout.size(ofValue: one))) == 0)
    }

    package static func sameUser(_ fd: Int32) -> Bool {
        var user: uid_t = 0
        var group: gid_t = 0
        return getpeereid(fd, &user, &group) == 0 && user == geteuid()
    }

    package func open(listening: Bool) throws -> Int32 {
        var address = sockaddr_un()
        let bytes = path.utf8CString.map { UInt8(bitPattern: $0) }
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path), !path.utf8.contains(0) else { throw POSIXError(.ENAMETOOLONG) }
        address.sun_family = sa_family_t(AF_UNIX)
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        address.sun_len = UInt8(length)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EMFILE) }
        guard Self.prepare(fd) else {
            close(fd)
            throw POSIXError(.EIO)
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                listening ? bind(fd, $0, length) : connect(fd, $0, length)
            }
        }
        guard result == 0 else {
            let failure = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            close(fd)
            throw failure
        }
        return fd
    }

    package func connectToListener() -> Int32? {
        guard privateDirectory, node != nil, let fd = try? open(listening: false) else { return nil }
        guard Self.sameUser(fd) else {
            close(fd)
            return nil
        }
        return fd
    }

    /// One bounded line, no response and no blocking on a stalled app.
    package static func send(_ signal: AgentSignal, to fd: Int32) {
        guard var bytes = signal.encoded(), bytes.count < 16384 else { return }
        bytes.append(10)
        bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let count = Darwin.write(fd, base.advanced(by: sent), raw.count - sent)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return }
                sent += count
            }
        }
    }
}
