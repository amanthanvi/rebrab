//
//  HandoffDirectory.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import MenuBarModel

/// The Settings link's import handoff directory (#428, design r3 §6, r7 §1): `<root>/rebrab-link/<hostPID>-<UUID>`, one per link
/// generation. The host creates it before it launches the child and releases it when the generation is let go; the child opens
/// it without creating anything, writes an import file into it (`withHandoffFile`) and the host reads that file back
/// (`readHandoffFile`). Every component under the root is opened `O_NOFOLLOW` (the root itself is opened by path: `/var` is a
/// link) and checked on its descriptor (a directory or regular file of the
/// user's own, `mode & 0o077 == 0`), every call is descriptor-relative, and nothing is removed unless it still has the identity
/// recorded when it was made or opened (`removeDirectoryIfUnchanged`). The gap between a check and its `unlinkat` is accepted:
/// another process of the same user is outside the threat model (r1-1).
nonisolated final class HandoffDirectory {
    /// A file system object's identity: two `stat`s show the same file when their identities are equal.
    struct Identity: Equatable {
        let dev: dev_t
        let ino: ino_t

        init(_ info: stat) {
            dev = info.st_dev
            ino = info.st_ino
        }
    }

    /// Why a handoff step failed. Refusals leave whatever was there.
    enum Failure: Error, Equatable {
        /// The `rebrab-link` parent is missing, can't be opened, or isn't a private directory of the user's own.
        case parent(Int32)
        /// The generation directory couldn't be made, opened or verified.
        case setup(Int32)
        /// The name isn't what was made or checked: wrong type, owner, mode, link count, or a different file.
        case refused
        /// No file by that name.
        case missing
        /// The file is larger than the reader takes.
        case tooLarge
        /// A read, write or close failed.
        case io(Int32)
    }

    static let parentName = "rebrab-link"
    static let diagLog = DiagLog(category: "SettingsLinkHandoff")

    /// The parent `rebrab-link` directory and the generation directory; -1 once released or closed.
    private(set) var parentFD: Int32
    private(set) var dirFD: Int32
    let leafName: String
    let token: UUID
    let ownerUID: uid_t
    /// The generation directory's identity, recorded when it was made (the host) or opened (the child).
    let identity: Identity
    /// Whether this end made the directory, and so removes it on `release`; the child's only closes.
    let ownsDirectory: Bool

    private init(parentFD: Int32, dirFD: Int32, leafName: String, token: UUID, ownerUID: uid_t, identity: Identity, ownsDirectory: Bool) {
        self.parentFD = parentFD
        self.dirFD = dirFD
        self.leafName = leafName
        self.token = token
        self.ownerUID = ownerUID
        self.identity = identity
        self.ownsDirectory = ownsDirectory
    }

    deinit {
        closeDescriptors()
    }

    // MARK: Names and checks

    static func leafName(hostPID: pid_t, token: UUID) -> String {
        "\(hostPID)-\(token.uuidString)"
    }

    /// A generation directory's name, parsed strictly: a positive decimal PID with no leading zero, a hyphen, a canonical UUID.
    static func parseLeafName(_ name: String) -> (pid: pid_t, token: UUID)? {
        guard let hyphen = name.firstIndex(of: "-") else { return nil }
        let digits = name[..<hyphen], rest = String(name[name.index(after: hyphen)...])
        guard let first = digits.first, first != "0", digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber),
              let pid = pid_t(digits), pid > 0, let token = canonicalUUID(rest)
        else { return nil }
        return (pid, token)
    }

    /// The UUID text is exactly its canonical form, so case or braces can't make two names for one token.
    static func canonicalUUID(_ text: String) -> UUID? {
        guard let uuid = UUID(uuidString: text), uuid.uuidString == text else { return nil }
        return uuid
    }

    /// Owned by ownerUID, with no group or other access.
    static func isAcceptable(mode: mode_t, uid: uid_t, ownerUID: uid_t) -> Bool {
        uid == ownerUID && mode & 0o077 == 0
    }

    static func isAcceptableDirectory(_ info: stat, ownerUID: uid_t) -> Bool {
        info.st_mode & S_IFMT == S_IFDIR && isAcceptable(mode: info.st_mode, uid: info.st_uid, ownerUID: ownerUID)
    }

    // MARK: The host's directory

    /// Makes the generation directory (r7 §1). `EEXIST` is rejected and retried once with a new token, then the setup fails
    /// closed. Right after `mkdirat`, `fstatat(NOFOLLOW)` records the identity of an acceptable directory; if it fails or sees
    /// anything else, nothing is recorded or removed. The opened descriptor must be that same acceptable directory, or the
    /// setup fails and the name is removed only if it's unchanged (`removeDirectoryIfUnchanged`). `afterMaking` runs right after
    /// `mkdirat` and `beforeOpening` right after the identity is recorded (tests).
    static func create(
        root: URL,
        hostPID: pid_t = getpid(),
        ownerUID: uid_t = getuid(),
        makeToken: () -> UUID = UUID.init,
        afterMaking: (Int32, String) -> Void = { _, _ in },
        beforeOpening: (Int32, String) -> Void = { _, _ in }
    ) throws(Failure) -> HandoffDirectory {
        let parentFD = try openParent(root: root, ownerUID: ownerUID, creating: true)
        var installed = false
        defer { if !installed { Darwin.close(parentFD) } }
        var made: (name: String, token: UUID)?
        for _ in 0 ..< 2 {
            let token = makeToken()
            let name = leafName(hostPID: hostPID, token: token)
            if mkdirat(parentFD, name, 0o700) == 0 {
                made = (name, token)
                break
            }
            guard errno == EEXIST else { throw .setup(errno) }
        }
        guard let made else { throw .setup(EEXIST) }
        let (name, token) = made
        afterMaking(parentFD, name)
        var recorded = stat()
        guard fstatat(parentFD, name, &recorded, AT_SYMLINK_NOFOLLOW) == 0 else { throw .setup(errno) }
        guard isAcceptableDirectory(recorded, ownerUID: ownerUID) else { throw .setup(EPERM) }
        beforeOpening(parentFD, name)
        let dirFD = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        var opened = stat()
        let failed = dirFD < 0 || fstat(dirFD, &opened) != 0
        guard !failed, Identity(recorded) == Identity(opened), isAcceptableDirectory(opened, ownerUID: ownerUID) else {
            let code = failed ? errno : EPERM
            if dirFD >= 0 { Darwin.close(dirFD) }
            removeDirectoryIfUnchanged(parentFD: parentFD, name: name, recorded: Identity(recorded), ownerUID: ownerUID)
            throw .setup(code)
        }
        installed = true
        return HandoffDirectory(
            parentFD: parentFD, dirFD: dirFD, leafName: name, token: token, ownerUID: ownerUID, identity: Identity(opened), ownsDirectory: true
        )
    }

    /// The child's view of the host's directory: opened and verified, never created.
    static func open(root: URL, hostPID: pid_t, token: UUID, ownerUID: uid_t = getuid()) throws(Failure) -> HandoffDirectory {
        let parentFD = try openParent(root: root, ownerUID: ownerUID, creating: false)
        let name = leafName(hostPID: hostPID, token: token)
        let dirFD = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        var opened = stat()
        let failed = dirFD < 0 || fstat(dirFD, &opened) != 0
        guard !failed, isAcceptableDirectory(opened, ownerUID: ownerUID) else {
            let code = failed ? errno : EPERM
            if dirFD >= 0 { Darwin.close(dirFD) }
            Darwin.close(parentFD)
            throw .setup(code)
        }
        return HandoffDirectory(
            parentFD: parentFD, dirFD: dirFD, leafName: name, token: token, ownerUID: ownerUID, identity: Identity(opened), ownsDirectory: false
        )
    }

    /// `root/rebrab-link`, opened `O_NOFOLLOW` and verified on its descriptor. Only the host creates it; the child and the
    /// sweep never do.
    static func openParent(root: URL, ownerUID: uid_t, creating: Bool) throws(Failure) -> Int32 {
        let rootFD = Darwin.open(root.standardizedFileURL.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard rootFD >= 0 else { throw .parent(errno) }
        defer { Darwin.close(rootFD) }
        if creating, mkdirat(rootFD, parentName, 0o700) != 0, errno != EEXIST { throw .parent(errno) }
        let parentFD = openat(rootFD, parentName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parentFD >= 0 else { throw .parent(errno) }
        var info = stat()
        guard fstat(parentFD, &info) == 0, isAcceptableDirectory(info, ownerUID: ownerUID) else {
            Darwin.close(parentFD)
            throw .parent(EPERM)
        }
        return parentFD
    }

    // MARK: Release

    /// Lets the generation go, once: the host removes its `import-<UUID>` files and then the directory, only if the name still
    /// has the identity recorded at creation; a foreign entry keeps the directory for the sweep. The child only closes. Both
    /// descriptors read -1 afterwards, so `deinit` closes nothing the process may since have reused (r7 §7).
    func release() {
        guard dirFD >= 0 else { return }
        if ownsDirectory {
            let keptCount = Self.removeHandoffFiles(in: dirFD, ownerUID: ownerUID)
            if !Self.removeDirectoryIfUnchanged(parentFD: parentFD, name: leafName, recorded: identity, ownerUID: ownerUID) {
                Self.diagLog.info("Left a handoff directory for the next sweep (\(keptCount) other entries)")
            }
        }
        closeDescriptors()
    }

    private func closeDescriptors() {
        if dirFD >= 0 { Darwin.close(dirFD) }
        if parentFD >= 0 { Darwin.close(parentFD) }
        dirFD = -1
        parentFD = -1
    }

    /// The one place a generation directory is removed (release, failed setup, the sweep): only if `fstatat(NOFOLLOW)` still
    /// shows the recorded identity, an acceptable directory of ownerUID's, and `AT_REMOVEDIR` (which refuses a non-empty one).
    @discardableResult
    static func removeDirectoryIfUnchanged(parentFD: Int32, name: String, recorded: Identity, ownerUID: uid_t) -> Bool {
        var now = stat()
        guard parentFD >= 0, fstatat(parentFD, name, &now, AT_SYMLINK_NOFOLLOW) == 0, Identity(now) == recorded,
              isAcceptableDirectory(now, ownerUID: ownerUID)
        else { return false }
        return unlinkat(parentFD, name, AT_REMOVEDIR) == 0
    }

    /// Removes the regular `import-<UUID>` files of ownerUID's in a directory, collected before any is unlinked, and returns
    /// how many other entries are left (which keep the directory).
    @discardableResult
    static func removeHandoffFiles(in dirFD: Int32, ownerUID: uid_t) -> Int {
        var others = 0
        for name in entryNames(in: dirFD) {
            var info = stat()
            guard isHandoffFileName(name), fstatat(dirFD, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == ownerUID, unlinkat(dirFD, name, 0) == 0
            else {
                others += 1
                continue
            }
        }
        return others
    }

    /// The names in a directory, but `.` and `..`, read from the start through a close-on-exec duplicate of its descriptor
    /// (which shares the offset, so it's rewound and a second listing sees every entry too).
    static func entryNames(in dirFD: Int32) -> [String] {
        let duplicate = fcntl(dirFD, F_DUPFD_CLOEXEC, 0)
        guard duplicate >= 0 else { return [] }
        lseek(duplicate, 0, SEEK_SET)
        guard let stream = fdopendir(duplicate) else {
            Darwin.close(duplicate)
            return []
        }
        defer { closedir(stream) }
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }
}
