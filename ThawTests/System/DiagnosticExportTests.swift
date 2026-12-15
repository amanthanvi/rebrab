//
//  DiagnosticExportTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

@Suite("Diagnostic export", .serialized, .scratchDefaults)
struct DiagnosticExportTests {
    private struct InjectedExportFailure: Error {}
    private static let logName = "thaw_2026-12-15_13-40-12.log"
    private static let nextLog = "thaw_2026-12-15_13-40-12_2.log"

    private static func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "DiagnosticExportTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Capture samples show only once the folder holds some")
    func samplesNeedFiles() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let samples = root.appending(path: "samples", directoryHint: .isDirectory)
        #expect(!MaintenanceTools.hasCaptureSamples(in: samples), "a missing folder has none")
        try FileManager.default.createDirectory(at: samples, withIntermediateDirectories: true)
        #expect(!MaintenanceTools.hasCaptureSamples(in: samples), "an empty folder has none")
        try Data([1]).write(to: samples.appending(path: "personal.png"))
        #expect(!MaintenanceTools.hasCaptureSamples(in: samples))
        try Data([1]).write(to: samples.appending(path: "crop-1.png"))
        #expect(MaintenanceTools.hasCaptureSamples(in: samples))
    }

    @Test("The export holds the logs, excludes item dumps, and includes capture samples when there are any")
    func stagedContents() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let logs = root.appending(path: "Logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try Data("log".utf8).write(to: logs.appending(path: Self.logName))
        try Data("{\"apps\":[]}".utf8).write(to: logs.appending(path: "item-dump-12345.json"))
        let samples = root.appending(path: "samples", directoryHint: .isDirectory)

        let withoutSamples = try MaintenanceTools.stageDiagnostics(logs: logs, samples: samples, in: root.appending(path: "a"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: withoutSamples.path(percentEncoded: false)) == ["Logs"])
        #expect(FileManager.default.fileExists(atPath: withoutSamples.appending(path: "Logs/\(Self.logName)").path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: withoutSamples.appending(path: "Logs/item-dump-12345.json").path(percentEncoded: false)))

        try FileManager.default.createDirectory(at: samples, withIntermediateDirectories: true)
        try Data([1]).write(to: samples.appending(path: "crop-1.png"))
        let withSamples = try MaintenanceTools.stageDiagnostics(logs: logs, samples: samples, in: root.appending(path: "b"))
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: withSamples.path(percentEncoded: false))) == ["Logs", "Capture Samples"])
        #expect(FileManager.default.fileExists(atPath: withSamples.appending(path: "Logs/\(Self.logName)").path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: withSamples.appending(path: "Logs/item-dump-12345.json").path(percentEncoded: false)))
    }

    @Test("The archive includes generated logs and samples only, even when other files sit beside them")
    func exportZips() async throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let logs = root.appending(path: "Logs", directoryHint: .isDirectory)
        let samples = root.appending(path: "Samples", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: samples, withIntermediateDirectories: true)
        let logger = DiagnosticLogger(forTestingLogDirectory: logs)
        logger.isEnabled = true
        defer { logger.isEnabled = false }
        let generated = try #require(logger.currentLogFile?.lastPathComponent)
        try Data("second log".utf8).write(to: logs.appending(path: Self.nextLog))
        let sampleNames = ["crop-1.png", "cleaned-10.png", "stored-96.png"]
        for name in sampleNames {
            try Data([1]).write(to: samples.appending(path: name))
        }
        for name in ["item-dump-99999.json", "Rebrab Items.json", "notes.log", "crop-1.png", "TRUNCATED.txt", ".DS_Store", "thaw_private.log", "\(Self.logName).bak"] {
            try Data("private".utf8).write(to: logs.appending(path: name))
        }
        for name in ["private.png", "crop-0.png", "crop-97.png", "stored-1.png.bak", "cleaned-1-extra.png", Self.logName] {
            try Data("private".utf8).write(to: samples.appending(path: name))
        }

        let zip = root.appending(path: "out.zip")
        try await MaintenanceTools.exportDiagnostics(logs: logs, samples: samples, to: zip)
        let unpacked = root.appending(path: "unpacked", directoryHint: .isDirectory)
        try await MaintenanceTools.run(path: "/usr/bin/ditto", arguments: ["-x", "-k", zip.path(percentEncoded: false), unpacked.path(percentEncoded: false)])
        let folder = unpacked.appending(path: "Rebrab Diagnostics", directoryHint: .isDirectory)
        let archivedLogs = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "Logs").path)
        let archivedSamples = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "Capture Samples").path)
        #expect(Set(archivedLogs) == [generated, Self.nextLog])
        #expect(Set(archivedSamples) == Set(sampleNames))
    }

    @Test("A failed diagnostics export keeps an existing archive intact")
    func failedExportPreservesExistingArchive() async throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let logs = root.appending(path: "Logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try Data("log".utf8).write(to: logs.appending(path: Self.logName))
        let zip = root.appending(path: "Rebrab Diagnostics.zip")
        let priorBytes = Data("previous-good-archive".utf8)
        try priorBytes.write(to: zip)

        await #expect(throws: InjectedExportFailure.self) {
            try await MaintenanceTools.exportDiagnostics(logs: logs, samples: root.appending(path: "none"), to: zip) { _, tempDestination in
                #expect(tempDestination.standardizedFileURL != zip.standardizedFileURL)
                try Data("partial-garbage".utf8).write(to: tempDestination)
                throw InjectedExportFailure()
            }
        }

        #expect(FileManager.default.fileExists(atPath: zip.path(percentEncoded: false)))
        #expect(try Data(contentsOf: zip) == priorBytes)
    }

    @Test("A failed item-list replacement keeps the previous export intact")
    func failedReplaceItemPreservesPreviousFile() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "source.json")
        let destination = root.appending(path: "Rebrab Items.json")
        try Data("{\"fresh\":true}".utf8).write(to: source)
        let priorBytes = Data("{\"previous\":true}".utf8)
        try priorBytes.write(to: destination)

        #expect(throws: InjectedExportFailure.self) {
            try MaintenanceTools.replaceItem(at: destination, withCopyOf: source) { _, tempDestination in
                #expect(tempDestination.standardizedFileURL != destination.standardizedFileURL)
                try Data("half-written".utf8).write(to: tempDestination)
                throw InjectedExportFailure()
            }
        }

        #expect(try Data(contentsOf: destination) == priorBytes)

        try MaintenanceTools.replaceItem(at: destination, withCopyOf: source)
        #expect(try Data(contentsOf: destination) == Data("{\"fresh\":true}".utf8))
    }

    @Test("Item dumps prune excess and aged files while keeping the newest dump available")
    @MainActor
    func itemDumpWritesAndPrunes() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let logs = root.appending(path: "Logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let keptLog = logs.appending(path: Self.logName)
        try Data("log".utf8).write(to: keptLog)

        // Use a far-future clock so each newly written file's real creation date is older than base - 2 days,
        // ensuring only the protected-dump guard keeps the latest dump alive.
        let base = Date(timeIntervalSince1970: 4_000_000_000)
        let report = ItemEnumerationDump.Report(timestamp: "now", apps: [], discovery: nil, drawnBars: nil)

        let expired = logs.appending(path: "item-dump-1000.json")
        try Data("{}".utf8).write(to: expired)
        let oldDate = base.addingTimeInterval(-5 * 86400)
        try FileManager.default.setAttributes([.creationDate: oldDate, .modificationDate: oldDate], ofItemAtPath: expired.path)

        var written: [URL] = []
        for step in 0 ..< 4 {
            let when = base.addingTimeInterval(Double(step) * 60)
            let url = try #require(ItemEnumerationDump.writeReport(report, in: logs, now: when, retentionDays: 2, maxCount: 2))
            try FileManager.default.setAttributes([.creationDate: when, .modificationDate: when], ofItemAtPath: url.path)
            written.append(url)
        }

        let remaining = try FileManager.default.contentsOfDirectory(at: logs, includingPropertiesForKeys: nil)
            .filter(DiagnosticLogger.isItemDumpFile)
            .map(\.lastPathComponent)
            .sorted()
        #expect(remaining.count == 2)
        #expect(FileManager.default.fileExists(atPath: written[3].path), "latest dump stays available for its callback")
        #expect(!FileManager.default.fileExists(atPath: expired.path))
        #expect(FileManager.default.fileExists(atPath: keptLog.path))
    }

    @Test("Explicit item-list export writes directly to destination without leaving a copy in logs")
    @MainActor
    func explicitExportLeavesNoLogCopy() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appending(path: "Rebrab Items.json")
        try Data("old".utf8).write(to: destination)
        let report = ItemEnumerationDump.Report(timestamp: "2026-12-03T00:00:00Z", apps: [], discovery: nil, drawnBars: nil)

        let logDir = DiagnosticLogger.shared.logDirectory
        let dumpsBefore = Set(
            ((try? FileManager.default.contentsOfDirectory(at: logDir, includingPropertiesForKeys: nil)) ?? [])
                .filter(DiagnosticLogger.isItemDumpFile)
                .map(\.lastPathComponent)
        )

        var receivedDestination: URL?
        try MaintenanceTools.saveItemList(to: destination) { target in
            receivedDestination = target
            try ItemEnumerationDump.writeReport(report, to: target)
        }

        #expect(receivedDestination?.standardizedFileURL == destination.standardizedFileURL, "saveItemList must write straight to destination")
        let decoded = try JSONDecoder().decode(ItemEnumerationDump.Report.self, from: Data(contentsOf: destination))
        #expect(decoded.timestamp == "2026-12-03T00:00:00Z")

        let dumpsAfter = Set(
            ((try? FileManager.default.contentsOfDirectory(at: logDir, includingPropertiesForKeys: nil)) ?? [])
                .filter(DiagnosticLogger.isItemDumpFile)
                .map(\.lastPathComponent)
        )
        #expect(dumpsAfter.subtracting(dumpsBefore).isEmpty, "explicit saveItemList must not create any item-dump-* file in Logs")
    }

    @Test("Launch diagnostic startup prunes old item dumps even when Detailed logging is off")
    @MainActor
    func launchStartupPrunesItemDumpsWhenLoggingIsOff() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let logs = root.appending(path: "Logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)

        let now = Date(timeIntervalSince1970: 4_000_000_000)
        let keptLog = logs.appending(path: "thaw_keep.log")
        try Data("log".utf8).write(to: keptLog)
        let oldDump = logs.appending(path: "item-dump-100.json")
        try Data("{}".utf8).write(to: oldDump)
        let expiredDate = now.addingTimeInterval(-5 * 86400)
        try FileManager.default.setAttributes([.creationDate: expiredDate, .modificationDate: expiredDate], ofItemAtPath: oldDump.path)
        let freshDump = logs.appending(path: "item-dump-200.json")
        try Data("{}".utf8).write(to: freshDump)
        try FileManager.default.setAttributes([.creationDate: now, .modificationDate: now], ofItemAtPath: freshDump.path)

        let suiteName = ScratchDefaults.name("ToolsStartupPrune")
        defer { ScratchDefaults.remove(suiteName) }
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.set(false, forKey: Defaults.Key.enableDiagnosticLogging.rawValue)
        defaults.set(7, forKey: Defaults.Key.diagnosticLogRetentionDays.rawValue)

        var recordedPolicy: DiagnosticLogger.RotationPolicy?
        ToolsSettings.startDiagnosticLogging(
            logDirectory: logs,
            defaults: defaults,
            now: now,
            setRotationPolicy: { recordedPolicy = $0 },
            setLoggingEnabled: { _ in }
        )

        #expect(recordedPolicy?.retentionDays == 7)
        #expect(!FileManager.default.fileExists(atPath: oldDump.path), "launch must prune aged item dumps even when logging is off")
        #expect(FileManager.default.fileExists(atPath: freshDump.path))
        #expect(FileManager.default.fileExists(atPath: keptLog.path))
    }

    @Test("Staging skips symlinked logs or samples folders instead of copying outside files")
    func stagingSkipsSymlinkedFolders() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = root.appending(path: "Outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: outside.appending(path: "secret.txt"))

        let logsLink = root.appending(path: "LogsLink", directoryHint: .isDirectory)
        let samplesLink = root.appending(path: "SamplesLink", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: logsLink, withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: samplesLink, withDestinationURL: outside)

        let staged = try MaintenanceTools.stageDiagnostics(logs: logsLink, samples: samplesLink, in: root.appending(path: "staged"))
        let contents = try FileManager.default.contentsOfDirectory(atPath: staged.path(percentEncoded: false))
        #expect(contents.isEmpty)
    }

    @Test("Staging copies through held descriptors and ignores swapped symlinks, leaf symlinks, hard links, and nested folders")
    func stagingUsesHeldDescriptorsAndSkipsSwappedSymlinksHardLinksAndNestedDirectories() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }

        let logs = root.appending(path: "Logs", directoryHint: .isDirectory)
        let samples = root.appending(path: "Samples", directoryHint: .isDirectory)
        let outside = root.appending(path: "Outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: samples, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

        try Data("good-log".utf8).write(to: logs.appending(path: Self.logName))
        try Data([1, 2, 3]).write(to: samples.appending(path: "crop-1.png"))

        // Distinct outside victim files so st_nlink=2 never masks O_NOFOLLOW or symlink swap checks.
        let swappedSecret = outside.appending(path: Self.nextLog)
        let leafSecret = outside.appending(path: "leaf-secret.log")
        let hardSecret = outside.appending(path: "hard-secret.log")
        let sampleHardSecret = outside.appending(path: "sample-hard-secret.png")
        for file in [swappedSecret, leafSecret, hardSecret, sampleHardSecret] {
            try Data("secret".utf8).write(to: file)
        }

        // Plant leaf symlink, hard link, and nested directory inside Logs and Samples.
        try FileManager.default.createSymbolicLink(at: logs.appending(path: Self.nextLog), withDestinationURL: leafSecret)
        #expect(link(hardSecret.path(percentEncoded: false), logs.appending(path: "thaw_2026-12-15_13-40-12_3.log").path(percentEncoded: false)) == 0)
        let nestedDir = logs.appending(path: "thaw_2026-12-15_13-40-12_4.log", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try Data("nested".utf8).write(to: nestedDir.appending(path: Self.nextLog))
        #expect(link(sampleHardSecret.path(percentEncoded: false), samples.appending(path: "cleaned-2.png").path(percentEncoded: false)) == 0)

        // Swap the Logs pathname for a symlink to Outside right after openConfinedDirectory validates Logs.
        var swapped = false
        let movedAside = root.appending(path: "LogsOriginal", directoryHint: .isDirectory)
        let staged = try MaintenanceTools.stageDiagnostics(
            logs: logs,
            samples: samples,
            in: root.appending(path: "staged"),
            onAfterDirectoryOpen: {
                guard !swapped else { return }
                swapped = true
                try FileManager.default.moveItem(at: logs, to: movedAside)
                try FileManager.default.createSymbolicLink(at: logs, withDestinationURL: outside)
            }
        )

        #expect(swapped)
        let stagedLogs = try FileManager.default.contentsOfDirectory(atPath: staged.appending(path: "Logs").path(percentEncoded: false))
        let stagedSamples = try FileManager.default.contentsOfDirectory(atPath: staged.appending(path: "Capture Samples").path(percentEncoded: false))
        #expect(stagedLogs == [Self.logName], "must copy only the held descriptor's single-link regular file, never swapped/symlink/hardlink/nested entries")
        #expect(stagedSamples == ["crop-1.png"], "must skip hard-linked sample files")
    }

    @Test("Staging tail-truncates oversized logs with a TRUNCATED.txt note instead of failing export")
    func stagingTruncatesOversizedFilesToTailAndRecordsNoteInsteadOfFailing() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let logs = root.appending(path: "Logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)

        let payload = "0123456789abcdefghijklmnopqrstuvwxyzABCD"
        try Data(payload.utf8).write(to: logs.appending(path: Self.logName))

        let staged = try MaintenanceTools.stageDiagnostics(
            logs: logs,
            samples: nil,
            in: root.appending(path: "staged-per-file"),
            maxFileBytes: 16,
            maxTotalBytes: 100
        )
        let stagedBig = try String(contentsOf: staged.appending(path: "Logs/\(Self.logName)"), encoding: .utf8)
        #expect(stagedBig == String(payload.suffix(16)), "oversized log must keep its last N bytes")
        let note = try String(contentsOf: staged.appending(path: "Logs/TRUNCATED.txt"), encoding: .utf8)
        #expect(note.contains(Self.logName) && note.contains("16"))

        // Aggregate cap omits remaining files with a note instead of silently dropping or failing.
        try Data("0123456789012345".utf8).write(to: logs.appending(path: Self.nextLog))
        let stagedAggregate = try MaintenanceTools.stageDiagnostics(
            logs: logs,
            samples: nil,
            in: root.appending(path: "staged-total"),
            maxFileBytes: 16,
            maxTotalBytes: 16
        )
        let aggNote = try String(contentsOf: stagedAggregate.appending(path: "Logs/TRUNCATED.txt"), encoding: .utf8)
        #expect(aggNote.contains(Self.nextLog) && aggNote.contains("omitted"))
    }

    @Test("Staging refuses foreign-owned regular single-link files via the descriptor UID check")
    func stagingRefusesForeignOwnedRegularSingleLinkFiles() throws {
        let root = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let logs = root.appending(path: "Logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try Data("single-link-regular".utf8).write(to: logs.appending(path: Self.logName))

        // Simulate a file owned by another UID by validating against a mismatched expectedOwnerUID
        // while keeping the file regular (`S_IFREG`), non-symlink, and single-link (`st_nlink == 1`).
        let staged = try MaintenanceTools.stageDiagnostics(
            logs: logs,
            samples: nil,
            in: root.appending(path: "staged-foreign"),
            expectedOwnerUID: getuid() &+ 1
        )
        let stagedLogs = try FileManager.default.contentsOfDirectory(
            atPath: staged.appending(path: "Logs").path(percentEncoded: false)
        )
        #expect(stagedLogs.isEmpty, "foreign-owned single-link regular file must be skipped by the UID check")
    }

    @Test("Staging snapshots the growing log and writes its own truncation note without overwriting files")
    func stagingSnapshotsGrowingLogAndProtectsExistingNotes() throws {
        // 1. Exact-case TRUNCATED.txt source file (14 bytes <= maxFileBytes 16) + growing log (> 16 bytes).
        do {
            let root = try Self.scratch()
            defer { try? FileManager.default.removeItem(at: root) }
            let logs = root.appending(path: "Logs", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)

            let growingFile = logs.appending(path: Self.logName)
            // Initial size (8 bytes) is BELOW maxFileBytes (16), then grows past 16 bytes AFTER open/fstat.
            try Data("HEAD0000".utf8).write(to: growingFile)
            let exactSourceContent = "keep-src-note!" // 14 bytes (within the 16-byte per-file cap)
            try Data(exactSourceContent.utf8).write(to: logs.appending(path: "TRUNCATED.txt"))

            let appended = "0123456789ABCDEF-TAIL16BYTES!!"
            let staged = try MaintenanceTools.stageDiagnostics(
                logs: logs,
                samples: nil,
                in: root.appending(path: "staged-growing"),
                maxFileBytes: 16,
                maxTotalBytes: 256,
                onBeforeFileSnapshot: { name in
                    guard name == Self.logName else { return }
                    let handle = try FileHandle(forWritingTo: growingFile)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: Data(appended.utf8))
                }
            )

            let fullPayload = "HEAD0000" + appended
            let expectedTail = String(fullPayload.suffix(16))
            let expectedStart = fullPayload.utf8.count - 16
            let stagedGrowing = try String(contentsOf: staged.appending(path: "Logs/\(Self.logName)"), encoding: .utf8)
            #expect(stagedGrowing == expectedTail, "growing log must keep the tail of the live descriptor snapshot, not head bytes")

            // Leave the unrelated note in place and never archive its contents.
            let preservedSource = try String(contentsOf: logs.appending(path: "TRUNCATED.txt"), encoding: .utf8)
            #expect(preservedSource == exactSourceContent)

            let altNote = try String(contentsOf: staged.appending(path: "Logs/TRUNCATED.txt"), encoding: .utf8)
            #expect(!altNote.contains(exactSourceContent))
            #expect(altNote.contains(Self.logName))
            #expect(altNote.contains("\(expectedStart)..<\(fullPayload.utf8.count)"))
            #expect(altNote.contains("\(fullPayload.utf8.count)-byte snapshot"))
        }

        // Exercise case collisions directly. Only generated logs are copied from the source folder.
        do {
            let dest = try Self.scratch()
            defer { try? FileManager.default.removeItem(at: dest) }
            let existing = dest.appending(path: "truncated.txt")
            try Data("case-src-note!".utf8).write(to: existing)
            try MaintenanceTools.writeExclusiveTruncationNote(Data("note".utf8), in: dest, avoiding: ["truncated.txt"])
            #expect(try String(contentsOf: existing, encoding: .utf8) == "case-src-note!")
            #expect(try String(contentsOf: dest.appending(path: "TRUNCATED-export-note.txt"), encoding: .utf8) == "note")
        }

        // All 65 fixed candidates are occupied. Write a UUID-suffixed note with mode 0600.
        do {
            let stagedLogsDir = try Self.scratch()
            defer { try? FileManager.default.removeItem(at: stagedLogsDir) }
            let fixedCandidates = ["TRUNCATED.txt", "TRUNCATED-export-note.txt"]
                + (2 ... 64).map { "TRUNCATED-export-note-\($0).txt" }
            #expect(fixedCandidates.count == 65)
            for name in fixedCandidates {
                try Data().write(to: stagedLogsDir.appending(path: name))
            }
            try MaintenanceTools.writeExclusiveTruncationNote(Data(Self.logName.utf8), in: stagedLogsDir, avoiding: Set(fixedCandidates))
            let entries = try FileManager.default.contentsOfDirectory(atPath: stagedLogsDir.path(percentEncoded: false))
            let expectedFixed = Set(fixedCandidates)
            let extraNotes = entries.filter { !expectedFixed.contains($0) }
            let uuidNoteName = try #require(extraNotes.count == 1 ? extraNotes.first : nil)
            #expect(uuidNoteName.hasPrefix("TRUNCATED-export-note-") && uuidNoteName.hasSuffix(".txt"))

            let uuidNoteURL = stagedLogsDir.appending(path: uuidNoteName)
            let uuidNoteBody = try String(contentsOf: uuidNoteURL, encoding: .utf8)
            #expect(uuidNoteBody.contains(Self.logName))
            var st = stat()
            let uuidStatRC = lstat(uuidNoteURL.path(percentEncoded: false), &st)
            let uuidMode = st.st_mode & 0o777
            #expect(uuidStatRC == 0)
            #expect(uuidMode == 0o600, "UUID fallback truncation note must keep mode 0600")
            for name in fixedCandidates {
                let data = try Data(contentsOf: stagedLogsDir.appending(path: name))
                #expect(data.isEmpty, "occupied source file \(name) must remain untouched")
            }
        }

        // 4. Direct EEXIST branch: pre-existing TRUNCATED.txt not listed in `avoiding` forces O_EXCL -> EEXIST
        //    and moves cleanly to TRUNCATED-export-note.txt with mode 0600 while preserving the existing file.
        do {
            let root = try Self.scratch()
            defer { try? FileManager.default.removeItem(at: root) }
            let dest = root.appending(path: "dest", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
            try Data("existing-note".utf8).write(to: dest.appending(path: "TRUNCATED.txt"))

            try MaintenanceTools.writeExclusiveTruncationNote(
                Data("export-note-body\n".utf8),
                in: dest,
                avoiding: []
            )
            let untouched = try String(contentsOf: dest.appending(path: "TRUNCATED.txt"), encoding: .utf8)
            #expect(untouched == "existing-note", "O_EXCL EEXIST must preserve pre-existing TRUNCATED.txt")
            let fallbackURL = dest.appending(path: "TRUNCATED-export-note.txt")
            let fallbackBody = try String(contentsOf: fallbackURL, encoding: .utf8)
            #expect(fallbackBody == "export-note-body\n")
            var st = stat()
            let fallbackStatRC = lstat(fallbackURL.path(percentEncoded: false), &st)
            let fallbackMode = st.st_mode & 0o777
            #expect(fallbackStatRC == 0)
            #expect(fallbackMode == 0o600)
        }
    }
}
