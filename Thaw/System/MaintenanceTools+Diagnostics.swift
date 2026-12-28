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
            try copyConfinedDirectoryContents(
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
                try copyConfinedDirectoryContents(
                    from: samplesFD,
                    to: samplesDest,
                    include: CaptureDiagnostics.isSampleFileName,
                    createDestinationLazily: true,
                    maxFileBytes: maxFileBytes,
                    maxTotalBytes: maxTotalBytes,
                    expectedOwnerUID: expectedOwnerUID,
                    onBeforeFileSnapshot: onBeforeFileSnapshot
                )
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
    ) throws {
        var totalBytes = 0
        var createdDestination = !createDestinationLazily
        var truncationNotes = [String]()

        // Exclude unrelated files before opening them or naming them in truncation notes.
        for name in HandoffDirectory.entryNames(in: dirFD).sorted() where include(name) {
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
        }
        if !truncationNotes.isEmpty {
            let noteBody = (["Some diagnostic files were cut to stay within export size limits:"] + truncationNotes)
                .joined(separator: "\n") + "\n"
            // No copied file has this name: include takes only generated logs or samples.
            let note = destinationDirectory.appendingPathComponent("TRUNCATED.txt").path(percentEncoded: false)
            guard FileManager.default.createFile(atPath: note, contents: Data(noteBody.utf8), attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
    }

    private static func readTailBoundedBytes(
        from fd: Int32,
        fileName: String,
        limit: Int
    ) throws -> (Data, String?) {
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        do {
            // Snapshot the authoritative end offset directly from the held descriptor so concurrent growth
            // after fstat cannot silently turn a tail excerpt into head bytes or report a stale size.
            let snapshotSize = try Int(handle.seekToEnd())
            let startOffset = max(0, snapshotSize - limit)
            try handle.seek(toOffset: UInt64(startOffset))
            let data = try handle.read(upToCount: snapshotSize - startOffset) ?? Data()
            guard startOffset > 0 else { return (data, nil) }
            let keptEnd = startOffset + data.count
            let note = "\(fileName): kept bytes \(startOffset)..<\(keptEnd) of \(snapshotSize)-byte snapshot (tail \(data.count) bytes; limit \(limit) bytes)"
            return (data, note)
        } catch {
            throw CocoaError(.fileReadUnknown)
        }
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
