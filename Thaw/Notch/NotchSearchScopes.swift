//
//  NotchSearchScopes.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
import Observation

/// The notch modules' Quick Search scopes, such as the clipboard's: a lane of its own that the
/// user enters by choosing its row. While a scope is entered the list shows only what its provider
/// finds, and nothing it finds ever joins the generic results (ADR 0016 §3a and §7).
///
/// One scope at most is entered. Leaving it, however that happens, stops its search, drops its
/// results and tells its provider once, so the provider can drop what it decrypted or cached.
@MainActor
@Observable
final class NotchSearchScopes {
    /// The running modules' providers in the user's order, read each time so a module that stopped
    /// is never asked. A closure so tests can pass fakes.
    @ObservationIgnored
    var providers: () -> [any NotchSearchProvider]

    /// Runs when the provider's results for the current query arrive, so the list can show them.
    @ObservationIgnored
    var onResultsChange: (() -> Void)?

    /// The entered scope's ID, nil while the field searches the menu bar.
    private(set) var activeID: String?

    /// The entered scope's name, for the field's placeholder and its scope badge.
    private(set) var activeTitle: String?

    /// Only rows for the current query can be displayed or activated.
    private(set) var results = [NotchSearchResult]()

    /// Whether the provider is still answering the latest query.
    private(set) var isSearching = false

    /// The provider entered. Weak, so an open panel doesn't keep a stopped module's provider alive.
    @ObservationIgnored
    private weak var provider: (any NotchSearchProvider)?

    /// The query last handed to the provider, nil until the first, so entering always asks once.
    @ObservationIgnored
    private var askedQuery: String?

    /// The search in flight. Tests await it.
    @ObservationIgnored
    private(set) var searchTask: Task<Void, Never>?

    init(providers: @escaping () -> [any NotchSearchProvider] = { [] }) {
        self.providers = providers
    }

    var isActive: Bool {
        activeID != nil
    }

    /// The field's placeholder while a scope is entered.
    var prompt: String? {
        activeTitle.map(Self.searchTitle(for:))
    }

    /// "Search Clipboard": the scope's row and the field's placeholder once it is entered.
    static func searchTitle(for scopeTitle: String) -> String {
        String(localized: "Search \(scopeTitle)", comment: "Search row and field placeholder for one notch module's search, such as Search Clipboard.")
    }

    // MARK: Entering and leaving

    /// Enters the scope with the ID, leaving any other first. False, changing nothing, when no
    /// running module offers it.
    @discardableResult
    func enter(_ scopeID: String) -> Bool {
        guard let provider = providers().first(where: { $0.scopeID == scopeID }) else {
            return false
        }
        leave()
        self.provider = provider
        activeID = scopeID
        activeTitle = provider.scopeTitle
        return true
    }

    /// Leaves the entered scope: its search stops, its results go and its provider is told, once.
    /// A provider whose module has stopped is still told while it exists, so it drops its cache.
    func leave() {
        guard isActive else {
            return
        }
        let provider = provider
        reset()
        provider?.scopeDidClose()
    }

    private func reset() {
        searchTask?.cancel()
        searchTask = nil
        provider = nil
        activeID = nil
        activeTitle = nil
        results = []
        isSearching = false
        askedQuery = nil
    }

    /// The entered provider while its module still runs.
    private var liveProvider: (any NotchSearchProvider)? {
        guard let provider, providers().contains(where: { $0 === provider }) else {
            return nil
        }
        return provider
    }

    // MARK: Searching

    /// Asks the provider about query when it differs from the last one asked, cancelling the older
    /// search. A search that a newer query, or leaving, overtook is dropped when it returns. False
    /// when no scope is entered, or when the scope's module stopped, which ends the scope.
    @discardableResult
    func search(_ query: String) -> Bool {
        guard isActive else {
            return false
        }
        guard let provider = liveProvider else {
            leave()
            return false
        }
        guard query != askedQuery else {
            return true
        }
        askedQuery = query
        searchTask?.cancel()
        results = []
        isSearching = true
        let scopeID = activeID
        searchTask = Task { [weak self] in
            let found = await provider.results(for: query)
            guard let self, !Task.isCancelled, activeID == scopeID, askedQuery == query, self.provider === provider else {
                return
            }
            results = found
            isSearching = false
            onResultsChange?()
        }
        return true
    }

    /// The list's rows while a scope is entered: its results and nothing else.
    var rows: [MenuBarSearchResult] {
        guard let activeID else {
            return []
        }
        return results.map { MenuBarSearchResult(command: .notchResult($0, scope: activeID), section: nil) }
    }

    // MARK: Opening a result

    /// Ends the scope to open one of its results, and returns what opens it, for the panel to run
    /// once it has closed: the provider opens the result, then drops what it cached, so it is told
    /// of the close once, here rather than by leave(). Nil when the row is stale; when the scope's
    /// module has stopped the scope ends too.
    func takeActivation(scope: String, id: String, query: String) -> (@MainActor () -> Void)? {
        // The field can have an edit SwiftUI has not delivered to search(_:) yet.
        guard activeID == scope, askedQuery == query else {
            return nil
        }
        guard let provider = liveProvider else {
            leave()
            return nil
        }
        guard let result = results.first(where: { $0.id == id }) else {
            return nil
        }
        reset()
        return {
            provider.activate(result)
            provider.scopeDidClose()
        }
    }
}

// MARK: - Rows

extension SearchCommand {
    /// One row per running scope, such as "Search Clipboard", among the actions. Return enters it.
    @MainActor
    static func notchScopeCommands(_ providers: [any NotchSearchProvider]) -> [SearchCommand] {
        providers.map { provider in
            SearchCommand(
                kind: .notchScope(provider.scopeID),
                title: NotchSearchScopes.searchTitle(for: provider.scopeTitle),
                keywords: [provider.scopeTitle, String(localized: "notch")],
                symbol: "magnifyingglass",
                subtitle: nil
            )
        }
    }

    /// The row for one result of the entered scope.
    static func notchResult(_ result: NotchSearchResult, scope: String) -> SearchCommand {
        SearchCommand(
            kind: .notchResult(scope: scope, id: result.id),
            title: result.title,
            keywords: [],
            symbol: result.systemImage ?? "doc.text.magnifyingglass",
            subtitle: result.subtitle
        )
    }
}
