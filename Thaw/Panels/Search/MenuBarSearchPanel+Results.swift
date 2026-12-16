//
//  MenuBarSearchPanel+Results.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import ThawModuleKit

extension MenuBarSearchPanel {
    /// Gather the reasons to relist into one observation. Opening a retained panel can change
    /// the showing, query and inventory in the same pass. A closed panel observes none of them.
    struct ListInput: Equatable {
        let showing: UInt64?
        let query: String
        let scope: String?
        let scopeAvailable: Bool
        let commands: CommandInput?
        let available: Bool
        let immediateSearch: Int
        let inventory: InventoryInput
        let apps: Int
    }

    /// Module changes can retire a command even with no edit to the field. This
    /// observation is limited to public names and IDs while searching general commands.
    struct CommandInput: Equatable {
        let profiles: [ProfileMetadata]
        let active: UUID?
        let triggers: [TriggerRunChoice]
        let modules: [String]
        let scopes: [String]

        init(_ appState: AppState) {
            profiles = appState.profilesFeature.isOn ? appState.profileManager.profiles : []
            active = appState.profileManager.activeProfileID
            triggers = appState.menuBarManager.isZenModeActive ? [] : ProfileSwitchAnnouncer.triggerActions
            modules = appState.notchSuite.menuCommands.flatMap { [$0.id, $0.title] }
            scopes = appState.notchSuite.searchProviders.flatMap { [$0.scopeID, $0.scopeTitle] }
        }
    }

    /// Only compare the publication here. A new listing always goes through the reveal gate.
    struct InventoryInput: Equatable {
        let items: MenuBarItemCache
        let order: [String: [String]]
        let alwaysHidden: Bool
        let layout: Int
        let listing: Int
        let screening: Int
        let names: Int
    }

    var listInput: ListInput? {
        guard let appState, appState.navigationState.isSearchPresented else { return nil }
        // A permission transition must retire a protected draft without waiting for a keystroke.
        _ = appState.permissions.accessibility.hasPermission
        let available = canRunCommands
        return ListInput(
            showing: activationState.showing,
            query: model.notchScopes.requiresExplicitSearch ? "" : model.trimmedQuery,
            scope: model.notchScope,
            scopeAvailable: model.notchScopes.isAvailable,
            commands: available && searchesApps ? CommandInput(appState) : nil,
            available: available,
            immediateSearch: model.immediateSearchRevision,
            inventory: InventoryInput(
                items: appState.itemManager.itemCache,
                order: appState.itemManager.savedSectionOrder,
                alwaysHidden: appState.settings.layout.enableAlwaysHiddenSection,
                layout: appState.menuBarManager.revealGate.layoutRevision,
                listing: model.listingRevision,
                screening: appState.menuBarManager.revealGate.screeningRevision,
                names: MenuBarItemCustomNamesRevision.shared.value
            ),
            apps: searchesApps ? appCatalog.generation : 0
        )
    }

    private var searchesApps: Bool {
        model.notchScope == nil && model.trimmedQuery.count >= SearchCommand.minimumQueryLength
    }

    var isSearching: Bool {
        model.notchScopes.isSearching || (searchesApps && appCatalog.isLoadingFirstCatalog)
    }

    /// Returns true on opening so the field can ask for focus. A key may already have
    /// refreshed the query. Rescreen those rows if a grant could have expired since then.
    @discardableResult
    func updateResults(from previous: ListInput?, to current: ListInput) -> Bool {
        guard let appState, appState.navigationState.isSearchPresented else { return false }
        // The initial onChange passes the same value as both old and new.
        let opening = previous == nil || previous?.showing != current.showing || previous == current
        let inventoryChanged = opening || previous?.inventory != current.inventory
        let appsChanged = previous?.apps != current.apps || previous?.commands != current.commands
        let visibilityChanged = previous?.scopeAvailable != current.scopeAvailable || previous?.available != current.available
        let queryChanged = previous?.query != current.query
            || previous?.scope != current.scope
            || previous?.immediateSearch != current.immediateSearch
        let oldRows = model.results
        if visibilityChanged || inventoryChanged || appsChanged || model.needsQueryRefresh || (queryChanged && appState.menuBarManager.revealGate.isAnyLockOn) {
            refreshList(reusingInventory: !inventoryChanged)
        }
        // The first catalog completes a pending summary. Later reads may leave this query unchanged.
        let newMatches = appsChanged && (previous?.apps == 0 || oldRows.count != model.results.count || oldRows.first?.id != model.results.first?.id)
        announceResults(requested: opening || queryChanged || newMatches)
        return opening
    }

    /// A key or scope change can replace the rows and restore the original field text
    /// before SwiftUI observes either edit. Only these immediate searches need a revision.
    func relistResults(reusingInventory: Bool = false) {
        if model.needsQueryRefresh { model.immediateSearchRevision &+= 1 }
        refreshList(reusingInventory: reusingInventory)
    }

    private func refreshList(reusingInventory: Bool) {
        guard let appState else { return }
        if model.notchScope != nil, !canRunCommands {
            model.notchScopes.leave()
            model.searchText = ""
        }
        // A live lock can expire between two keystrokes, even before the view has received
        // its change notification. Always screen again when a lock is enabled.
        let reuse = reusingInventory && !appState.menuBarManager.revealGate.isAnyLockOn
        model.refresh(
            from: DisplayedItemInventory.screenedCache(appState: appState),
            sections: appState.searchSections,
            includesCommands: canRunCommands,
            reusingInventory: reuse
        )
    }

    enum ListCover {
        case needsAccess, reading, noMatches, unreachable, awaitingSearch, emptyScope, emptyItems
    }

    var listCover: ListCover? {
        guard let appState, appState.navigationState.isSearchPresented else { return nil }
        guard model.isAccessibilityTrusted() else { return .needsAccess }
        if model.isBarUnreachable { return .unreachable }
        guard !appState.itemManager.hasNoManagedItems else { return .reading }
        if model.notchScopes.awaitsSubmission { return .awaitingSearch }
        guard model.results.isEmpty, !isSearching, !model.needsQueryRefresh else { return nil }
        if !model.trimmedQuery.isEmpty { return .noMatches }
        return model.notchScope == nil ? .emptyItems : .emptyScope
    }

    /// A cached row may have outlived its grant.
    func canSelect(_ result: MenuBarSearchResult) -> Bool {
        guard !model.isBarUnreachable, model.notchScopes.isAvailable else { return false }
        guard let item = result.item else { return true }
        guard let appState else { return false }
        return !appState.menuBarManager.revealGate.isScreened(item.uniqueIdentifier)
    }

    /// A click names the row the user saw. Resolve its ID against the latest results,
    /// discarding stale clicks while an edit is pending or after the item relocks.
    func currentRow(for id: MenuBarSearchModel.ItemID) -> MenuBarSearchResult? {
        if appState?.navigationState.isSearchPresented == true, !canRunCommands { return nil }
        guard showsAResultRow, model.renameSession == nil, !model.needsQueryRefresh,
              let row = model.results.first(where: { $0.id == id }), canSelect(row) else { return nil }
        return row
    }

    func selectRow(_ id: MenuBarSearchModel.ItemID) {
        guard currentRow(for: id) != nil else { return }
        model.announcedRow = nil
        model.selection = id
    }

    /// Reads the highlighted row after keyboard navigation or a Next Section press.
    func announceSelection() {
        guard let result = model.selectedResult, canSelect(result) else { return }
        model.announcedRow = result.id
        activationEnvironment.announce(MenuBarSearchAnnouncement.row(result))
    }

    func announceResults(requested: Bool = true) {
        guard appState?.navigationState.isSearchPresented == true, !isSearching,
              !model.notchScopes.awaitsSubmission, canRunCommands else { return }
        // A catalog update must not speak the first match over a keyboard selection.
        if let first = model.results.first {
            guard model.selection == first.id, canSelect(first) else { return }
        }
        guard model.takeResultAnnouncement(requested: requested) else { return }
        activationEnvironment.announce(MenuBarSearchAnnouncement.results(model.results))
    }
}
