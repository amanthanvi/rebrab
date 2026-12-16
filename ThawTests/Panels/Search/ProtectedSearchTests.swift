//
//  ProtectedSearchTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import NotchCoreUI
import Testing
@testable import Thaw

/// No system clipboard, foreground window, registered shortcut or live module.
@MainActor
@Suite("Protected Quick Search", .serialized, .scratchDefaults)
struct ProtectedSearchTests {
    @MainActor
    class History: NotchExplicitSearchProvider {
        let scopeID = "clipboard"
        let scopeTitle = "Clipboard text"
        let actionTitle = "Copy"
        let actionHint = "Copy text"
        var publicationID = UUID()
        var queries = [String]()
        var copies = [String]()
        var closed = 0
        var discarded = 0
        var onSearch: (() -> Void)?

        func results(for query: String) async -> [NotchSearchResult] {
            queries.append(query)
            onSearch?()
            guard query != "missing" else { return [] }
            return ["Sample", "Second"].map { NotchSearchResult(id: UUID().uuidString, title: $0) }
        }

        var canCopy = true

        func activate(_ result: NotchSearchResult) -> Bool {
            guard canCopy else { return false }
            copies.append(result.id)
            return true
        }
        func scopeDidClose() { closed += 1 }
        func discardResults() { discarded += 1 }
    }

    @MainActor
    final class Fixture {
        let world = LayoutEditorWorld()
        let panel = MenuBarSearchPanel(windowNotifications: NotificationCenter())
        let history: History
        let workspace = NotificationCenter()
        let distributed = NotificationCenter()
        var model: MenuBarSearchModel { panel.model }

        init(history: History = History(), destination: NotchPasteTarget? = nil) {
            self.history = history
            world.seat([LayoutEditorWorld.item("Clock")])
            panel.performSetup(
                with: world.appState,
                displayInvalidations: PassthroughSubject<Void, Never>(),
                workspaceNotifications: workspace,
                distributedNotifications: distributed
            )
            panel.model.isAccessibilityTrusted = { true }
            panel.activationEnvironment.announce = { _ in }
            panel.activationEnvironment.presentWindow = { _ in }
            panel.activationEnvironment.isKeyWindow = { _ in true }
            panel.activationEnvironment.frontmostTarget = { destination }
            panel.activationState.beginShowing(pasteTarget: destination)
            panel.model.notchScopes.providers = { [history] in [history] }
            panel.model.commandSource = { [history] in SearchCommand.notchScopeCommands([history]) }
            world.appState.navigationState.isSearchPresented = true
            model.searchText = "clip"
            panel.relistResults()
            panel.enterNotchScope(history.scopeID)
        }

        func repeatedReturn() throws -> NSEvent {
            let first = try panel.testKey(.returnKey)
            return try #require(NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: panel.windowNumber,
                context: nil,
                characters: "",
                charactersIgnoringModifiers: "",
                isARepeat: true,
                keyCode: first.keyCode
            ))
        }

        func submit(_ text: String) async {
            model.searchText = text
            panel.submitNotchSearch()
            await model.notchScopes.searchTask?.value
        }
    }

    @Test("Entering, typing and relisting never search history. Explicit Search also works with an empty field", arguments: SearchPresentation.allCases)
    func explicitOnly(layout: SearchPresentation) async throws {
        let fixture = Fixture()
        let panel = fixture.panel
        panel.presentation = layout
        #expect(panel.showsAResultRow)
        #expect(panel.listCover == .awaitingSearch)
        #expect(fixture.model.searchText.isEmpty)
        fixture.model.searchText = "sample"
        panel.relistResults()
        await fixture.model.notchScopes.searchTask?.value
        #expect(fixture.history.queries.isEmpty)
        #expect(fixture.model.results.isEmpty)
        #expect(panel.listCover == .awaitingSearch)
        #expect(try panel.handleKeyDown(panel.testKey(.returnKey)) == nil)
        await fixture.model.notchScopes.searchTask?.value
        #expect(fixture.history.queries == ["sample"])
        #expect(panel.listCover == nil)
        #expect(fixture.model.results.count == 2)
        await fixture.submit("")
        #expect(fixture.history.queries == ["sample", ""])
        #expect(panel.listCover == nil)
        await fixture.submit("missing")
        #expect(panel.listCover == .noMatches)
        panel.close()
    }

    @Test("Only the named button can copy the selected row of the current publication")
    func copyIsDeliberate() async throws {
        let fixture = Fixture()
        let panel = fixture.panel
        await fixture.submit("sample")
        let first = try #require(fixture.model.selectedResult)
        #expect(try panel.handleKeyDown(panel.testKey(.returnKey)) == nil)
        #expect(try panel.handleKeyDown(panel.testKey(.returnKey, .command)) == nil)
        panel.activate(first)
        #expect(try panel.handleKeyDown(panel.testKey(.downArrow)) == nil)
        let second = try #require(fixture.model.selectedResult)
        #expect(first.id != second.id)
        panel.performExplicitAction(for: first.id)
        #expect(fixture.history.copies.isEmpty)
        #expect(fixture.history.queries == ["sample"])
        panel.performExplicitAction(for: second.id)
        panel.performExplicitAction(for: second.id)
        #expect(fixture.history.copies.count == 1)
        #expect(fixture.history.closed == 1)
        #expect(fixture.model.searchText.isEmpty)
        #expect(fixture.model.results.isEmpty)
        #expect(!fixture.world.appState.navigationState.isSearchPresented)
    }

    @Test("A failed copy leaves the panel open and tells the user to refresh")
    func failedCopy() async throws {
        let fixture = Fixture()
        fixture.history.canCopy = false
        await fixture.submit("sample")
        let selected = try #require(fixture.model.selection)
        fixture.panel.performExplicitAction(for: selected)
        #expect(fixture.model.notchScopes.actionFailed)
        #expect(fixture.history.copies.isEmpty)
        #expect(fixture.world.appState.navigationState.isSearchPresented)
        await fixture.submit("sample")
        #expect(!fixture.model.notchScopes.actionFailed)
        fixture.history.canCopy = true
        fixture.panel.performExplicitAction(for: try #require(fixture.model.selection))
        #expect(fixture.history.copies.count == 1)
        #expect(!fixture.world.appState.navigationState.isSearchPresented)
    }

    @Test("Editing and undoing cannot resurrect a previous result or copy stamp")
    func editsInvalidateImmediately() async throws {
        let fixture = Fixture()
        await fixture.submit("alpha")
        let stale = try #require(fixture.model.selection)
        fixture.model.searchText += " "
        #expect(fixture.model.results.isEmpty)
        #expect(fixture.model.selection == nil)
        #expect(fixture.history.discarded == 1)
        fixture.model.searchText = "alpha"
        fixture.panel.performExplicitAction(for: stale)
        #expect(fixture.history.copies.isEmpty)
        #expect(fixture.history.queries == ["alpha"])
        fixture.panel.close()
    }

    @Test("Closing, session end and changing scope clear the private draft even with Remember enabled", arguments: ["escape", "link", "close", "sleep", "lock", "switch"])
    func privateDraftEnds(reason: String) async {
        Defaults.set(true, forKey: .rememberSearchQuery)
        let fixture = Fixture()
        await fixture.submit("private")
        switch reason {
        case "escape": fixture.panel.cancelOperation(nil)
        case "link": fixture.panel.show(query: "Clock")
        case "sleep": fixture.workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        case "switch": fixture.workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        case "lock": fixture.distributed.post(name: SystemSessionEnd.screenLocked, object: nil)
        default: fixture.panel.close()
        }
        #expect(fixture.model.searchText == (reason == "link" ? "Clock" : ""))
        #expect(fixture.model.notchScope == nil)
        #expect(fixture.model.results.allSatisfy { $0.command == nil })
        #expect(fixture.history.queries == ["private"])
        #expect(fixture.history.closed == 1)
        fixture.panel.close()
    }

    @Test("A revoked result disappears before the next redraw, even after a rapid regrant", arguments: [true, false])
    func publicationReplaced(racingSearch: Bool) async throws {
        let fixture = Fixture()
        if racingSearch {
            fixture.history.onSearch = { [weak history = fixture.history] in history?.publicationID = UUID() }
        }
        await fixture.submit("sample")
        if !racingSearch {
            let selected = try #require(fixture.model.selection)
            let old = try #require(fixture.panel.listInput)
            fixture.history.publicationID = UUID()
            #expect(fixture.panel.currentRow(for: selected) == nil)
            fixture.panel.performExplicitAction(for: selected)
            fixture.panel.updateResults(from: old, to: try #require(fixture.panel.listInput))
        }
        #expect(fixture.history.copies.isEmpty)
        #expect(fixture.history.closed == 1)
        #expect(fixture.model.notchScope == nil)
        #expect(fixture.model.searchText.isEmpty)
        #expect(fixture.model.results.allSatisfy { $0.command == nil })
        fixture.panel.close()
    }

    @Test("A held Return cannot turn scope entry into a history read")
    func repeatedReturn() async throws {
        let fixture = Fixture()
        let repeated = try fixture.repeatedReturn()
        #expect(fixture.panel.handleKeyDown(repeated) == nil)
        await fixture.model.notchScopes.searchTask?.value
        #expect(fixture.history.queries.isEmpty)
        fixture.panel.close()
    }

    @Test("Losing access clears the private query and rows without another keystroke")
    func losesAccessibility() async throws {
        let fixture = Fixture()
        await fixture.submit("private")
        let selection = try #require(fixture.model.selection)
        let before = try #require(fixture.panel.listInput)
        #expect(before.query.isEmpty && before.commands == nil)
        fixture.model.isAccessibilityTrusted = { false }
        #expect(fixture.panel.currentRow(for: selection) == nil)
        fixture.panel.updateResults(from: before, to: try #require(fixture.panel.listInput))
        #expect(fixture.panel.listCover == .needsAccess)
        #expect(fixture.model.searchText.isEmpty)
        #expect(fixture.model.notchScope == nil)
        #expect(fixture.history.closed == 1 && fixture.history.copies.isEmpty)
        fixture.panel.close()
    }

    @Test("A selection is retired while its provider is answering", arguments: [false, true])
    func editDuringSearch(closes: Bool) async {
        let fixture = Fixture()
        fixture.history.onSearch = { [weak fixture] in
            if closes {
                fixture?.panel.close()
            } else {
                fixture?.model.searchText = "new draft"
            }
        }
        await fixture.submit("sample")
        #expect(fixture.model.results.isEmpty && fixture.model.selection == nil)
        #expect(fixture.history.copies.isEmpty)
        #expect(fixture.model.searchText == (closes ? "" : "new draft"))
        #expect(fixture.history.closed == (closes ? 1 : 0))
        fixture.panel.close()
    }
}
