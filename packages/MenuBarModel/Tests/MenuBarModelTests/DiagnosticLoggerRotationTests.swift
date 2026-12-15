//
//  DiagnosticLoggerRotationTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
@testable import MenuBarModel
import Testing

@Suite("Diagnostic log rotation")
struct DiagnosticLoggerRotationTests {
    private typealias Policy = DiagnosticLogger.RotationPolicy

    @Test("A stored value out of range can't delete every log or overflow")
    func sanitizing() {
        let wild = Policy(maxFileSizeBytes: .max, rotationInterval: .infinity, retentionDays: -5, maxFileCount: 0).sanitized()
        #expect(wild.retentionDays == 1)
        #expect(wild.maxFileCount == 1)
        #expect(wild.maxFileSizeBytes == Policy.maxSizeBytes)
        #expect(wild.rotationInterval == 0)
        #expect(Policy(rotationInterval: -1).sanitized().rotationInterval == 0)
        #expect(Policy(retentionDays: 30).sanitized().retentionDays == 30)
    }

    @Test("A file rotates once it reaches the size or the age, and never when both are off")
    func rotating() {
        let size = Policy(maxFileSizeBytes: 100)
        #expect(!DiagnosticLogger.shouldRotate(policy: size, fileSize: 99, openFor: 1e9))
        #expect(DiagnosticLogger.shouldRotate(policy: size, fileSize: 100, openFor: 0))
        let hourly = Policy(rotationInterval: 3600)
        #expect(!DiagnosticLogger.shouldRotate(policy: hourly, fileSize: .max, openFor: 3599))
        #expect(DiagnosticLogger.shouldRotate(policy: hourly, fileSize: 0, openFor: 3600))
        #expect(!DiagnosticLogger.shouldRotate(policy: Policy(), fileSize: .max, openFor: 1e9))
    }

    @Test("The size is read from disk only at the limit or every check interval, never without a limit")
    func countingSize() {
        typealias Count = DiagnosticLogger.FileSizeCount
        var count = Count(bytes: 10)
        #expect(count.adding(5, limit: 0) == (15, false))
        #expect(count.adding(Count.checkInterval, limit: 0).needsCheck == false)

        count = Count(bytes: 10)
        #expect(count.adding(5, limit: 1000) == (15, false))
        #expect(count.adding(985, limit: 1000) == (1000, true))

        count = Count()
        #expect(count.adding(Count.checkInterval - 1, limit: .max).needsCheck == false)
        #expect(count.adding(1, limit: .max).needsCheck)
    }

    @Test("Pruning drops files past the retention or the count, never the open one")
    func pruning() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func file(_ name: String, daysAgo: Double) -> (url: URL, created: Date) {
            (URL(fileURLWithPath: "/logs/\(name).log"), now.addingTimeInterval(-daysAgo * 86400))
        }
        let files = [file("a", daysAgo: 0.1), file("b", daysAgo: 1), file("c", daysAgo: 3), file("open", daysAgo: 9)]
        let open = URL(fileURLWithPath: "/logs/open.log")

        let byAge = DiagnosticLogger.filesToPrune(files, retentionDays: 2, maxCount: 50, now: now, protected: [open])
        #expect(byAge.map(\.lastPathComponent) == ["c.log"])

        let byCount = DiagnosticLogger.filesToPrune(files, retentionDays: 30, maxCount: 2, now: now, protected: [open])
        #expect(byCount.map(\.lastPathComponent) == ["b.log", "c.log"], "the open file counts against the cap")
    }

    @Test("Two files in one second get distinct names")
    func uniqueNames() {
        let dir = URL(fileURLWithPath: "/logs")
        var taken: Set = ["/logs/thaw_x.log"]
        let second = DiagnosticLogger.uniqueLogFileURL(in: dir, baseName: "thaw_x") { taken.contains($0.path) }
        #expect(second.lastPathComponent == "thaw_x_2.log")
        taken.insert(second.path)
        #expect(DiagnosticLogger.uniqueLogFileURL(in: dir, baseName: "thaw_x") { taken.contains($0.path) }.lastPathComponent == "thaw_x_3.log")
    }

    @Test("Error codes include only domain and numeric code, never paths or descriptions")
    func errorCodeOmitsDescription() {
        let error = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileWriteOutOfSpaceError,
            userInfo: [
                NSLocalizedDescriptionKey: "Could not write /Users/secret/private.json",
                NSFilePathErrorKey: "/Users/secret/private.json",
            ]
        )
        let code = DiagnosticLogger.errorCode(error)
        #expect(code == "\(NSCocoaErrorDomain)#\(NSFileWriteOutOfSpaceError)")
        #expect(!code.contains("secret"))
        #expect(!code.contains("private.json"))
    }

    @Test("Item dump matching, naming and pruning keep the protected dump and leave logs untouched")
    func itemDumpRetention() throws {
        #expect(DiagnosticLogger.isItemDumpFile(URL(fileURLWithPath: "/logs/item-dump-123.json")))
        #expect(DiagnosticLogger.isItemDumpFile(URL(fileURLWithPath: "/logs/item-dump-123-2.json")))
        #expect(!DiagnosticLogger.isItemDumpFile(URL(fileURLWithPath: "/logs/thaw_2026-12-03.log")))
        #expect(!DiagnosticLogger.isItemDumpFile(URL(fileURLWithPath: "/logs/other.json")))

        let dir = URL(fileURLWithPath: "/logs")
        var taken: Set = ["/logs/item-dump-100.json"]
        let next = DiagnosticLogger.uniqueItemDumpURL(in: dir, timestamp: 100) { taken.contains($0.path) }
        #expect(next.lastPathComponent == "item-dump-100-2.json")
        #expect(DiagnosticLogger.isItemDumpFile(next))
        taken.insert(next.path)
        #expect(DiagnosticLogger.uniqueItemDumpURL(in: dir, timestamp: 100) { taken.contains($0.path) }.lastPathComponent == "item-dump-100-3.json")

        let now = Date(timeIntervalSince1970: 2_000_000)
        func entry(_ name: String, daysAgo: Double) -> (url: URL, created: Date) {
            (URL(fileURLWithPath: "/logs/\(name)"), now.addingTimeInterval(-daysAgo * 86400))
        }
        let latest = URL(fileURLWithPath: "/logs/item-dump-latest.json")
        let entries = [
            entry("thaw_1.log", daysAgo: 10),
            entry("item-dump-latest.json", daysAgo: 0.01),
            entry("item-dump-2.json", daysAgo: 0.5),
            entry("item-dump-3.json", daysAgo: 1.0),
            entry("item-dump-old.json", daysAgo: 4.0),
        ]
        let prunedByAge = DiagnosticLogger.itemDumpsToPrune(entries, retentionDays: 2, maxCount: 5, now: now, protected: [latest])
        #expect(prunedByAge.map(\.lastPathComponent) == ["item-dump-old.json"])

        let prunedByCount = DiagnosticLogger.itemDumpsToPrune(entries, retentionDays: 30, maxCount: 2, now: now, protected: [latest])
        #expect(prunedByCount.map(\.lastPathComponent) == ["item-dump-3.json", "item-dump-old.json"])
    }

    @Test("On-disk item dump pruning removes stale and excess dumps while preserving logs and a protected oldest dump")
    func pruneItemDumpsOnDisk() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiagnosticLoggerRotationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func create(_ name: String, daysAgo: Double) throws -> URL {
            let url = scratch.appendingPathComponent(name)
            try Data("{}".utf8).write(to: url)
            let created = now.addingTimeInterval(-daysAgo * 86400)
            try FileManager.default.setAttributes([.creationDate: created, .modificationDate: created], ofItemAtPath: url.path)
            return url
        }

        let logFile = try create("thaw_keep.log", daysAgo: 30)
        // Protected dump is BOTH oldest (past retentionDays=2) AND over count (maxCount=2 with 3 newer dumps).
        let protectedOldest = try create("item-dump-0-protected.json", daysAgo: 10.0)
        let newest = try create("item-dump-5.json", daysAgo: 0.01)
        let excess1 = try create("item-dump-4.json", daysAgo: 0.2)
        let excess2 = try create("item-dump-3.json", daysAgo: 0.5)
        let expired = try create("item-dump-1.json", daysAgo: 5.0)

        let removed = DiagnosticLogger.pruneItemDumps(in: scratch, retentionDays: 2, maxCount: 2, now: now, protected: [protectedOldest])
        #expect(removed == 3)
        #expect(FileManager.default.fileExists(atPath: logFile.path))
        #expect(FileManager.default.fileExists(atPath: protectedOldest.path), "protected dump must survive even when oldest and past count")
        #expect(FileManager.default.fileExists(atPath: newest.path), "protected dump counts toward maxCount=2 leaving 1 slot")
        #expect(!FileManager.default.fileExists(atPath: excess1.path))
        #expect(!FileManager.default.fileExists(atPath: excess2.path))
        #expect(!FileManager.default.fileExists(atPath: expired.path))
    }

    @Test("Log rotation pruning also prunes stale and excess item dumps in the log directory")
    func pruneOldLogFilesAlsoPrunesItemDumps() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiagnosticLoggerRotationTests-Prune-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let now = Date()
        func create(_ name: String, daysAgo: Double) throws -> URL {
            let url = scratch.appendingPathComponent(name)
            try Data("{}".utf8).write(to: url)
            let created = now.addingTimeInterval(-daysAgo * 86400)
            try FileManager.default.setAttributes([.creationDate: created, .modificationDate: created], ofItemAtPath: url.path)
            return url
        }

        let oldLog = try create("thaw_2026-01-01_00-00-00.log", daysAgo: 10)
        let freshLog = try create("thaw_2026-01-10_00-00-00_2.log", daysAgo: 0.1)
        let personal = try create("other.log", daysAgo: 10)
        let folder = scratch.appendingPathComponent("thaw_2026-01-01_00-00-01.log", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.creationDate: now.addingTimeInterval(-10 * 86400)], ofItemAtPath: folder.path)
        let expiredDump = try create("item-dump-old.json", daysAgo: 5)
        var recentDumps: [URL] = []
        for idx in 1 ... 6 {
            recentDumps.append(try create("item-dump-recent-\(idx).json", daysAgo: Double(idx) * 0.05))
        }

        let logger = DiagnosticLogger(forTestingLogDirectory: scratch)
        logger.setRotationPolicy(Policy(retentionDays: 5, maxFileCount: 50))
        logger.pruneOldLogFiles(in: scratch)
        logger.writeQueue.sync {}

        #expect(!FileManager.default.fileExists(atPath: oldLog.path))
        #expect(FileManager.default.fileExists(atPath: freshLog.path))
        #expect(FileManager.default.fileExists(atPath: personal.path))
        #expect(FileManager.default.fileExists(atPath: folder.path))
        // Directory enumeration can resolve /var to /private/var on macOS.
        #expect(logger.latestLogFile?.standardizedFileURL == freshLog.standardizedFileURL)
        #expect(!FileManager.default.fileExists(atPath: expiredDump.path), "log rotation pruning must remove expired item dumps")
        let remainingDumps = try FileManager.default.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil)
            .filter(DiagnosticLogger.isItemDumpFile)
        #expect(remainingDumps.count == DiagnosticLogger.itemDumpMaxCount, "log rotation pruning must cap item dumps at \(DiagnosticLogger.itemDumpMaxCount)")
        #expect(!FileManager.default.fileExists(atPath: recentDumps[5].path))
    }
}
