//
//  LayoutBackupsSymlinkTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// A backup folder reached through a symlink (a relocated Application Support, a linked home): the lease, the listing
/// and pruning compare one resolved form of each path (PRF-019, A-S4).
@MainActor
@Suite("Layout backups: a folder reached through a symlink", .serialized, .scratchDefaults)
struct LayoutBackupsSymlinkTests {
    @Test("A leased backup survives keep + 1 newer saves into a linked folder, and the listing shows it")
    func leaseHoldsThroughALink() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "backup-link-\(UUID().uuidString)")
        let real = root.appending(path: "real", directoryHint: .isDirectory)
        let link = root.appending(path: "link")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = link.appending(path: "Backups", directoryHint: .isDirectory)
        let writer = LayoutBackups.BackupWriter.shared
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        let first = await writer.save(backup(0, at: start), reason: .beforeProfileApply, in: folder, acquireLease: true)
        let url = try #require(first.result.recoverableURL)
        let lease = try #require(first.lease)
        for index in 1 ... LayoutBackups.keep + 1 {
            _ = await writer.save(backup(index, at: start.addingTimeInterval(TimeInterval(index))), reason: .beforeProfileApply, in: folder)
        }

        let listed = LayoutBackups.list(in: folder)
        #expect(FileManager.default.fileExists(atPath: url.path), "the leased backup wasn't pruned")
        #expect(listed.contains { LayoutBackups.canonical($0.url) == LayoutBackups.canonical(url) })
        #expect(listed.count == LayoutBackups.keep + 1, "the newest keep, and the leased one")
        #expect(await writer.isSpared(url))
        await writer.release(lease)
        #expect(await !writer.isSpared(url))
    }

    /// A backup with an item of its own, so no two are the same layout.
    private func backup(_ index: Int, at created: Date) -> LayoutBackup {
        LayoutBackups.backup(
            itemSectionMap: [:], itemOrder: ["visible": ["com.example.item\(index):Item"]], pinnedHidden: [], pinnedAlwaysHidden: [],
            table: nil, reason: .beforeProfileApply, build: "test", now: created
        )
    }
}
