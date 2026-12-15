//
//  DiagnosticLogger+Confinement.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation

extension DiagnosticLogger {
    /// Validates a diagnostic log leaf filename: non-empty, no path separators or NUL bytes,
    /// not `.` or `..`, and ending in `.log` with a non-empty stem.
    public static func validatedLogFileName(_ name: String) -> String? {
        guard !name.isEmpty,
              name != ".",
              name != "..",
              !name.contains("/"),
              !name.contains("\0"),
              name.hasSuffix(".log"),
              name.count > 4
        else { return nil }
        return name
    }

    /// Validates that `fileURL` is a direct `file://` child of `directory` with a valid `.log` filename,
    /// returning the leaf filename when confined or nil otherwise.
    public static func confinedLogFileName(for fileURL: URL, in directory: URL) -> String? {
        guard fileURL.isFileURL, directory.isFileURL else { return nil }
        let rawComponents = fileURL.pathComponents
        guard !rawComponents.contains(".."), !rawComponents.contains(".") else { return nil }
        let parentPath = normalizedDirectoryPath(fileURL.standardizedFileURL.deletingLastPathComponent())
        let expectedPath = normalizedDirectoryPath(directory.standardizedFileURL)
        guard parentPath == expectedPath else { return nil }
        return validatedLogFileName(fileURL.lastPathComponent)
    }

    /// Opens `directory` without following symlinks on app-owned components, verifying `S_ISDIR` and ownership by `getuid()`.
    ///
    /// Returns a directory file descriptor (caller must `close`), or `-1` on refusal or error.
    public static func openConfinedDirectory(at directory: URL, createLeafIfMissing: Bool = false) -> Int32 {
        guard directory.isFileURL else { return -1 }
        let standardized = directory.standardizedFileURL
        guard !standardized.pathComponents.contains("..") else { return -1 }

        if let homeSteps = productionRelativeSteps(for: standardized) {
            return walkConfinedDirectory(
                anchor: FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL,
                components: homeSteps,
                createMissing: createLeafIfMissing
            )
        }
        if let tempAnchorAndSteps = temporaryRelativeSteps(for: standardized) {
            return walkConfinedDirectory(
                anchor: tempAnchorAndSteps.anchor,
                components: tempAnchorAndSteps.steps,
                createMissing: createLeafIfMissing
            )
        }
        let parent = standardized.deletingLastPathComponent()
        let leaf = standardized.lastPathComponent
        guard !leaf.isEmpty, leaf != "/", leaf != ".", leaf != ".." else { return -1 }
        return walkConfinedDirectory(anchor: parent, components: [leaf], createMissing: createLeafIfMissing)
    }

    /// Verifies that an open file descriptor is a regular file owned by `expectedUID` with `st_nlink == 1` (no hard links).
    public static func validateOwnedSingleLinkRegularFile(
        _ fd: Int32,
        expectedUID: uid_t = getuid()
    ) -> stat? {
        var st = stat()
        guard fstat(fd, &st) == 0 else { return nil }
        guard isOwnedSingleLinkRegularFile(st, expectedUID: expectedUID) else { return nil }
        return st
    }

    /// Pure metadata policy check for a regular file owned by `expectedUID` with `st_nlink == 1`.
    public static func isOwnedSingleLinkRegularFile(
        _ st: stat,
        expectedUID: uid_t = getuid()
    ) -> Bool {
        guard (st.st_mode & S_IFMT) == S_IFREG,
              st.st_uid == expectedUID,
              st.st_nlink == 1
        else { return false }
        return true
    }

    /// Verifies that an open directory descriptor is a directory owned by `getuid()`.
    public static func validateOwnedDirectory(_ fd: Int32) -> Bool {
        var st = stat()
        guard fstat(fd, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR && st.st_uid == getuid()
    }

    /// Opens an existing confined log file inside `directory` for append without `O_CREAT` or following symlinks,
    /// rejecting non-regular files, unowned files, and hard links (`st_nlink != 1`).
    static func openExistingConfinedLogFile(named fileName: String, in directory: URL) -> (fd: Int32, size: UInt64)? {
        guard let validName = validatedLogFileName(fileName) else { return nil }
        let dirFD = openConfinedDirectory(at: directory, createLeafIfMissing: false)
        guard dirFD >= 0 else { return nil }
        defer { close(dirFD) }

        let fd = openat(dirFD, validName, O_WRONLY | O_APPEND | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        guard let st = validateOwnedSingleLinkRegularFile(fd) else {
            close(fd)
            return nil
        }
        return (fd, UInt64(max(0, st.st_size)))
    }

    /// Atomically creates a brand-new log file inside `directory` using `O_CREAT | O_EXCL | O_NOFOLLOW`,
    /// advancing numeric suffixes on `EEXIST` so collisions or planted entries can never be attached.
    static func createExclusiveLogFile(in directory: URL, baseName: String) -> (fd: Int32, fileURL: URL)? {
        let dirFD = openConfinedDirectory(at: directory, createLeafIfMissing: true)
        guard dirFD >= 0 else { return nil }
        defer { close(dirFD) }

        for attempt in 1 ... logCreationAttempts {
            let candidateName = attempt == 1 ? "\(baseName).log" : "\(baseName)_\(attempt).log"
            guard validatedLogFileName(candidateName) != nil else { return nil }
            let fd = openat(dirFD, candidateName, O_WRONLY | O_APPEND | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            if fd >= 0 {
                guard validateOwnedSingleLinkRegularFile(fd) != nil else {
                    close(fd)
                    return nil
                }
                return (fd, directory.appendingPathComponent(candidateName))
            }
            if errno == EEXIST {
                continue
            }
            return nil
        }
        return nil
    }

    private static func productionRelativeSteps(for directory: URL) -> [String]? {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        let prodDir = home
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("Rebrab", isDirectory: true)
            .standardizedFileURL
        guard directory.path == prodDir.path else { return nil }
        return ["Library", "Logs", "Rebrab"]
    }

    private static func temporaryRelativeSteps(for directory: URL) -> (anchor: URL, steps: [String])? {
        let tempURL = FileManager.default.temporaryDirectory.standardizedFileURL
        let resolvedTempURL = tempURL.resolvingSymlinksInPath().standardizedFileURL
        let dirPath = directory.path
        for root in [tempURL.path, resolvedTempURL.path] {
            let prefix = root.hasSuffix("/") ? root : root + "/"
            guard dirPath.hasPrefix(prefix) else { continue }
            let suffix = String(dirPath.dropFirst(prefix.count))
            let steps = suffix.split(separator: "/").map(String.init)
            guard !steps.isEmpty, !steps.contains("."), !steps.contains("..") else { return nil }
            return (resolvedTempURL, steps)
        }
        return nil
    }

    private static func walkConfinedDirectory(
        anchor: URL,
        components: [String],
        createMissing: Bool
    ) -> Int32 {
        var currentFD = open(anchor.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard currentFD >= 0 else { return -1 }

        for (index, component) in components.enumerated() {
            let isLeaf = index == components.count - 1
            let nextFD = openStepDirectory(
                parentFD: currentFD,
                component: component,
                createIfMissing: createMissing && (isLeaf || component != "Library")
            )
            close(currentFD)
            guard nextFD >= 0 else { return -1 }
            currentFD = nextFD
        }
        return currentFD
    }

    private static func openStepDirectory(parentFD: Int32, component: String, createIfMissing: Bool) -> Int32 {
        var fd = openat(parentFD, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0, errno == ENOENT, createIfMissing {
            guard mkdirat(parentFD, component, 0o700) == 0 || errno == EEXIST else { return -1 }
            fd = openat(parentFD, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else { return -1 }
        guard validateOwnedDirectory(fd) else {
            close(fd)
            return -1
        }
        return fd
    }

    private static func normalizedDirectoryPath(_ url: URL) -> String {
        let path = url.path
        if path.hasPrefix("/private/var/") {
            return String(path.dropFirst("/private".count))
        }
        return path
    }
}
