//
//  ClipboardHistoryTests.swift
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

@Suite("Clipboard authorization and effect boundaries")
@MainActor
struct ClipboardHistoryTests {
    @Test func optOutSurvivesRestartAndPermissionLossSkipsCopies() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let history = harness.open()
        let board = harness.board
        await history.poll()
        #expect(board.observations.isEmpty)
        history.enable()
        await history.poll()
        #expect(board.observations == [nil])
        board.copy("First")
        await history.poll()
        harness.recorder.permissionStatus = { _ in .denied }
        board.copy("While refused")
        await history.poll()
        harness.recorder.permissionStatus = { _ in .granted }
        await history.poll()
        #expect(board.observations == [nil, 10, nil])
        history.disable()
        board.copy("Stopped")
        await history.poll()
        history.stop()
        let restarted = harness.open()
        #expect(!restarted.available)
        await restarted.poll()
        #expect(board.observations.count == 3)
        restarted.enable()
        await restarted.poll()
        restarted.search(owner: UUID(), query: "")
        #expect(restarted.browser.rows.map(\.preview) == ["First"])
        restarted.stop()
        #expect(harness.recorder.logs.isEmpty)
    }

    @Test func revokedReadCannotCommitAfterRegrant() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let started = AsyncStream<Void>.makeStream()
        let released = AsyncStream<Void>.makeStream()
        let counter = Mutex(0)
        harness.board.onRead = {
            guard counter.withLock({ $0 += 1; return $0 == 2 }) else { return }
            started.continuation.yield()
            for await _ in released.stream { break }
        }
        let history = harness.open()
        history.enable()
        await history.poll()
        harness.board.copy("Stale")
        let reading = Task { await history.poll() }
        for await _ in started.stream { break }
        let provider = ClipboardSearch(history: history)
        let previous = provider.publicationID
        history.setUnlocked(false)
        history.setUnlocked(true)
        #expect(previous != provider.publicationID)
        released.continuation.yield()
        await reading.value
        await history.poll()
        history.search(owner: UUID(), query: "")
        #expect(history.browser.rows.isEmpty)
        #expect(harness.board.observations == [nil, 10, nil])
        history.stop()
    }

    @Test func singleOwnerAndExactQuickSearchStamps() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let (history, owner, id) = try await harness.seeded()
        let provider = ClipboardSearch(history: history)
        let first = try #require(await provider.results(for: "fixture").first)
        let second = try #require(await provider.results(for: "fixture").first)
        #expect(first.id != second.id)
        history.copy(id, owner: owner)
        #expect(!provider.activate(first))
        #expect(harness.board.writes.isEmpty)
        #expect(provider.activate(second))
        #expect(!provider.activate(second))
        #expect(harness.board.writes.count == 1)
        let unpublished = try #require(await provider.results(for: "").first)
        provider.discardResults()
        #expect(!provider.activate(unpublished))
        let stale = try #require(await provider.results(for: "").first)
        let publication = provider.publicationID
        history.search(owner: owner, query: "")
        #expect(publication != provider.publicationID)
        #expect(!provider.activate(stale))
        provider.scopeDidClose()
        #expect(history.browser.owner == owner)
        history.setUnlocked(false)
        #expect(history.browser.rows.isEmpty)
        #expect(!history.available)
        history.copy(id, owner: owner)
        #expect(harness.board.writes.count == 1)
        history.stop()
    }

    @Test func pasteRestoresExactlyUnlessExternalCopyWins() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let (history, owner, id) = try await harness.seeded()
        let board = harness.board
        board.copy("Before")
        await history.paste(id, owner: owner)
        #expect(board.writes.isEmpty)
        history.target = PasteTarget(pid: 42, launched: .distantPast)
        board.focused = false
        await history.paste(id, owner: owner)
        #expect(board.writes.isEmpty)
        board.focused = true
        await history.paste(id, owner: owner)
        #expect(board.sent == 1)
        #expect(board.writes.count == 2)
        #expect(board.value == "Before")
        board.onWait = { [weak board] in board?.copy("Newer") }
        await history.paste(id, owner: owner)
        #expect(board.sent == 2)
        #expect(board.writes.count == 3)
        #expect(board.value == "Newer")
        history.stop()
    }

    @Test func confirmedClearResumesAtFreshBaselineWhileRevokeStaysOff() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let (history, owner, id) = try await harness.seeded()
        history.edit(id, owner: owner, change: .pin)
        #expect(history.browser.rows.first?.pinned == true)
        history.clear(revoke: false)
        #expect(history.available)
        #expect(history.baseline == nil)
        await history.poll()
        history.search(owner: owner, query: "")
        #expect(history.browser.rows.isEmpty)
        #expect(harness.fixture.keys.keys.withLock { $0[.history] == nil })
        history.clear(revoke: true)
        #expect(!history.available)
        history.stop()
        let restarted = harness.open()
        #expect(!restarted.available)
        restarted.stop()
    }

    @Test func moduleLifecyclePublishesOnlyProtectedActions() throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let history = harness.open()
        let module = ClipboardModule { _ in history }
        try module.start(context: harness.recorder.context)
        #expect(module.settingsView() != nil)
        #expect(module.trayPage != nil)
        #expect(module.searchProviders.isEmpty)
        #expect(module.menuCommands.isEmpty)
        let shortcut = try #require(module.hotkeyActions.first)
        shortcut.perform()
        #expect(harness.recorder.ownPageToggles == 1)
        #expect(!history.available)
        #expect(!history.settings.enabled)
        #expect(module.searchProviders.isEmpty)
        #expect(harness.board.state.withLock { $0.requests } == 0)
        history.enable()
        #expect(module.searchProviders.count == 1)
        #expect(module.menuCommands.count == 1)
        shortcut.perform()
        #expect(harness.recorder.ownPageToggles == 2)
        history.setUnlocked(false)
        shortcut.perform()
        #expect(harness.recorder.ownPageToggles == 2)
        #expect(module.searchProviders.isEmpty)
        module.stop()
        shortcut.perform()
        #expect(harness.recorder.ownPageToggles == 2)
    }
}

extension ClipboardHistoryTests {
    @Test func permissionRequestSkipsCopiesAndStartsWithANewBaseline() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let history = harness.open()
        history.enable()
        await history.poll()
        harness.recorder.permissionStatus = { _ in .notAsked }
        history.requestAccess()
        #expect(history.requesting)
        harness.board.copy("During the request")
        await history.poll()
        for _ in 0 ..< 500 where history.requesting { await Task.yield() }
        #expect(!history.requesting)
        #expect(harness.board.state.withLock { $0.requests } == 1)
        #expect(harness.recorder.permissionRequests == [.pasteboard])
        harness.recorder.permissionStatus = { _ in .granted }
        await history.poll()
        #expect(harness.board.observations == [nil, nil])
        history.search(owner: UUID(), query: "")
        #expect(history.browser.rows.isEmpty)
        history.stop()
    }

    @Test func simulatedRuntimeProcessesChangesAndExpiryWhileEnabledOnly() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let io = harness.board.io
        let history = ClipboardHistory(context: harness.recorder.context, store: harness.fixture.store, io: io, session: { true })
        history.start(live: true)
        history.schedule(previousApp: "ignored")
        #expect(harness.board.observations.isEmpty)
        history.enable()
        for _ in 0 ..< 500 where history.baseline == nil { await Task.yield() }
        #expect(history.baseline == 10)
        harness.board.copy("an example")
        await history.poll(previousApp: "dev.fixture")
        let owner = UUID()
        history.search(owner: owner, query: "")
        #expect(history.browser.rows.count == 1)
        history.browser.refine(owner: owner, query: "kind:image", now: harness.recorder.now)
        #expect(history.browser.rows.isEmpty)
        history.browser.refine(owner: owner, query: "example", now: harness.recorder.now)
        #expect(history.browser.rows.count == 1)
        harness.recorder.now.addTimeInterval(86400)
        await history.poll()
        #expect(history.browser.rows.isEmpty)
        history.stop()
        #expect(history.baseline == nil)
        #expect(!history.available)
    }

    @Test func closedHistoryRecordsOnceAndStillExpiresOnTheNextPoll() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let history = harness.open()
        defer { history.stop() }
        history.enable()
        await history.poll()
        let keys = harness.fixture.keys
        let before = keys.historyRequests.withLock { $0 }
        harness.board.copy("First")
        await history.poll()
        harness.recorder.now.addTimeInterval(60)
        harness.board.copy("Second")
        await history.poll()
        #expect(keys.historyRequests.withLock { $0 } == before + 2)
        #expect(history.browser.rows.isEmpty)

        harness.recorder.now.addTimeInterval(86400 - 60)
        await history.poll()
        #expect(keys.historyRequests.withLock { $0 } == before + 3)
        history.search(owner: UUID(), query: "")
        #expect(history.browser.rows.map(\.preview) == ["Second"])
        harness.board.copy("Third")
        await history.poll()
        #expect(history.browser.rows.map(\.preview) == ["Third", "Second"])
    }

    @Test func recordingReconcilesCopiesWithAnEarlierRetentionPolicy() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let history = harness.open()
        defer { history.stop() }
        history.enable()
        await history.poll()
        let now = harness.recorder.now
        let permit = history.gate.issue()
        var earlier = history.settings
        earlier.retentionHours = 1
        try history.store.record(.text("Earlier"), app: nil, now: now, settings: earlier, permit: permit)
        let row = try #require(try history.store.rows(now: now, settings: earlier, permit: permit).first)
        harness.board.copy("New")
        await history.poll()
        #expect(try history.store.item(row.id, now: now.addingTimeInterval(3600), permit: permit) == .text("Earlier"))
    }

    @Test func pinAndDeleteControlsRequireThePublishedOwnerAndRevision() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let (history, owner, id) = try await harness.seeded()
        history.edit(id, owner: UUID(), change: .delete)
        #expect(history.browser.rows.first?.id == id)
        history.edit(id, owner: owner, change: .pin)
        history.edit(id, owner: owner, change: .delete)
        let pinned = try #require(history.browser.rows.first)
        #expect(pinned.pinned)
        history.edit(pinned.id, owner: owner, change: .delete)
        #expect(history.browser.rows.isEmpty)
        history.stop()
    }
}

extension ClipboardHistoryTests {
    @Test func failedCopiesNeverReportSuccess() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let (history, _, _) = try await harness.seeded()
        defer { history.stop() }
        let provider = ClipboardSearch(history: history)
        let refused = try #require(await provider.results(for: "").first)
        harness.board.refusesWrite = true
        #expect(!provider.activate(refused))
        harness.board.refusesWrite = false
        #expect(!provider.activate(refused))
        let expired = try #require(await provider.results(for: "").first)
        harness.recorder.now.addTimeInterval(86400)
        #expect(!provider.activate(expired))
        #expect(harness.board.writes.isEmpty)
    }

    @Test(arguments: [ClipboardHistory.Pause.stop, .revoke])
    func retryAfterEarlySaveFailureCannotResumeCapture(_ choice: ClipboardHistory.Pause) async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let (history, _, _) = try await harness.seeded()
        let path = harness.fixture.path
        let moved = path.appendingPathExtension("held")
        defer { try? FileManager.default.removeItem(at: moved) }
        // Make directory setup fail before the store can create settings.pending.
        try FileManager.default.moveItem(at: path, to: moved)
        try Data().write(to: path)
        if choice == .stop { history.disable() } else { history.clear(revoke: true) }
        #expect(history.pending == choice)
        #expect(!history.available)
        #expect(history.error != nil)
        #expect(history.settings.privacy)
        #expect(history.settings.recording)
        #expect(!FileManager.default.fileExists(atPath: moved.appending(path: "settings.pending").path))
        try FileManager.default.removeItem(at: path)
        try FileManager.default.moveItem(at: moved, to: path)
        history.stop()
        let reopened = harness.open()
        #expect(reopened.pending == choice)
        #expect(!reopened.available)
        reopened.enable()
        #expect(!reopened.available)
        let before = harness.board.observations
        await reopened.poll()
        // Even a generic retry must first persist the original opt-out.
        reopened.clear(revoke: false)
        #expect(reopened.pending == nil)
        #expect(!reopened.needsClear)
        #expect(!reopened.available)
        reopened.stop()
        let verified = harness.open()
        #expect(!verified.available)
        if choice == .stop {
            #expect(verified.settings.disclosure == 0)
            #expect(!verified.settings.recording)
        } else {
            #expect(!verified.settings.privacy)
        }
        await verified.poll()
        #expect(harness.board.observations == before)
        verified.stop()
    }
}
