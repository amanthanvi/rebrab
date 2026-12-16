//
//  ClipboardSearchTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
@testable import NotchClipboard
import NotchCoreUI
import Testing

@MainActor
@Suite("Protected clipboard search")
struct ClipboardSearchTests {
    private let destination = NotchPasteTarget(pid: 42, launched: .distantPast)

    @Test func exclusionsAvailableBeforeConsent() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let history = harness.open()
        #expect(history.canConfigure)
        history.configure(\.ignoredApps, to: ["com.example.Private"])
        history.requestAccess()
        await history.poll()
        #expect(await ClipboardSearch(history: history).results(for: "").isEmpty)
        #expect(!history.settings.privacy && !history.settings.recording)
        #expect(harness.board.observations.isEmpty)
        #expect(harness.board.state.withLock { $0.requests == 0 && $0.snapshots == 0 })
        history.setUnlocked(false)
        #expect(!history.canConfigure)
        history.stop()
        let reopened = harness.open()
        defer { reopened.stop() }
        #expect(!reopened.available)
        #expect(reopened.settings.ignoredApps == ["com.example.Private"])
        reopened.enable()
        #expect(reopened.settings.ignoredApps == ["com.example.Private"])
        #expect(reopened.available)
    }

    @Test func mediaAndSourceFiltersPreserveOriginalRepresentations() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let (history, _, _) = try await harness.seeded()
        defer { history.stop() }
        history.configure(\.richText, to: true)
        history.configure(\.files, to: true)
        history.configure(\.images, to: true)
        let file = harness.fixture.path.appending(component: "Fixture.txt")
        try Data().write(to: file)
        let rtf = Data(#"{\rtf1 Formatted}"#.utf8)
        let bookmark = try file.bookmarkData()
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 2,
            pixelsHigh: 2,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let image = try #require(bitmap.representation(using: .png, properties: [:]))
        let store = history.store, now = harness.recorder.now, settings = history.settings, permit = history.gate.issue()
        for clip in [Clip.rich("Formatted", rtf), .files([bookmark]), .image(image)] {
            try store.record(clip, app: "org.example.Writer", now: now, settings: settings, permit: permit)
        }
        let photo = try #require(try store.rows(now: now, settings: settings, permit: permit).first { $0.kind == .image })
        try store.edit(photo.id, .recognize("Synthetic scan"), now: now, settings: settings, permit: permit)
        let provider = ClipboardSearch(history: history)
        #expect(await provider.results(for: "").count == 4)
        #expect(await provider.results(for: "kind:text").count == 2)
        #expect(await provider.results(for: "app:fixture kind:image").isEmpty)
        let recognized = try #require(await provider.results(for: "APP:Writer kind:image scan").first)
        #expect(recognized.title == "Synthetic scan")
        #expect(recognized.subtitle?.contains("org.example.Writer") == true)
        #expect(provider.activate(recognized))
        #expect(harness.board.writes.last?.first?["public.png"] != nil)
        let linked = try #require(await provider.results(for: "kind:file fixture.txt").first)
        #expect(provider.activate(linked))
        let data = try #require(harness.board.writes.last?.first?[ClipboardFilter.file])
        let exported = try #require(URL(dataRepresentation: data, relativeTo: nil))
        #expect(exported.resolvingSymlinksInPath() == file.resolvingSymlinksInPath())
        let formatted = try #require(await provider.results(for: "kind:rich").first)
        #expect(provider.activate(formatted))
        #expect(harness.board.writes.last?.first?[ClipboardFilter.rich] == rtf)
        #expect(harness.board.sent == 0)
    }

    @Test func pinUnpinAndDeleteRequireFreshStamps() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let (history, _, _) = try await harness.seeded()
        defer { history.stop() }
        harness.board.copy("Second")
        await history.poll()
        let provider = ClipboardSearch(history: history)
        let initial = try #require(await provider.results(for: "fixture").first)
        let publication = provider.publicationID
        let pinned = try #require(provider.edit(initial, change: .togglePin))
        let selected = try #require(pinned.results.first { $0.id == pinned.selection })
        #expect(pinned.results.count == 1)
        #expect(provider.isPinned(selected))
        #expect(provider.edit(initial, change: .delete) == nil)
        #expect(!provider.activate(initial))
        let unpinned = try #require(provider.edit(selected, change: .togglePin)?.results.first)
        #expect(!provider.isPinned(unpinned))
        #expect(provider.edit(unpinned, change: .delete)?.results.isEmpty == true)
        #expect(provider.publicationID == publication)
        #expect(!provider.activate(unpinned))
        #expect(await provider.results(for: "").map(\.title) == ["Second"])
        #expect(harness.board.writes.isEmpty)
    }

    @Test func pasteOnlyToOriginalProcessConsumesOneStampAndRestores() async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let (history, _, _) = try await harness.seeded()
        defer { history.stop() }
        let provider = ClipboardSearch(history: history)
        let result = try #require(await provider.results(for: "").first)
        history.target = PasteTarget(pid: 42, launched: .distantFuture)
        harness.board.copy("Previous")
        harness.board.expectedTarget = destination
        harness.board.onActivate = { Issue.record("Search cannot reactivate a displaced app.") }
        let pasted = await provider.paste(result.id, into: destination) {
            #expect(harness.board.writes.isEmpty)
            provider.scopeDidClose()
            return true
        }
        #expect(pasted)
        #expect(harness.board.sent == 1)
        #expect(harness.board.value == "Previous")
        #expect(harness.board.writes.count == 2)
        #expect(history.browser.rows.isEmpty)
        #expect(!provider.activate(result))
    }

    enum Refusal: CaseIterable {
        case closed, switchedApp, denied, stale, revoked, superseded, canceled
    }

    @Test(arguments: Refusal.allCases)
    func unsafePasteNeverWrites(_ refusal: Refusal) async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let (history, _, _) = try await harness.seeded()
        defer { history.stop() }
        let provider = ClipboardSearch(history: history)
        let result = try #require(await provider.results(for: "").first)
        switch refusal {
        case .switchedApp: harness.board.expectedTarget = PasteTarget(pid: destination.pid, launched: .distantFuture)
        case .denied: harness.recorder.permissionStatus = { _ in .denied }
        case .stale: history.search(owner: UUID(), query: "")
        case .closed, .revoked, .superseded, .canceled: break
        }
        let pasted = await provider.paste(result.id, into: destination) {
            provider.scopeDidClose()
            switch refusal {
            case .closed: return false
            case .revoked:
                history.setUnlocked(false)
                history.setUnlocked(true)
            case .superseded: harness.board.copy("External")
            case .canceled: harness.board.focused = false
            default: Issue.record("Unsafe paste requested dismissal.")
            }
            return true
        }
        #expect(!pasted)
        #expect(harness.board.sent == 0 && harness.board.writes.isEmpty)
        #expect(!provider.activate(result))
        if [.switchedApp, .denied, .stale].contains(refusal) {
            #expect(harness.board.state.withLock { $0.snapshots } == 0)
        }
    }
}

extension ClipboardSearchTests {
    enum DuringSnapshot: CaseIterable {
        case cancel, stop, lock, revoke, changeOwner, loseFocus, losePermission
    }

    @Test(arguments: DuringSnapshot.allCases)
    func interruptedSnapshotNeverDismissesOrWrites(_ event: DuringSnapshot) async throws {
        let harness = try HistoryHarness()
        defer { harness.clean() }
        let started = AsyncStream<Void>.makeStream()
        let released = AsyncStream<Void>.makeStream()
        harness.board.onSnapshot = {
            started.continuation.yield()
            for await _ in released.stream { break }
        }
        let (history, _, _) = try await harness.seeded()
        defer { history.stop() }
        let provider = ClipboardSearch(history: history)
        let result = try #require(await provider.results(for: "").first)
        let paste = Task {
            defer { started.continuation.finish() }
            return await provider.paste(result.id, into: destination) {
                Issue.record("An interrupted paste must not dismiss Search.")
                return false
            }
        }
        for await _ in started.stream { break }
        switch event {
        case .cancel: paste.cancel()
        case .stop: history.stop()
        case .lock:
            history.setUnlocked(false)
            history.setUnlocked(true)
        case .revoke:
            history.clear(revoke: true)
            history.enable()
        case .changeOwner: history.search(owner: UUID(), query: "")
        case .loseFocus: harness.board.focused = false
        case .losePermission: harness.recorder.permissionStatus = { _ in .denied }
        }
        released.continuation.finish()
        let completed = await paste.value
        #expect(!completed)
        #expect(harness.board.state.withLock { $0.snapshots } == 1)
        #expect(harness.board.writes.isEmpty && harness.board.sent == 0)
        #expect(!provider.activate(result))
    }

    @Test func filterBeforeLimitingAndRejectIdenticalReplacements() throws {
        let owner = UUID()
        let browser = ClipBrowser()
        let rows = (0 ..< 24).map { index in
            ClipRow(clip: .text("Fixture \(index)"), encoded: Data([UInt8(index)]), app: nil, now: .now, settings: .authorized)
        }
        browser.show(owner: owner, rows: rows, query: "", quickSearch: true)
        #expect(browser.publish(owner).count == 20)
        browser.show(owner: owner, rows: rows, query: "23", quickSearch: true)
        let last = try #require(browser.publish(owner).first)
        #expect(last.title == "Fixture 23")
        var replacement = try #require(rows.last)
        let previous = replacement.id
        replacement.revision = UUID()
        // A later copy with the same digest arrived after this deletion.
        browser.update([replacement], after: ClipBrowser.Edit(owner: owner, previous: previous, replacement: nil))
        #expect(browser.publish(owner).isEmpty)
        #expect(browser.consume(last.id, owner: owner) == nil)
    }
}
