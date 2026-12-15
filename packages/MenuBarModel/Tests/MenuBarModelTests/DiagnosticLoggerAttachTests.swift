//
//  DiagnosticLoggerAttachTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
@testable import MenuBarModel
import Testing

@Suite("Diagnostic logger confinement")
struct DiagnosticLoggerAttachTests {
    private static func makeTempRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiagnosticLoggerAttachTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test("Attach accepts an existing owned single-link .log file inside the log directory")
    func attachAcceptsExistingOwnedSingleLinkLogFileInLogDirectory() throws {
        let root = try Self.makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let logDir = root.appendingPathComponent("Logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        let logFile = logDir.appendingPathComponent("session.log")
        try Data("host-line\n".utf8).write(to: logFile)

        let logger = DiagnosticLogger(isolatedForTesting: true)
        let attached = logger.attachToLogFile(named: "session.log", in: logDir)
        defer { logger.isEnabled = false }

        #expect(attached)
        #expect(logger.isEnabled)
        #expect(logger.currentLogFile?.lastPathComponent == "session.log")
        let contents = try String(contentsOf: logFile, encoding: .utf8)
        #expect(contents.contains("host-line"))
        #expect(contents.contains("Rebrab Diagnostic Log"))
    }

    @Test("Attach refuses missing files without creating files or directories")
    func attachRefusesMissingFileWithoutCreatingFileOrDirectory() throws {
        let root = try Self.makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let missingDir = root.appendingPathComponent("NeverCreated", isDirectory: true)
        let existingDir = root.appendingPathComponent("Existing", isDirectory: true)
        try FileManager.default.createDirectory(at: existingDir, withIntermediateDirectories: true)

        let logger = DiagnosticLogger(isolatedForTesting: true)
        #expect(!logger.attachToLogFile(named: "new.log", in: missingDir))
        #expect(!FileManager.default.fileExists(atPath: missingDir.path))
        #expect(!logger.isEnabled)

        #expect(!logger.attachToLogFile(named: "missing.log", in: existingDir))
        #expect(!FileManager.default.fileExists(atPath: existingDir.appendingPathComponent("missing.log").path))
        #expect(!logger.isEnabled)
    }

    @Test("Attach refuses paths outside logDirectory, traversals, and non-log files")
    func attachRefusesPathsOutsideLogDirectoryTraversalsAndNonLogFiles() throws {
        let root = try Self.makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let logDir = root.appendingPathComponent("Logs", isDirectory: true)
        let subDir = logDir.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let outside = root.appendingPathComponent("evil.log")
        let nested = subDir.appendingPathComponent("a.log")
        let plist = logDir.appendingPathComponent("grants.plist")
        try Data("outside".utf8).write(to: outside)
        try Data("nested".utf8).write(to: nested)
        try Data("plist".utf8).write(to: plist)

        let logger = DiagnosticLogger(isolatedForTesting: true)
        #expect(!logger.attachToFile(at: outside, in: logDir))
        #expect(!logger.attachToFile(at: nested, in: logDir))
        #expect(!logger.attachToFile(at: plist, in: logDir))
        #expect(!logger.attachToLogFile(named: "../evil.log", in: logDir))
        #expect(!logger.attachToLogFile(named: "sub/a.log", in: logDir))
        #expect(!logger.attachToLogFile(named: "grants.plist", in: logDir))
        #expect(!logger.isEnabled)
        #expect(try String(contentsOf: outside, encoding: .utf8) == "outside")
    }

    @Test("Attach refuses leaf symlinks, symlinked log directory, and hard links without writing")
    func attachRefusesLeafSymlinkDirectorySymlinkAndHardLink() throws {
        let root = try Self.makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let logDir = root.appendingPathComponent("Logs", isDirectory: true)
        let outsideDir = root.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        // Use distinct single-link victims so O_NOFOLLOW (leaf), O_NOFOLLOW (dir), and st_nlink == 1 are tested independently.
        let leafVictim = outsideDir.appendingPathComponent("leaf-victim.log")
        let dirVictim = outsideDir.appendingPathComponent("dir-victim.log")
        let hardVictim = outsideDir.appendingPathComponent("hard-victim.log")
        for victim in [leafVictim, dirVictim, hardVictim] {
            try Data("untouched".utf8).write(to: victim)
        }

        let leafLink = logDir.appendingPathComponent("leaf.log")
        try FileManager.default.createSymbolicLink(at: leafLink, withDestinationURL: leafVictim)

        let hardLink = logDir.appendingPathComponent("hard.log")
        #expect(link(hardVictim.path, hardLink.path) == 0)

        let dirSymlink = root.appendingPathComponent("SymlinkLogs", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: dirSymlink, withDestinationURL: outsideDir)

        let logger = DiagnosticLogger(isolatedForTesting: true)
        #expect(!logger.attachToLogFile(named: "leaf.log", in: logDir))
        #expect(!logger.attachToLogFile(named: "hard.log", in: logDir))
        #expect(!logger.attachToLogFile(named: "dir-victim.log", in: dirSymlink))
        #expect(!logger.isEnabled)
        for victim in [leafVictim, dirVictim, hardVictim] {
            #expect(try String(contentsOf: victim, encoding: .utf8) == "untouched")
        }
    }

    @Test("Attach refuses directories and FIFOs named *.log without blocking")
    func attachRefusesDirectoryAndFIFO() throws {
        let root = try Self.makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let logDir = root.appendingPathComponent("Logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        let dirAsLog = logDir.appendingPathComponent("folder.log", isDirectory: true)
        try FileManager.default.createDirectory(at: dirAsLog, withIntermediateDirectories: true)
        let fifo = logDir.appendingPathComponent("pipe.log")
        #expect(mkfifo(fifo.path, 0o600) == 0)

        let logger = DiagnosticLogger(isolatedForTesting: true)
        #expect(!logger.attachToLogFile(named: "folder.log", in: logDir))
        #expect(!logger.attachToLogFile(named: "pipe.log", in: logDir))
        #expect(!logger.isEnabled)
    }

    @Test("Host fresh-mint uses O_CREAT | O_EXCL | O_NOFOLLOW across regular and symlink collisions")
    func hostFreshMintUsesExclusiveCreateAcrossNameCollision() throws {
        let root = try Self.makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let logDir = root.appendingPathComponent("Logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)

        let existingRegular = logDir.appendingPathComponent("thaw_fixed.log")
        try Data("preexisting".utf8).write(to: existingRegular)
        let victim = root.appendingPathComponent("victim.txt")
        try Data("keep".utf8).write(to: victim)
        let collidingSymlink = logDir.appendingPathComponent("thaw_fixed_2.log")
        try FileManager.default.createSymbolicLink(at: collidingSymlink, withDestinationURL: victim)

        let logger = DiagnosticLogger(isolatedForTesting: true)
        let minted = try #require(logger.openFreshLogFile(in: logDir, baseName: "thaw_fixed"))
        defer { logger.isEnabled = false }

        #expect(minted.lastPathComponent == "thaw_fixed_3.log")
        #expect(try String(contentsOf: existingRegular, encoding: .utf8) == "preexisting")
        #expect(try String(contentsOf: victim, encoding: .utf8) == "keep")
    }

    @Test("Attach returns false after rotation deletes file without recreating it")
    func attachRotationMissAndSettingsLogOff() throws {
        let root = try Self.makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let logDir = root.appendingPathComponent("Logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        let rotated = logDir.appendingPathComponent("rotated.log")
        try Data("old".utf8).write(to: rotated)
        try FileManager.default.removeItem(at: rotated)

        let logger = DiagnosticLogger(isolatedForTesting: true)
        #expect(!logger.attachToLogFile(named: "rotated.log", in: logDir))
        #expect(!FileManager.default.fileExists(atPath: rotated.path))
        #expect(!logger.isEnabled)
    }

    @Test("Metadata ownership check rejects a foreign-owner regular single-link file while accepting the current UID")
    func metadataOwnershipCheckRejectsForeignOwnerStatFixture() {
        var owned = stat()
        owned.st_mode = S_IFREG | 0o600
        owned.st_uid = getuid()
        owned.st_nlink = 1
        #expect(DiagnosticLogger.isOwnedSingleLinkRegularFile(owned))

        var foreignOwner = owned
        foreignOwner.st_uid = getuid() &+ 1
        #expect(!DiagnosticLogger.isOwnedSingleLinkRegularFile(foreignOwner), "foreign UID must be refused even when regular and single-link")

        var hardLinked = owned
        hardLinked.st_nlink = 2
        #expect(!DiagnosticLogger.isOwnedSingleLinkRegularFile(hardLinked), "hard-linked file must be refused even when owned by current UID")
    }
}
