//
//  MaintenanceTools+Diagnostics.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import MenuBarModel

/// The files Troubleshooting hands over: an item list, capture samples and the logs.
nonisolated extension MaintenanceTools {
    /// Whether folder holds any capture samples to show.
    static func hasCaptureSamples(in folder: URL) -> Bool {
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return contents.contains(where: CaptureDiagnostics.isSampleFileName)
    }

    /// Writes a fresh item list directly to destination without leaving an internal copy in Logs.
    @MainActor
    static func saveItemList(
        to destination: URL,
        write: (URL) throws -> Void = { try ItemEnumerationDump.run(writingTo: $0) }
    ) throws {
        guard !RevealGate.Settings(defaults: .standard).isAnyLockOn else {
            throw CocoaError(.fileWriteUnknown)
        }
        try write(destination)
    }

    /// Writes a fresh item list beside the logs and returns where it is. It names every app's items, so it writes
    /// nothing while a reveal lock is on, for Tools and rebrab://dump-items alike (MB-SEC-056).
    @MainActor
    static func writeItemList() throws -> URL {
        guard !RevealGate.Settings(defaults: .standard).isAnyLockOn, let dump = ItemEnumerationDump.run() else {
            throw CocoaError(.fileWriteUnknown)
        }
        return dump
    }

    /// The folder an export zips: the logs (excluding app-generated item dumps), and the capture samples when there are any.
    /// Copies entries strictly from held `O_NOFOLLOW`-validated directory descriptors and skips symlinks,
    /// hard links, foreign-owned files, nested directories, and non-regular files. Oversized files are
    /// tail-truncated to the last `maxFileBytes` of the held descriptor's snapshot with a truncation note
    /// rather than failing the export.
    static func stageDiagnostics(
        logs: URL,
        samples: URL?,
        in staging: URL,
        maxFileBytes: Int = 64 * 1024 * 1024,
        maxTotalBytes: Int = 256 * 1024 * 1024,
        expectedOwnerUID: uid_t = getuid(),
        onAfterDirectoryOpen: (() throws -> Void)? = nil,
        onBeforeFileSnapshot: ((String) throws -> Void)? = nil
    ) throws -> URL {
        let fileManager = FileManager.default
        let root = staging.appending(path: "Rebrab Diagnostics", directoryHint: .isDirectory)
        try? fileManager.removeItem(at: root)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)

        let logsFD = DiagnosticLogger.openConfinedDirectory(at: logs, createLeafIfMissing: false)
        if logsFD >= 0 {
            defer { close(logsFD) }
            try onAfterDirectoryOpen?()
            let logsDest = root.appending(path: "Logs", directoryHint: .isDirectory)
            try fileManager.createDirectory(at: logsDest, withIntermediateDirectories: true)
            _ = try copyConfinedDirectoryContents(
                from: logsFD,
                to: logsDest,
                include: DiagnosticLogger.isGeneratedLogFileName,
                maxFileBytes: maxFileBytes,
                maxTotalBytes: maxTotalBytes,
                expectedOwnerUID: expectedOwnerUID,
                onBeforeFileSnapshot: onBeforeFileSnapshot
            )
        }

        if let samples {
            let samplesFD = DiagnosticLogger.openConfinedDirectory(at: samples, createLeafIfMissing: false)
            if samplesFD >= 0 {
                defer { close(samplesFD) }
                try onAfterDirectoryOpen?()
                let samplesDest = root.appending(path: "Capture Samples", directoryHint: .isDirectory)
                let copied = try copyConfinedDirectoryContents(
                    from: samplesFD,
                    to: samplesDest,
                    include: CaptureDiagnostics.isSampleFileName,
                    createDestinationLazily: true,
                    maxFileBytes: maxFileBytes,
                    maxTotalBytes: maxTotalBytes,
                    expectedOwnerUID: expectedOwnerUID,
                    onBeforeFileSnapshot: onBeforeFileSnapshot
                )
                if copied == 0 {
                    try? fileManager.removeItem(at: samplesDest)
                }
            }
        }
        return root
    }

    private static func copyConfinedDirectoryContents(
        from dirFD: Int32,
        to destinationDirectory: URL,
        include: (String) -> Bool,
        createDestinationLazily: Bool = false,
        maxFileBytes: Int = 64 * 1024 * 1024,
        maxTotalBytes: Int = 256 * 1024 * 1024,
        expectedOwnerUID: uid_t = getuid(),
        onBeforeFileSnapshot: ((String) throws -> Void)? = nil
    ) throws -> Int {
        let dupFD = dup(dirFD)
        guard dupFD >= 0 else { return 0 }
        guard let dirStream = fdopendir(dupFD) else {
            close(dupFD)
            return 0
        }
        defer { closedir(dirStream) }

        var copiedCount = 0
        var totalBytes = 0
        var createdDestination = !createDestinationLazily
        var stagedFileNames = Set<String>()
        var truncationNotes = [String]()

        // Exclude unrelated files before opening them or naming them in truncation notes.
        for name in confinedEntryNames(in: dirStream) where include(name) {
            let fd = openat(dirFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { continue }
            defer { close(fd) }

            guard DiagnosticLogger.validateOwnedSingleLinkRegularFile(fd, expectedUID: expectedOwnerUID) != nil else {
                continue
            }
            let remainingBudget = maxTotalBytes - totalBytes
            guard remainingBudget > 0 else {
                truncationNotes.append("\(name): omitted (export size limit of \(maxTotalBytes) bytes reached)")
                continue
            }
            try onBeforeFileSnapshot?(name)
            let (data, note) = try readTailBoundedBytes(
                from: fd,
                fileName: name,
                limit: min(maxFileBytes, remainingBudget)
            )
            totalBytes += data.count
            if let note { truncationNotes.append(note) }

            if !createdDestination {
                try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
                createdDestination = true
            }
            try data.write(to: destinationDirectory.appendingPathComponent(name), options: .atomic)
            stagedFileNames.insert(name)
            copiedCount += 1
        }
        if !truncationNotes.isEmpty {
            if !createdDestination {
                try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
            }
            let noteBody = (["Some diagnostic files were cut to stay within export size limits:"] + truncationNotes)
                .joined(separator: "\n") + "\n"
            try writeExclusiveTruncationNote(Data(noteBody.utf8), in: destinationDirectory, avoiding: stagedFileNames)
        }
        return copiedCount
    }

    /// Writes the truncation note using `O_CREAT | O_EXCL | O_NOFOLLOW` so a staged source file named
    /// `TRUNCATED.txt` or any case variant (e.g. `truncated.txt` on case-insensitive APFS) is never overwritten.
    /// Falls back to a UUID-suffixed name with the same exclusive-create flags and 0600 mode if the 65 fixed
    /// candidate names are all taken.
    static func writeExclusiveTruncationNote(
        _ data: Data,
        in destinationDirectory: URL,
        avoiding existingNames: Set<String>
    ) throws {
        let lowerExisting = Set(existingNames.map { $0.lowercased() })
        let candidates = ["TRUNCATED.txt", "TRUNCATED-export-note.txt"]
            + (2 ... 64).map { "TRUNCATED-export-note-\($0).txt" }
        for candidate in candidates where !lowerExisting.contains(candidate.lowercased()) {
            if try tryWriteExclusiveTruncationNote(data, named: candidate, in: destinationDirectory) {
                return
            }
        }
        for _ in 0 ..< 8 {
            let candidate = "TRUNCATED-export-note-\(UUID().uuidString).txt"
            guard !lowerExisting.contains(candidate.lowercased()) else { continue }
            if try tryWriteExclusiveTruncationNote(data, named: candidate, in: destinationDirectory) {
                return
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    private static func tryWriteExclusiveTruncationNote(
        _ data: Data,
        named fileName: String,
        in destinationDirectory: URL
    ) throws -> Bool {
        let url = destinationDirectory.appendingPathComponent(fileName)
        let fd = open(url.path(percentEncoded: false), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if fd >= 0 {
            defer { close(fd) }
            try writeAllBytes(data, to: fd)
            return true
        }
        if errno == EEXIST {
            return false
        }
        throw CocoaError(.fileWriteUnknown)
    }

    private static func writeAllBytes(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let count = write(fd, base.advanced(by: written), rawBuffer.count - written)
                if count > 0 {
                    written += count
                } else if count < 0, errno == EINTR {
                    continue
                } else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
        }
    }

    private static func confinedEntryNames(in dirStream: UnsafeMutablePointer<DIR>) -> [String] {
        var names = [String]()
        while let entry = readdir(dirStream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                    String(cString: $0)
                }
            }
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
                continue
            }
            names.append(name)
        }
        return names.sorted()
    }

    private static func readTailBoundedBytes(
        from fd: Int32,
        fileName: String,
        limit: Int
    ) throws -> (Data, String?) {
        // Snapshot the authoritative end offset directly from the held descriptor so concurrent growth
        // after fstat cannot silently turn a tail excerpt into head bytes or report a stale size.
        let endPos = lseek(fd, 0, SEEK_END)
        guard endPos >= 0 else {
            let (data, hasMore) = try readBoundedBytes(from: fd, maxBytes: limit, probeExtraByte: true)
            let note = hasMore
                ? "\(fileName): kept first \(data.count) bytes (offset 0..<\(data.count); seek unavailable; limit \(limit) bytes)"
                : nil
            return (data, note)
        }
        let snapshotSize = Int(endPos)
        let startOffset = max(0, snapshotSize - limit)
        let targetLength = snapshotSize - startOffset
        if lseek(fd, off_t(startOffset), SEEK_SET) < 0 {
            _ = lseek(fd, 0, SEEK_SET)
            let (data, hasMore) = try readBoundedBytes(from: fd, maxBytes: limit, probeExtraByte: true)
            let note = (hasMore || snapshotSize > data.count)
                ? "\(fileName): kept first \(data.count) bytes (offset 0..<\(data.count) of \(snapshotSize)-byte snapshot; seek failed; limit \(limit) bytes)"
                : nil
            return (data, note)
        }
        let (data, _) = try readBoundedBytes(from: fd, maxBytes: targetLength, probeExtraByte: false)
        guard startOffset > 0 else {
            return (data, nil)
        }
        let keptEnd = startOffset + data.count
        let note = "\(fileName): kept bytes \(startOffset)..<\(keptEnd) of \(snapshotSize)-byte snapshot (tail \(data.count) bytes; limit \(limit) bytes)"
        return (data, note)
    }

    private static func readBoundedBytes(
        from fd: Int32,
        maxBytes: Int,
        probeExtraByte: Bool
    ) throws -> (Data, Bool) {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 32 * 1024)
        while data.count < maxBytes {
            let remaining = min(buffer.count, maxBytes - data.count)
            let count = buffer.withUnsafeMutableBytes { ptr in
                read(fd, ptr.baseAddress, remaining)
            }
            if count > 0 {
                data.append(contentsOf: buffer.prefix(count))
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw CocoaError(.fileReadUnknown)
            }
        }
        var hasMore = false
        if probeExtraByte, data.count == maxBytes {
            var extra: UInt8 = 0
            if read(fd, &extra, 1) > 0 { hasMore = true }
        }
        return (data, hasMore)
    }

    @concurrent
    static func exportDiagnostics(
        logs: URL,
        samples: URL?,
        to destination: URL,
        archive: @Sendable (_ source: URL, _ destination: URL) async throws -> Void = { source, destination in
            try await run(path: "/usr/bin/ditto", arguments: zipArguments(source: source, destination: destination))
        }
    ) async throws {
        let staging = FileManager.default.temporaryDirectory.appending(path: "ThawDiagnosticsExport-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: staging) }
        let root = try stageDiagnostics(logs: logs, samples: samples, in: staging)
        try await atomicallyReplaceItem(at: destination) { temporaryArchive in
            try await archive(root, temporaryArchive)
        }
    }

    /// ditto keeps the folder name inside the zip and leaves resource forks out of it.
    static func zipArguments(source: URL, destination: URL) -> [String] {
        ["-c", "-k", "--sequesterRsrc", "--keepParent", source.path(percentEncoded: false), destination.path(percentEncoded: false)]
    }

    /// Puts a copy of source at destination atomically, keeping any prior file intact if copying fails.
    static func replaceItem(
        at destination: URL,
        withCopyOf source: URL,
        copy: (_ source: URL, _ destination: URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }
    ) throws {
        try atomicallyReplaceItem(at: destination) { temporaryFile in
            try copy(source, temporaryFile)
        }
    }

    /// Writes into a unique temporary file on destination's volume and swaps it into place only after writing succeeds.
    static func atomicallyReplaceItem(at destination: URL, writing: (URL) throws -> Void) throws {
        let fileManager = FileManager.default
        let replacementDirectory = try fileManager.url(
            for: .itemReplacementDirectory,
            in: .userDomainMask,
            appropriateFor: destination,
            create: true
        )
        defer { try? fileManager.removeItem(at: replacementDirectory) }
        let temporaryFile = replacementDirectory.appending(path: "\(UUID().uuidString)-\(destination.lastPathComponent)")
        try writing(temporaryFile)
        _ = try fileManager.replaceItemAt(destination, withItemAt: temporaryFile)
    }

    /// Async counterpart to `atomicallyReplaceItem(at:writing:)` for subprocess writers like `ditto`.
    @concurrent
    static func atomicallyReplaceItem(at destination: URL, writing: @Sendable (URL) async throws -> Void) async throws {
        let fileManager = FileManager.default
        let replacementDirectory = try fileManager.url(
            for: .itemReplacementDirectory,
            in: .userDomainMask,
            appropriateFor: destination,
            create: true
        )
        defer { try? fileManager.removeItem(at: replacementDirectory) }
        let temporaryFile = replacementDirectory.appending(path: "\(UUID().uuidString)-\(destination.lastPathComponent)")
        try await writing(temporaryFile)
        _ = try fileManager.replaceItemAt(destination, withItemAt: temporaryFile)
    }
}
