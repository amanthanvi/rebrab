//
//  ClipboardRecoveryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchClipboard
import NotchCoreUI
import NotchModuleTestSupport
import Synchronization
import Testing

@MainActor
@Suite("Clipboard interruption and privacy recovery")
struct ClipboardRecoveryTests {
    enum DuringPaste: CaseIterable, Sendable {
        case disable, clear, revoke, policy, quit, restart
    }

    @Test(arguments: DuringPaste.allCases, [false, true])
    func immediateCleanupAcrossLifecycle(_ transition: DuringPaste, newerCopy: Bool) async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let (history, owner, id) = try await harness.seeded()
        let board = harness.board
        history.target = PasteTarget(pid: 42, launched: .distantPast)
        board.copy("Earlier")
        board.onWait = { [weak board, weak history] in
            guard let board, let history else { return }
            #expect(board.value == "Fixture text")
            if newerCopy { board.copy("Later") }
            switch transition {
            case .disable: history.disable()
            case .clear: history.clear(revoke: false)
            case .revoke: history.clear(revoke: true)
            case .policy: history.configure(\.itemLimit, to: 20)
            case .quit:
                harness.recorder.permissionStatus = { _ in .unknown }
                history.stop()
            case .restart:
                history.stop()
                history.start(live: false)
            }
            // The host may quit now. No async callback is guaranteed to run.
            #expect(board.value == (newerCopy ? "Later" : "Earlier"))
        }
        await history.paste(id, owner: owner)
        board.onWait = {}
        #expect(board.writes.count == (newerCopy ? 1 : 2))
        #expect(history.baseline == nil)
        history.stop()
    }

    @Test(arguments: [false, true])
    func failedPrivacyEditBlocksRecordingUntilConfirmed(_ exclude: Bool) async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let history = harness.open()
        history.enable()
        history.configure(\.images, to: true)
        let path = harness.fixture.path
        let moved = path.appendingPathExtension("held")
        defer { try? FileManager.default.removeItem(at: moved) }
        try FileManager.default.moveItem(at: path, to: moved)
        try Data().write(to: path)
        if exclude {
            history.configure(\.ignoredApps, to: ["org.example.private"])
        } else {
            history.configure(\.images, to: false)
        }
        #expect(!history.available)
        #expect(history.error != nil)
        #expect(!FileManager.default.fileExists(atPath: moved.appending(path: "settings.pending").path))
        try FileManager.default.removeItem(at: path)
        try FileManager.default.moveItem(at: moved, to: path)
        history.setUnlocked(false)
        history.setUnlocked(true)
        #expect(!history.available)
        history.stop()
        let reopened = harness.open()
        #expect(!reopened.available)
        reopened.enable()
        await reopened.poll()
        #expect(harness.board.observations.isEmpty)
        reopened.disable()
        #expect(!reopened.available)
        #expect(reopened.pending == nil)
        reopened.stop()
        let verified = harness.open()
        #expect(!verified.available)
        verified.stop()
    }
}

extension ClipboardRecoveryTests {
    @Test func mappingIsSpecificToTheCommandLayer() throws {
        let dvorak: [UInt16: UniChar] = [9: 0x6B, 47: 0x76]
        #expect(PasteShortcut.resolve { dvorak[$0] } == 47)
        let commandQWERTY: [UInt16: UniChar] = [9: 0x56, 47: 0x2E]
        #expect(PasteShortcut.resolve { commandQWERTY[$0] } == 9)
        #expect(PasteShortcut.resolve { _ in nil } == nil)
        #expect(PasteShortcut.resolve { $0 == 9 || $0 == 47 ? 0x76 : nil } == nil)
    }

    @Test func noPasteShortcutMeansNoClipboardReadOrWrite() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let (history, owner, id) = try await harness.seeded()
        defer { history.stop() }
        history.target = PasteTarget(pid: 42, launched: .distantPast)
        let board = harness.board
        board.postGranted = false
        await history.paste(id, owner: owner)
        #expect(board.state.withLock { $0.snapshots } == 0)
        #expect(board.writeAttempts == 0)
        board.postGranted = true
        board.key = nil
        await history.paste(id, owner: owner)
        #expect(board.state.withLock { $0.snapshots } == 0)
        #expect(board.writes.isEmpty)
        board.key = 9
        board.onActivate = { [weak board] in board?.key = nil }
        await history.paste(id, owner: owner)
        #expect(board.sent == 0)
        #expect(board.writes.isEmpty)
        board.key = 9
        board.onActivate = { [weak board] in board?.key = 47 }
        await history.paste(id, owner: owner)
        #expect(board.sentKey == 47)
        #expect(board.writes.first?.first?["org.nspasteboard.TransientType"] != nil)
        #expect(board.writes.last?.first?["org.nspasteboard.TransientType"] == nil)
    }

    @Test func failedTemporaryWriteOrDeliveryRestoresImmediately() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let (history, owner, id) = try await harness.seeded()
        defer { history.stop() }
        history.target = PasteTarget(pid: 42, launched: .distantPast)
        let board = harness.board
        board.copy("Earlier")
        board.onWait = { Issue.record("A failed send must restore without waiting.") }
        board.clearInstead = true
        await history.paste(id, owner: owner)
        #expect(board.value == "Earlier")
        #expect(board.sent == 0)
        #expect(history.pendingRestore == nil)
        board.canSend = false
        await history.paste(id, owner: owner)
        #expect(board.value == "Earlier")
        #expect(history.pendingRestore == nil)
        #expect(history.error != nil)
    }

    @Test func lockConsumesRestoreAuthorityWithoutAccessOrReplay() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let (history, owner, id) = try await harness.seeded()
        history.target = PasteTarget(pid: 42, launched: .distantPast)
        harness.board.onWait = { [weak history] in
            history?.setUnlocked(false)
            #expect(history?.pendingRestore == nil)
            history?.setUnlocked(true)
        }
        await history.paste(id, owner: owner)
        history.stop()
        #expect(harness.board.writes.count == 1)
        #expect(harness.board.writeAttempts == 1)
        #expect(history.restoreWarning)
    }

    @Test func unreadableSettingsCannotBeOverwrittenByEnable() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let history = harness.open()
        history.enable()
        history.configure(\.ignoredApps, to: ["com.example.Excluded"])
        history.stop()
        let file = harness.fixture.path.appending(path: "settings.bin")
        let original = try Data(contentsOf: file)
        var damaged = original
        damaged[0] ^= 1
        try damaged.write(to: file)
        let reopened = harness.open()
        #expect(!reopened.settingsLoaded)
        reopened.enable()
        reopened.configure(\.images, to: true)
        await reopened.poll()
        #expect(harness.board.observations.isEmpty)
        #expect(try Data(contentsOf: file) == damaged)
        try original.write(to: file)
        reopened.setUnlocked(true)
        #expect(reopened.settings.ignoredApps == ["com.example.Excluded"])
        reopened.stop()
    }

    @Test func authenticatedRevokeWithoutPurgeMarkerFinishesBeforeEnable() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let (history, _, _) = try await harness.seeded()
        var settings = history.settings
        history.stop()
        settings.privacy = false
        let fixture = harness.fixture
        try fixture.store.save(settings, permit: fixture.gate.issue())
        #expect(FileManager.default.fileExists(atPath: fixture.path.appending(path: "history.sqlite").path))
        #expect(!FileManager.default.fileExists(atPath: fixture.path.appending(path: "clear.pending").path))
        let reopened = harness.open()
        #expect(!reopened.available)
        #expect(!FileManager.default.fileExists(atPath: fixture.path.appending(path: "history.sqlite").path))
        #expect(fixture.keys.keys.withLock { $0[.history] == nil })
        reopened.enable()
        reopened.search(owner: UUID(), query: "")
        #expect(reopened.browser.rows.isEmpty)
        reopened.stop()
    }

    @Test func purgeFailureKeepsTheRevocationPendingUntilDeletion() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let (history, _, _) = try await harness.seeded()
        harness.fixture.keys.refuses.withLock { $0 = true }
        history.clear(revoke: true)
        #expect(history.pending == .revoke)
        #expect(history.needsClear)
        #expect(!history.settings.privacy)
        history.stop()
        let reopened = harness.open()
        reopened.enable()
        #expect(!reopened.available)
        harness.fixture.keys.refuses.withLock { $0 = false }
        reopened.setUnlocked(true)
        #expect(!reopened.available)
        reopened.clear(revoke: false)
        #expect(reopened.pending == nil)
        reopened.enable()
        reopened.search(owner: UUID(), query: "")
        #expect(reopened.browser.rows.isEmpty)
        reopened.stop()
    }
}

extension ClipboardRecoveryTests {
    @Test func unavailableRestoreDropsDataAndWarnsWithoutReplaying() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let (history, owner, id) = try await harness.seeded()
        history.target = PasteTarget(pid: 42, launched: .distantPast)
        let board = harness.board
        board.copy("Earlier")
        board.onWait = { [weak board] in board?.refusesWrite = true }
        await history.paste(id, owner: owner)
        #expect(history.restoreWarning)
        #expect(history.pendingRestore == nil)
        board.refusesWrite = false
        board.copy("Later")
        history.stop()
        #expect(board.value == "Later")
    }
}

extension ClipboardRecoveryTests {
    @Test func retiredDelayCannotConsumeANewerPasteReceipt() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let (history, owner, id) = try await harness.seeded()
        defer { history.stop() }
        let board = harness.board
        history.target = PasteTarget(pid: 42, launched: .distantPast)
        board.copy("Original")
        let first = AsyncStream<Void>.makeStream()
        let second = AsyncStream<Void>.makeStream()
        let waiting = AsyncStream<Int>.makeStream()
        var delays = waiting.stream.makeAsyncIterator()
        board.onWait = { [weak board] in
            let position = board?.sent ?? 0
            waiting.continuation.yield(position)
            for await _ in position == 1 ? first.stream : second.stream { break }
        }
        let earlier = Task { await history.paste(id, owner: owner) }
        #expect(await delays.next() == 1)
        history.configure(\.itemLimit, to: 20)
        #expect(board.value == "Original")
        history.search(owner: owner, query: "")
        board.copy("Next")
        let later = Task { await history.paste(id, owner: owner) }
        #expect(await delays.next() == 2)
        first.continuation.yield()
        await earlier.value
        #expect(history.isPasting)
        #expect(board.value == "Fixture text")
        second.continuation.yield()
        await later.value
        #expect(!history.isPasting)
        #expect(board.value == "Next")
    }
}
