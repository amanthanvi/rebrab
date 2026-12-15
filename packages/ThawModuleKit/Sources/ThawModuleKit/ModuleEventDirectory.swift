//
//  ModuleEventDirectory.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CryptoKit
import Darwin
import Foundation

/// Deterministic socket path selection with strict macOS `sockaddr_un.sun_path` (104-byte) validation.
public enum ModuleEventSocketPath {
    /// macOS `sockaddr_un.sun_path` holds 104 bytes including the trailing NUL terminator.
    public static let maxSunPathLength = 104
    public static let maxSunPathUTF8Bytes = maxSunPathLength - 1

    public struct Resolution: Equatable, Sendable {
        public let parentDirectory: URL
        public let leafName: String
        public let socketName: String
        public let socketPath: String
        public let isFallback: Bool

        public var directoryURL: URL {
            parentDirectory.appending(path: leafName, directoryHint: .isDirectory)
        }
    }

    public static func socketFileName(for pid: pid_t) -> String {
        "e-\(pid).sock"
    }

    /// Parses `^e-([1-9][0-9]*)\.sock$`, returning the PID or nil for any other name.
    public static func parseSocketPID(fileName: String) -> pid_t? {
        guard fileName.hasPrefix("e-"), fileName.hasSuffix(".sock") else { return nil }
        let digits = fileName.dropFirst(2).dropLast(5)
        guard !digits.isEmpty, digits.first != "0", digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber) else {
            return nil
        }
        guard let pid = pid_t(digits), pid > 0 else { return nil }
        return pid
    }

    /// First 8 lowercase hex characters of SHA-256 over the host bundle identifier.
    public static func fallbackLeafName(hostBundleIdentifier: String) -> String {
        let digest = SHA256.hash(data: Data(hostBundleIdentifier.utf8))
        let hex = digest.prefix(4).map { String(format: "%02x", $0) }.joined()
        return "rebrab-run-\(hex)"
    }

    /// Reads the per-user Darwin temporary directory via `confstr(_CS_DARWIN_USER_TEMP_DIR)`,
    /// ignoring `TMPDIR` so host and hand-launched modules agree on the exact same root.
    public static func darwinUserTempDirectory() -> URL? {
        let needed = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        guard needed > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: needed)
        let written = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, needed)
        guard written > 0, written <= needed else { return nil }
        let rawPath = buffer.withUnsafeBufferPointer { ptr -> String in
            guard let base = ptr.baseAddress else { return "" }
            return String(cString: base)
        }
        let trimmed = rawPath.hasSuffix("/") && rawPath.count > 1 ? String(rawPath.dropLast()) : rawPath
        guard !trimmed.isEmpty else { return nil }
        return URL(fileURLWithPath: trimmed, isDirectory: true)
    }

    public static func isValidSunPath(_ path: String) -> Bool {
        !path.isEmpty && !path.utf8.contains(0) && path.utf8.count + 1 <= maxSunPathLength
    }

    /// Selects the primary `Application Support/<hostBundleID>/Run/e-<pid>.sock` path when it fits in
    /// `sun_path`, else deterministically falls back to `<temporaryDirectory>/rebrab-run-<sha8>/e-<pid>.sock`,
    /// failing closed (`nil`) if both exceed 103 UTF-8 bytes.
    public static func resolve(
        hostBundleIdentifier: String,
        hostPID: pid_t,
        applicationSupport: URL = .applicationSupportDirectory,
        temporaryDirectory: URL? = darwinUserTempDirectory()
    ) -> Resolution? {
        guard !hostBundleIdentifier.isEmpty, hostPID > 0 else { return nil }
        let socketName = socketFileName(for: hostPID)

        let primaryParent = applicationSupport.appending(path: hostBundleIdentifier, directoryHint: .isDirectory)
        let primaryPath = joinedPath(parent: primaryParent, leaf: "Run", socketName: socketName)
        if isValidSunPath(primaryPath) {
            return Resolution(
                parentDirectory: primaryParent,
                leafName: "Run",
                socketName: socketName,
                socketPath: primaryPath,
                isFallback: false
            )
        }
        return resolveFallback(
            hostBundleIdentifier: hostBundleIdentifier,
            socketName: socketName,
            temporaryDirectory: temporaryDirectory
        )
    }

    static func resolveFallback(
        hostBundleIdentifier: String,
        socketName: String,
        temporaryDirectory: URL?
    ) -> Resolution? {
        guard let temporaryDirectory else { return nil }
        let leaf = fallbackLeafName(hostBundleIdentifier: hostBundleIdentifier)
        let fallbackPath = joinedPath(parent: temporaryDirectory, leaf: leaf, socketName: socketName)
        guard isValidSunPath(fallbackPath) else { return nil }
        return Resolution(
            parentDirectory: temporaryDirectory,
            leafName: leaf,
            socketName: socketName,
            socketPath: fallbackPath,
            isFallback: true
        )
    }

    private static func joinedPath(parent: URL, leaf: String, socketName: String) -> String {
        let base = parent.standardizedFileURL.path
        let stripped = base.hasSuffix("/") && base.count > 1 ? String(base.dropLast()) : base
        return "\(stripped)/\(leaf)/\(socketName)"
    }
}

/// Manages a verified `0700` socket directory owned by `getuid()`, opened with `O_NOFOLLOW` at both
/// parent and leaf components, using descriptor-relative `*at` calls and canonical `F_GETPATH`.
public final class ModuleEventDirectory: @unchecked Sendable {
    public struct SocketIdentity: Equatable, Sendable {
        public let dev: dev_t
        public let ino: ino_t
    }

    public let dirFD: Int32
    public let directoryPath: String
    public let socketName: String
    public let socketPath: String
    public let isFallback: Bool
    private var boundIdentity: SocketIdentity?
    private var isClosed = false

    private init(dirFD: Int32, directoryPath: String, socketName: String, socketPath: String, isFallback: Bool) {
        self.dirFD = dirFD
        self.directoryPath = directoryPath
        self.socketName = socketName
        self.socketPath = socketPath
        self.isFallback = isFallback
    }

    deinit {
        closeDescriptor()
    }

    public func closeDescriptor() {
        guard !isClosed else { return }
        isClosed = true
        Darwin.close(dirFD)
    }

    /// Opens and verifies the socket directory (trying primary first, then deterministic fallback if
    /// primary's canonical `F_GETPATH` exceeds `sun_path`).
    public static func openVerified(
        hostBundleIdentifier: String,
        hostPID: pid_t = getpid(),
        applicationSupport: URL = .applicationSupportDirectory,
        temporaryDirectory: URL? = ModuleEventSocketPath.darwinUserTempDirectory()
    ) -> ModuleEventDirectory? {
        guard let initial = ModuleEventSocketPath.resolve(
            hostBundleIdentifier: hostBundleIdentifier,
            hostPID: hostPID,
            applicationSupport: applicationSupport,
            temporaryDirectory: temporaryDirectory
        ) else {
            return nil
        }
        if let opened = openVerified(resolution: initial) {
            return opened
        }
        // If primary failed solely because its resolved F_GETPATH exceeded sun_path, try fallback.
        if !initial.isFallback,
           let fallback = ModuleEventSocketPath.resolveFallback(
               hostBundleIdentifier: hostBundleIdentifier,
               socketName: initial.socketName,
               temporaryDirectory: temporaryDirectory
           )
        {
            return openVerified(resolution: fallback)
        }
        return nil
    }

    /// Opens and verifies a single resolved `(parentDirectory, leafName, socketName)`.
    public static func openVerified(resolution: ModuleEventSocketPath.Resolution) -> ModuleEventDirectory? {
        guard let parentFD = openVerifiedParent(at: resolution.parentDirectory) else {
            return nil
        }
        defer { Darwin.close(parentFD) }

        if mkdirat(parentFD, resolution.leafName, 0o700) != 0, errno != EEXIST {
            return nil
        }
        let dirFD = openat(parentFD, resolution.leafName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirFD >= 0 else { return nil }

        guard verifyAndSecureLeaf(dirFD: dirFD),
              let canonicalDir = canonicalPath(of: dirFD)
        else {
            Darwin.close(dirFD)
            return nil
        }
        let trimmed = canonicalDir.hasSuffix("/") && canonicalDir.count > 1 ? String(canonicalDir.dropLast()) : canonicalDir
        let canonicalSocketPath = "\(trimmed)/\(resolution.socketName)"
        guard ModuleEventSocketPath.isValidSunPath(canonicalSocketPath) else {
            Darwin.close(dirFD)
            return nil
        }
        return ModuleEventDirectory(
            dirFD: dirFD,
            directoryPath: trimmed,
            socketName: resolution.socketName,
            socketPath: canonicalSocketPath,
            isFallback: resolution.isFallback
        )
    }

    private static func openVerifiedParent(at parentURL: URL) -> Int32? {
        let parentPath = parentURL.standardizedFileURL.path
        var existing = stat()
        if lstat(parentPath, &existing) != 0 {
            guard errno == ENOENT else { return nil }
            try? FileManager.default.createDirectory(
                at: parentURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        let fd = open(parentPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFDIR,
              st.st_uid == getuid()
        else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    private static func verifyAndSecureLeaf(dirFD: Int32) -> Bool {
        var st = stat()
        guard fstat(dirFD, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFDIR,
              st.st_uid == getuid()
        else {
            return false
        }
        if (st.st_mode & 0o777) != 0o700 {
            guard fchmod(dirFD, 0o700) == 0,
                  fstat(dirFD, &st) == 0,
                  (st.st_mode & 0o777) == 0o700
            else {
                return false
            }
        }
        return true
    }

    private static func canonicalPath(of fd: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) != -1 else { return nil }
        return buffer.withUnsafeBufferPointer { ptr -> String? in
            guard let base = ptr.baseAddress else { return nil }
            return String(cString: base)
        }
    }

    /// Removes stale sockets matching `^e-([1-9][0-9]*)\.sock$` whose PID != ownPID, whose entry is a
    /// `S_IFSOCK` owned by `getuid()`, and whose PID is strictly dead (`ESRCH`).
    @discardableResult
    public func sweepDeadSockets(
        ownPID: pid_t = getpid(),
        ownerUID: uid_t = getuid(),
        isPIDAlive: (pid_t) -> Bool = { pid in !(kill(pid, 0) == -1 && errno == ESRCH) }
    ) -> Int {
        guard !isClosed else { return 0 }
        let dupFD = dup(dirFD)
        guard dupFD >= 0 else { return 0 }
        guard let dir = fdopendir(dupFD) else {
            Darwin.close(dupFD)
            return 0
        }
        defer { closedir(dir) }

        var removed = 0
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            guard let pid = ModuleEventSocketPath.parseSocketPID(fileName: name), pid != ownPID else {
                continue
            }
            var st = stat()
            guard fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0,
                  (st.st_mode & S_IFMT) == S_IFSOCK,
                  st.st_uid == ownerUID,
                  !isPIDAlive(pid)
            else {
                continue
            }
            if unlinkat(dirFD, name, 0) == 0 {
                removed += 1
            }
        }
        return removed
    }

    /// Checks for a conflicting entry at `socketName` before `bind()`. Unlinks only an existing `S_IFSOCK`
    /// owned by `getuid()`; fails closed on any regular file, symlink, directory, or foreign owner.
    public func prepareForBind() -> Bool {
        guard !isClosed else { return false }
        var st = stat()
        if fstatat(dirFD, socketName, &st, AT_SYMLINK_NOFOLLOW) != 0 {
            return errno == ENOENT
        }
        guard (st.st_mode & S_IFMT) == S_IFSOCK, st.st_uid == getuid() else {
            return false
        }
        return unlinkat(dirFD, socketName, 0) == 0
    }

    /// Sets mode `0600` on the bound socket before `listen()`, verifies `S_IFSOCK` + `getuid()` + `0600`,
    /// and records `(st_dev, st_ino)` for later integrity and shutdown checks.
    public func secureBoundSocket() -> SocketIdentity? {
        guard !isClosed else { return nil }
        var st = stat()
        guard fstatat(dirFD, socketName, &st, AT_SYMLINK_NOFOLLOW) == 0,
              (st.st_mode & S_IFMT) == S_IFSOCK,
              st.st_uid == getuid()
        else {
            return nil
        }
        if fchmodat(dirFD, socketName, 0o600, AT_SYMLINK_NOFOLLOW) != 0 {
            // Fallback without AT_SYMLINK_NOFOLLOW only if the OS returns ENOTSUP for a socket we just verified is S_IFSOCK.
            guard errno == ENOTSUP, fchmodat(dirFD, socketName, 0o600, 0) == 0 else {
                return nil
            }
        }
        guard fstatat(dirFD, socketName, &st, AT_SYMLINK_NOFOLLOW) == 0,
              (st.st_mode & S_IFMT) == S_IFSOCK,
              st.st_uid == getuid(),
              (st.st_mode & 0o777) == 0o600
        else {
            return nil
        }
        let identity = SocketIdentity(dev: st.st_dev, ino: st.st_ino)
        boundIdentity = identity
        return identity
    }

    /// True only when `socketName` inside `dirFD` is still our exact bound `(dev, ino)` `S_IFSOCK` owned by `getuid()`.
    public func isBoundSocketIntact() -> Bool {
        guard !isClosed, let boundIdentity else { return false }
        var st = stat()
        guard fstatat(dirFD, socketName, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFSOCK
            && st.st_uid == getuid()
            && st.st_dev == boundIdentity.dev
            && st.st_ino == boundIdentity.ino
    }

    /// Unlinks `socketName` only if `(st_dev, st_ino)` still matches the socket we bound.
    @discardableResult
    public func unlinkBoundSocket() -> Bool {
        guard isBoundSocketIntact() else { return false }
        boundIdentity = nil
        return unlinkat(dirFD, socketName, 0) == 0
    }
}
