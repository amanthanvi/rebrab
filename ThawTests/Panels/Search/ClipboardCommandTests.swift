//
//  ClipboardCommandTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
import Testing
@testable import Thaw

@MainActor
@Suite("Clipboard commands in Quick Search", .serialized, .scratchDefaults)
struct ClipboardCommandTests {
    @MainActor
    private final class Clipboard: ProtectedSearchTests.History, NotchClipboardSearchProvider {
        var edits = [NotchClipboardEdit]()
        var pastes = [NotchPasteTarget]()
        var beforeDismiss: (() -> Void)?
        var canPaste = true

        func isPinned(_ result: NotchSearchResult) -> Bool {
            edits.last == .togglePin
        }

        func edit(_ result: NotchSearchResult, change: NotchClipboardEdit) -> NotchClipboardUpdate? {
            edits.append(change)
            let refreshed = NotchSearchResult(id: UUID().uuidString, title: result.title)
            return NotchClipboardUpdate(results: change == .delete ? [] : [refreshed], selection: refreshed.id)
        }

        func paste(_ stamp: String, into target: NotchPasteTarget, dismiss: @escaping @MainActor () -> Bool) async -> Bool {
            beforeDismiss?()
            guard canPaste, dismiss() else { return false }
            #expect(closed == 1)
            pastes.append(target)
            return true
        }
    }

    private let destination = NotchPasteTarget(pid: 48, launched: .distantPast)

    @Test("Private rows cannot participate in generic fuzzy ranking")
    func noGenericMatches() {
        let row = SearchCommand.notchResult(NotchSearchResult(id: "opaque", title: "Synthetic private text"), scope: "clipboard")
        #expect(SearchCommand.results(matching: SearchQuery("synthetic"), in: [row]).isEmpty)
    }

    @Test("Announcements include the source and format of a clipboard result")
    func announcement() {
        let row = NotchSearchResult(id: "opaque", title: "Fixture", subtitle: "Image · org.example.Writer")
        let command = SearchCommand.notchResult(row, scope: "clipboard")
        let spoken = MenuBarSearchAnnouncement.row(MenuBarSearchResult(command: command, section: nil))
        #expect(spoken.contains("Image") && spoken.contains("org.example.Writer"))
    }

    @Test("Only a fresh second Return can paste", arguments: SearchPresentation.allCases)
    func returnAfterSearch(layout: SearchPresentation) async throws {
        let history = Clipboard()
        let fixture = ProtectedSearchTests.Fixture(history: history, destination: destination)
        let panel = fixture.panel
        panel.presentation = layout
        #expect(try panel.handleKeyDown(panel.testKey(.returnKey)) == nil)
        await fixture.model.notchScopes.searchTask?.value
        #expect(history.queries == [""])
        #expect(history.pastes.isEmpty)
        let row = try #require(fixture.model.selectedResult)
        panel.activate(row)
        #expect(try panel.handleKeyDown(panel.testKey(.returnKey, isARepeat: true)) == nil)
        #expect(fixture.model.notchScopes.pasteTask == nil)
        #expect(try panel.handleKeyDown(panel.testKey(.downArrow)) == nil)
        #expect(fixture.model.selection != row.id)
        panel.pasteClipboardResult(for: row.id)
        #expect(fixture.model.notchScopes.pasteTask == nil)
        #expect(try panel.handleKeyDown(panel.testKey(.keypadEnter)) == nil)
        await fixture.model.notchScopes.pasteTask?.value
        #expect(history.pastes == [destination])
        #expect(history.copies.isEmpty)
        #expect(fixture.model.results.isEmpty)
        #expect(!fixture.world.appState.navigationState.isSearchPresented)
    }

    @Test("Command Return copies without a destination. Return alone cannot paste there")
    func copyOnly() async throws {
        let history = Clipboard()
        let fixture = ProtectedSearchTests.Fixture(history: history)
        await fixture.submit("sample")
        #expect(try fixture.panel.handleKeyDown(fixture.panel.testKey(.returnKey)) == nil)
        #expect(fixture.model.notchScopes.pasteTask == nil)
        #expect(try fixture.panel.handleKeyDown(fixture.panel.testKey(.returnKey, .command)) == nil)
        #expect(history.pastes.isEmpty)
        #expect(history.copies.count == 1)
        #expect(fixture.model.searchText.isEmpty)
    }

    @Test("Editing a result retires old buttons before another key can use them")
    func editSelection() async throws {
        let history = Clipboard()
        let fixture = ProtectedSearchTests.Fixture(history: history)
        await fixture.submit("sample")
        let stale = try #require(fixture.model.selection)
        #expect(try fixture.panel.handleKeyDown(fixture.panel.testKey(.p, .command)) == nil)
        #expect(fixture.model.selection != stale)
        fixture.panel.editClipboardResult(for: stale, change: .delete)
        #expect(history.edits == [.togglePin])
        #expect(try fixture.panel.handleKeyDown(fixture.panel.testKey(.delete, [.command, .shift])) == nil)
        #expect(history.edits == [.togglePin, .delete])
        #expect(fixture.model.results.isEmpty)
        #expect(fixture.model.searchText == "sample")
        #expect(history.queries == ["sample"])
        fixture.panel.close()
    }

    enum Interruption: CaseIterable {
        case escape, lock, replace, edit, switchSelection, revoke, loseKey, close, refusal
    }

    private func interrupt(_ fixture: ProtectedSearchTests.Fixture, with event: Interruption) {
        switch event {
        case .escape: fixture.panel.cancelOperation(nil)
        case .lock: fixture.distributed.post(name: SystemSessionEnd.screenLocked, object: nil)
        case .replace: fixture.model.notchScopes.providers = { [Clipboard()] }
        case .edit: fixture.model.searchText = "new draft"
        case .switchSelection:
            let original = fixture.model.selection
            fixture.model.selection = fixture.model.results.last?.id
            fixture.model.selection = original
        case .revoke: fixture.history.publicationID = UUID()
        case .loseKey: fixture.panel.activationEnvironment.isKeyWindow = { _ in false }
        case .close: fixture.panel.close()
        case .refusal: (fixture.history as? Clipboard)?.canPaste = false
        }
    }

    @Test("A pending paste must still own this exact showing, draft, selection and provider", arguments: Interruption.allCases)
    func interrupted(_ event: Interruption) async throws {
        let history = Clipboard()
        let fixture = ProtectedSearchTests.Fixture(history: history, destination: destination)
        let panel = fixture.panel
        await fixture.submit("sample")
        history.beforeDismiss = { [weak fixture] in
            guard let fixture else { return }
            interrupt(fixture, with: event)
        }
        panel.pasteClipboardResult(for: try #require(fixture.model.selection))
        let task = try #require(fixture.model.notchScopes.pasteTask)
        await task.value
        #expect(history.pastes.isEmpty)
        #expect(history.copies.isEmpty)
        #expect(fixture.model.notchScopes.pasteTask == nil)
        if event == .refusal {
            #expect(fixture.model.notchScopes.actionFailed)
            #expect(fixture.world.appState.navigationState.isSearchPresented)
        }
        panel.close()
    }
}
