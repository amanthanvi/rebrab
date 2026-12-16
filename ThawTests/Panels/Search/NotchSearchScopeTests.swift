//
//  NotchSearchScopeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import MenuBarModel
import NotchCoreUI
import Testing
@testable import Thaw

/// A notch module's search scope in Quick Search: entered from its row, searched apart from the
/// menu bar, and closed once however it is left (ADR 0016 §3a and §7).
@MainActor
@Suite("Notch search scopes", .serialized, .scratchDefaults)
struct NotchSearchScopeTests {
    private typealias World = LayoutEditorWorld

    /// A provider that records what it is asked. With holdsSearches on, each search waits until
    /// the test releases it, so a newer query can overtake it.
    @MainActor
    private final class FakeProvider: NotchSearchProvider {
        let scopeID: String
        let scopeTitle: String
        let catalog: [NotchSearchResult]
        var holdsSearches = false
        private(set) var queries = [String]()
        private(set) var activated = [NotchSearchResult]()
        private(set) var closeCount = 0
        private var held = [(query: String, resume: CheckedContinuation<Void, Never>)]()

        init(_ scopeID: String, title: String, catalog: [String]) {
            self.scopeID = scopeID
            scopeTitle = title
            self.catalog = catalog.map { NotchSearchResult(id: "\(scopeID).\($0)", title: $0, subtitle: title) }
        }

        var heldCount: Int {
            held.count
        }

        func results(for query: String) async -> [NotchSearchResult] {
            queries.append(query)
            if holdsSearches {
                await withCheckedContinuation { held.append((query, $0)) }
            }
            return catalog.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
        }

        /// Lets the held search for query return.
        func release(_ query: String) {
            guard let index = held.firstIndex(where: { $0.query == query }) else { return }
            held.remove(at: index).resume.resume()
        }

        func activate(_ result: NotchSearchResult) -> Bool {
            activated.append(result)
            return true
        }

        func scopeDidClose() {
            closeCount += 1
        }
    }

    /// A panel that was never shown, with one menu bar item seated and Accessibility taken as
    /// granted, so its command rows can run.
    @MainActor
    private struct Setup {
        let world = World()
        let panel = MenuBarSearchPanel()
        let clipboard = FakeProvider("clipboard", title: "Clipboard", catalog: ["Alpha note", "Beta link", "Gamma"])
        let files = FakeProvider("files", title: "Files", catalog: ["Alpha file"])
        let running = Running([])

        /// The providers the running modules offer now; a test empties it to stop a module.
        @MainActor
        final class Running {
            var providers: [any NotchSearchProvider]
            init(_ providers: [any NotchSearchProvider]) {
                self.providers = providers
            }
        }

        var model: MenuBarSearchModel {
            panel.model
        }

        init() {
            running.providers = [clipboard, files]
            world.seat([World.item("Alpha Clock")])
            panel.performSetup(with: world.appState, displayInvalidations: PassthroughSubject<Void, Never>())
            panel.model.isAccessibilityTrusted = { true }
            let running = running
            panel.model.notchScopes.providers = { running.providers }
            panel.model.commandSource = { SearchCommand.notchScopeCommands(running.providers) + SearchCommand.actionCommands }
            world.appState.navigationState.isSearchPresented = true
            panel.relistResults()
        }

        /// The row that enters the scope with the ID, found by typing its name as a user would.
        func scopeRow(_ scopeID: String, typing query: String) throws -> SearchCommand {
            model.searchText = query
            panel.relistResults()
            return try #require(model.results.compactMap(\.command).first { $0.kind == .notchScope(scopeID) })
        }

        /// Enters the clipboard scope from its row and waits for its first results.
        func enterClipboard() async throws {
            try panel.run(scopeRow("clipboard", typing: "clip"))
            await model.notchScopes.searchTask?.value
        }

        /// Types query in the scope and waits for its results.
        func type(_ query: String) async {
            model.searchText = query
            panel.relistResults()
            await model.notchScopes.searchTask?.value
        }
    }

    /// Gives queued main actor work a turn until condition holds, without waiting on the clock.
    private func drain(until condition: () -> Bool) async {
        for _ in 0 ..< 1000 where !condition() {
            await Task.yield()
        }
    }

    // MARK: Rows

    @Test("A scope's row is offered only while a running module provides it")
    func scopeRowsNeedProviders() {
        #expect(SearchCommand.notchScopeCommands([]).isEmpty)
        #expect(SearchCommand.notchScopeCommands(NotchSuiteController().searchProviders).isEmpty, "the suite is off")

        let rows = SearchCommand.notchScopeCommands([FakeProvider("clipboard", title: "Clipboard", catalog: [])])
        #expect(rows.count == 1)
        #expect(rows.first?.kind == .notchScope("clipboard"))
        #expect(rows.first?.title == "Search Clipboard")
        #expect(rows.first?.group == .actions)
        #expect(SearchCommand.results(matching: SearchQuery("clip"), in: rows).map(\.kind) == [.notchScope("clipboard")])
    }

    @Test("A result's row falls back to a symbol when the provider gives none")
    func resultRowSymbol() {
        let plain = SearchCommand.notchResult(NotchSearchResult(id: "a", title: "A"), scope: "clipboard")
        #expect(plain.symbol == "doc.text.magnifyingglass")
        #expect(plain.kind == .notchResult(scope: "clipboard", id: "a"))
        let own = SearchCommand.notchResult(NotchSearchResult(id: "b", title: "B", subtitle: "Today", systemImage: "link"), scope: "clipboard")
        #expect(own.symbol == "link")
        #expect(own.subtitle == "Today")
    }

    // MARK: Entering and searching

    @Test("Return immediately after an edit opens the scope matching the new text")
    func returnBeforeRedraw() async throws {
        let setup = Setup()
        await setup.type("clip")
        try #require(setup.model.selectedResult?.command?.kind == .notchScope("clipboard"))
        setup.model.searchText = "files"
        #expect(try setup.panel.handleKeyDown(setup.panel.testKey(.returnKey)) == nil)
        await setup.model.notchScopes.searchTask?.value
        #expect(setup.model.notchScope == "files")
        #expect(setup.clipboard.queries.isEmpty)
    }

    @Test("Down immediately after an edit selects the second new match and the next redraw keeps it")
    func navigationBeforeRedraw() async throws {
        let setup = Setup()
        await setup.type("clip")
        try #require(setup.model.selectedResult?.command?.kind == .notchScope("clipboard"))

        setup.model.searchText = "search"
        #expect(try setup.panel.handleKeyDown(setup.panel.testKey(.downArrow)) == nil)
        #expect(setup.model.selectedResult?.command?.kind == .notchScope("files"))
        setup.panel.relistResults()
        #expect(try setup.panel.handleKeyDown(setup.panel.testKey(.returnKey)) == nil)
        await setup.model.notchScopes.searchTask?.value
        #expect(setup.model.notchScope == "files")
        #expect(setup.clipboard.queries.isEmpty)
    }

    @Test("Modified Return never runs a command and unrecognized keys stay with the field")
    func commandKeys() async throws {
        let setup = Setup()
        await setup.type("clip")
        try #require(setup.model.selectedResult?.command?.kind == .notchScope("clipboard"))
        for flags: NSEvent.ModifierFlags in [.command, .shift, .option, [.option, .command]] {
            #expect(try setup.panel.handleKeyDown(setup.panel.testKey(.returnKey, flags)) == nil)
        }
        #expect(setup.model.notchScope == nil)
        #expect(setup.clipboard.queries.isEmpty)
        setup.model.searchText = "files"
        let letter = try setup.panel.testKey(.e)
        #expect(setup.panel.handleKeyDown(letter) === letter)
        #expect(setup.model.needsQueryRefresh, "ordinary typing can wait for the redraw")
    }

    @Test("Entering a scope empties the field and keeps the panel open")
    func enteringClearsTheQuery() async throws {
        let setup = Setup()
        try await setup.enterClipboard()

        #expect(setup.model.searchText.isEmpty)
        #expect(setup.model.notchScope == "clipboard")
        #expect(setup.model.notchScopes.prompt == "Search Clipboard")
        #expect(setup.world.appState.navigationState.isSearchPresented)
        #expect(setup.clipboard.queries == [""], "entering asks once with the empty field")
    }

    @Test("Return, Escape and restoring the same query before redraw restore its commands")
    func roundTripBeforeRedraw() throws {
        let setup = Setup()
        let panel = setup.panel
        let model = setup.model
        model.searchText = "clip"
        let original = try #require(panel.listInput)
        panel.updateResults(from: nil, to: original)
        let row = try #require(model.selectedResult)
        try #require(row.command?.kind == .notchScope("clipboard"))
        var spoken = [String]()
        panel.activationEnvironment.announce = { spoken.append($0()) }

        #expect(try panel.handleKeyDown(panel.testKey(.returnKey)) == nil)
        try #require(model.notchScope == "clipboard")
        panel.cancelOperation(nil)
        model.searchText = "clip"
        let restored = try #require(panel.listInput)
        try #require(restored != original, "SwiftUI must see that the scope changed the results")
        panel.updateResults(from: original, to: restored)
        #expect(model.selectedResult?.id == row.id)
        #expect(panel.currentRow(for: row.id) != nil)
        #expect(spoken == [MenuBarSearchAnnouncement.results(model.results)])
        #expect(setup.clipboard.closeCount == 1)
    }

    @Test("In a scope the list holds only its provider's results")
    func resultsComeOnlyFromTheScope() async throws {
        let setup = Setup()
        try await setup.enterClipboard()
        await setup.type("alpha")

        let kinds = setup.model.results.map { $0.command?.kind }
        #expect(kinds == [.notchResult(scope: "clipboard", id: "clipboard.Alpha note")])
        #expect(setup.model.results.allSatisfy { $0.item == nil }, "no menu bar item, though Alpha Clock matches")
        #expect(setup.files.queries.isEmpty, "another scope is never asked")

        // Typing the same query again, as a cache change relists, doesn't ask again.
        setup.panel.relistResults()
        #expect(setup.clipboard.queries == ["", "alpha"])
    }

    @Test("A scope's results never enter the generic results")
    func scopeContentStaysInItsLane() async throws {
        let setup = Setup()
        setup.model.searchText = "alpha"
        setup.panel.relistResults()
        #expect(setup.clipboard.queries.isEmpty)
        #expect(!setup.model.results.contains { if case .notchResult = $0.command?.kind { true } else { false } })
    }

    @Test("Typing in a scope never prepares a listing of unrelated menu bar items")
    func skipsGeneralInventory() async throws {
        let setup = Setup()
        try await setup.enterClipboard()
        var reads = 0
        func listing() -> MenuBarItemCache {
            reads += 1
            return MenuBarItemCache(displayID: nil)
        }
        setup.model.searchText = "beta"
        setup.model.refresh(from: listing())
        await setup.model.notchScopes.searchTask?.value
        #expect(reads == 0)
        #expect(setup.model.selectedResult?.command?.title == "Beta link")
    }

    @Test("A search a newer query overtook is dropped when it returns")
    func staleResultsAreDropped() async {
        let clipboard = FakeProvider("clipboard", title: "Clipboard", catalog: ["Alpha", "Alpine", "Beta"])
        clipboard.holdsSearches = true
        let scopes = NotchSearchScopes(providers: { [clipboard] })
        #expect(scopes.enter("clipboard"))

        scopes.search("al")
        let older = scopes.searchTask
        await drain { clipboard.heldCount == 1 }
        scopes.search("alpi")
        let newer = scopes.searchTask
        await drain { clipboard.heldCount == 2 }

        clipboard.release("alpi")
        await newer?.value
        #expect(scopes.results.map(\.title) == ["Alpine"])

        clipboard.release("al")
        await older?.value
        #expect(scopes.results.map(\.title) == ["Alpine"], "the older query's results never replace the newer ones")
        #expect(!scopes.isSearching)
    }

    @Test("Return can't open a previous clipboard match while the new query is pending")
    func invalidatesPreviousQuery() async throws {
        let setup = Setup()
        try await setup.enterClipboard()
        await setup.type("alpha")
        let old = try #require(setup.model.selectedResult?.command)
        setup.clipboard.holdsSearches = true
        setup.model.searchText = "beta"
        setup.panel.relistResults()
        let pending = setup.model.notchScopes.searchTask
        await drain { setup.clipboard.heldCount == 1 }
        #expect(setup.model.results.isEmpty)
        #expect(setup.model.selection == nil)
        setup.panel.run(old)
        setup.clipboard.release("beta")
        await pending?.value
        #expect(setup.clipboard.activated.isEmpty)
        #expect(setup.model.selectedResult?.command?.title == "Beta link")
    }

    @Test("An edit already in the field blocks the previous clipboard row before the next draw")
    func editBeforeRelisting() async throws {
        let setup = Setup()
        try await setup.enterClipboard()
        await setup.type("alpha")
        let old = try #require(setup.model.selectedResult?.command)
        setup.model.searchText = "beta"
        setup.panel.run(old)
        #expect(setup.model.notchScope == "clipboard")
        #expect(setup.world.appState.navigationState.isSearchPresented)
        #expect(setup.model.searchText == "beta")
    }

    @Test("A search still running when the scope is left is dropped")
    func searchOutlivingTheScopeIsDropped() async {
        let clipboard = FakeProvider("clipboard", title: "Clipboard", catalog: ["Alpha"])
        clipboard.holdsSearches = true
        let scopes = NotchSearchScopes(providers: { [clipboard] })
        scopes.enter("clipboard")
        scopes.search("al")
        let search = scopes.searchTask
        await drain { clipboard.heldCount == 1 }

        scopes.leave()
        clipboard.release("al")
        await search?.value
        #expect(scopes.results.isEmpty)
        #expect(scopes.rows.isEmpty)
    }

    // MARK: Opening a result

    @Test("Return on a result opens it in its provider and closes the panel")
    func activatingOpensTheResult() async throws {
        let setup = Setup()
        try await setup.enterClipboard()
        await setup.type("beta")
        let row = try #require(setup.model.selectedResult?.command)

        setup.panel.run(row)
        await drain { !setup.clipboard.activated.isEmpty }

        #expect(setup.clipboard.activated.map(\.id) == ["clipboard.Beta link"])
        #expect(setup.clipboard.closeCount == 1, "told once, though closing the panel also leaves the scope")
        #expect(setup.model.notchScope == nil)
        #expect(setup.model.searchText.isEmpty)
        #expect(!setup.world.appState.navigationState.isSearchPresented)
    }

    @Test("A stale result row opens nothing")
    func staleResultOpensNothing() async throws {
        let setup = Setup()
        try await setup.enterClipboard()
        setup.panel.run(SearchCommand.notchResult(NotchSearchResult(id: "gone", title: "Gone"), scope: "clipboard"))
        setup.panel.run(SearchCommand.notchResult(NotchSearchResult(id: "clipboard.Gamma", title: "Gamma"), scope: "files"))

        #expect(setup.clipboard.activated.isEmpty)
        #expect(setup.files.activated.isEmpty)
        #expect(setup.model.notchScope == "clipboard")
        #expect(setup.world.appState.navigationState.isSearchPresented)
    }

    // MARK: Leaving

    @Test("Escape leaves the scope for the menu bar list, and the next one closes the panel")
    func escapeLeavesTheScope() async throws {
        let setup = Setup()
        try await setup.enterClipboard()
        await setup.type("alpha")

        setup.panel.cancelOperation(nil)
        #expect(setup.model.notchScope == nil)
        #expect(setup.clipboard.closeCount == 1)
        #expect(setup.model.searchText.isEmpty)
        #expect(setup.model.results.contains { $0.item != nil }, "the menu bar items are back")
        #expect(setup.model.results.allSatisfy { $0.command == nil })
        #expect(setup.world.appState.navigationState.isSearchPresented)

        setup.panel.cancelOperation(nil)
        #expect(!setup.world.appState.navigationState.isSearchPresented)
        #expect(setup.clipboard.closeCount == 1)
    }

    @Test("Closing the panel leaves the scope once, and forgets what was typed in it", arguments: [false, true])
    func closeLeavesTheScope(remembersQuery: Bool) async throws {
        Defaults.set(remembersQuery, forKey: .rememberSearchQuery)
        let setup = Setup()
        try await setup.enterClipboard()
        await setup.type("alpha")

        #expect(!setup.model.results.isEmpty)
        setup.panel.close()
        #expect(setup.model.results.isEmpty)
        #expect(setup.model.selection == nil)
        #expect(setup.model.notchScope == nil)
        #expect(setup.model.notchScopes.results.isEmpty)
        #expect(setup.clipboard.closeCount == 1)
        #expect(setup.model.searchText.isEmpty)

        setup.panel.close()
        #expect(setup.clipboard.closeCount == 1)
    }

    @Test("Entering another scope closes the first")
    func enteringAnotherScopeClosesTheFirst() {
        let clipboard = FakeProvider("clipboard", title: "Clipboard", catalog: [])
        let files = FakeProvider("files", title: "Files", catalog: [])
        let scopes = NotchSearchScopes(providers: { [clipboard, files] })
        scopes.enter("clipboard")
        scopes.enter("files")
        #expect(clipboard.closeCount == 1)
        #expect(scopes.activeID == "files")
        #expect(!scopes.enter("weather"), "no running module offers it")
        #expect(scopes.activeID == "files")
    }

    // MARK: A module that stops

    @Test("When the scope's module stops, the next keystroke ends the scope")
    func stoppedModuleEndsTheScope() async throws {
        let setup = Setup()
        try await setup.enterClipboard()
        setup.running.providers = [setup.files]

        setup.model.searchText = "alpha"
        setup.panel.relistResults()
        #expect(setup.model.notchScope == nil)
        #expect(setup.model.searchText.isEmpty, "what was typed for the scope doesn't search the menu bar")
        #expect(setup.clipboard.closeCount == 1, "the provider still drops its cache")
        #expect(setup.clipboard.queries == [""])

        setup.panel.cancelOperation(nil)
        #expect(setup.clipboard.closeCount == 1)
    }

    @Test("Return during a pending edit never opens a menu bar item when the scope stops", arguments: SearchPresentation.allCases)
    func stoppedScopeBeforeRedraw(_ presentation: SearchPresentation) async throws {
        let setup = Setup()
        setup.panel.presentation = presentation
        setup.panel.activationState.beginShowing()
        setup.panel.activationEnvironment.readWindowDisplay = { _ in
            Issue.record("Return tried to open a menu bar item after the provider stopped")
            return nil
        }
        try await setup.enterClipboard()
        setup.model.searchText = "beta"
        setup.running.providers = []

        #expect(try setup.panel.handleKeyDown(setup.panel.testKey(.returnKey)) == nil)
        #expect(setup.model.notchScope == nil)
        #expect(setup.model.searchText.isEmpty)
        #expect(setup.clipboard.activated.isEmpty)
        #expect(setup.world.appState.navigationState.isSearchPresented)
    }

    @Test("A result of a stopped module's scope opens nothing and ends the scope")
    func stoppedModuleOpensNothing() async throws {
        let setup = Setup()
        try await setup.enterClipboard()
        let row = try #require(setup.model.selectedResult?.command)
        setup.running.providers = []

        setup.panel.run(row)
        #expect(setup.clipboard.activated.isEmpty)
        #expect(setup.model.notchScope == nil)
        #expect(setup.clipboard.closeCount == 1)
        #expect(setup.world.appState.navigationState.isSearchPresented)
    }

    @Test("Leaving a scope whose provider is gone ends it without a crash")
    func leavingAfterTheProviderWentAway() {
        var provider: FakeProvider? = FakeProvider("clipboard", title: "Clipboard", catalog: [])
        weak let gone = provider
        let running = Setup.Running([])
        if let provider {
            running.providers = [provider]
        }
        let scopes = NotchSearchScopes(providers: { running.providers })
        #expect(scopes.enter("clipboard"))

        running.providers = []
        provider = nil
        let deallocated = gone == nil
        #expect(deallocated)
        #expect(!scopes.search("a"))
        #expect(!scopes.isActive)
        scopes.leave()
        let opensNothing = scopes.takeActivation(scope: "clipboard", id: "a", query: "a") == nil
        #expect(opensNothing)
    }
}
