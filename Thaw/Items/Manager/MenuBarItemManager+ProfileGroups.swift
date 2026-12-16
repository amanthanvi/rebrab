//
//  MenuBarItemManager+ProfileGroups.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

/// What a layout apply does besides the layout: its entry and exit state, and the item groups.
extension MenuBarItemManager {
    /// Selects entry/exit state handling; the rest of the apply path is shared.
    enum ApplySource: Equatable {
        /// A profile spec overwrites savedSectionOrder, the pinning sets and
        /// activeProfileLayout; isApplyingProfileLayout gates concurrent restores.
        case profile
        /// Explicit Repair operations use their own edit and measurement, outside a profile attempt.
        case backupRestore
        case rebuildSavedLayout
        /// Re-applies the saved layout as is. Only isRestoringItemOrder is armed.
        case savedOrder

        /// Explicit layout edits share the controller commit, pin persistence, and cache gates.
        var commitsLayout: Bool { self != .savedOrder }
    }

    func clearActiveProfileLayout() {
        activeProfileLayout = nil
        isApplyingProfileLayout = false
    }

    /// Centralizes profile state and gates; savedOrder leaves them untouched.
    /// Persist only after success so crashes or cancellations leave the previous profile on disk.
    func armProfileState(
        source: ApplySource,
        pinnedHidden: Set<String>,
        pinnedAlwaysHidden: Set<String>,
        sectionOrder: [String: [String]],
        itemSectionMap: [String: String],
        itemOrder: [String: [String]]
    ) {
        guard source.commitsLayout else { return }
        pinnedHiddenBundleIDs = pinnedHidden
        pinnedAlwaysHiddenBundleIDs = pinnedAlwaysHidden
        savedSectionOrder = sectionOrder

        isApplyingProfileLayout = true
        activeProfileLayout = (
            pinnedHidden: pinnedHidden,
            pinnedAlwaysHidden: pinnedAlwaysHidden,
            sectionOrder: sectionOrder,
            itemSectionMap: itemSectionMap,
            itemOrder: itemOrder
        )
    }

    /// Refreshes the New Items placement spec after an active-profile update without moving items.
    /// Leaves saved order, live pinning sets, and the apply gate unchanged; the bar already matches the snapshot.
    func rearmActiveProfileLayout(
        pinnedHidden: Set<String>,
        pinnedAlwaysHidden: Set<String>,
        sectionOrder: [String: [String]],
        itemSectionMap: [String: String],
        itemOrder: [String: [String]]
    ) {
        activeProfileLayout = (
            pinnedHidden: pinnedHidden,
            pinnedAlwaysHidden: pinnedAlwaysHidden,
            sectionOrder: sectionOrder,
            itemSectionMap: itemSectionMap,
            itemOrder: itemOrder
        )
        MenuBarItemManager.diagLog.debug(
            "rearmActiveProfileLayout: refreshed cached profile spec after active-profile update"
        )
    }

    /// Commits profile pins and order only after the bar reflects them; savedOrder leaves both stores unchanged.
    /// The order written is the controller's as it stands now, so Thaw's copy agrees with it
    /// when the apply is reported done.
    func persistProfileStateOnSuccess(source: ApplySource, controller: any MenuBarSectionControlling) {
        guard source.commitsLayout else { return }
        persistPinnedBundleIDs()
        adoptControllerOrder(from: controller)
    }

    /// Clears the layout apply gate for profile and explicit Repair edits.
    func clearProfileState(source: ApplySource) {
        guard source.commitsLayout else { return }
        isApplyingProfileLayout = false
    }

    /// What a layout apply does with the item groups (#336). A profile's land in its commit step, just before
    /// commitProfileLayout, so an apply that doesn't commit changes no group, folder, note, style or picture. A restore or
    /// Rebuild carries no groups and leaves them alone.
    enum ProfileGroups: Equatable {
        case leave
        /// The profile's groups; nil is a profile saved without groups, which lands as no groups, as `apply(nil)` does.
        case land(MenuBarItemGroupSet?)
    }

    /// An apply's commit step: a profile's groups land, then its layout commits, in one turn. The layout resolves against
    /// this profile's groups, not the outgoing profile's; each folder they keep has its notes saved afresh by the commit
    /// (resavePriorSections), and a folder they drop is pruned by the reconcile that follows (#336).
    @discardableResult
    func commitProfile(
        groups: ProfileGroups,
        itemSectionMap: [String: String],
        itemOrder: [String: [String]],
        to controller: any MenuBarSectionControlling,
        input: SpacerAssignmentResolver.Input = .local
    ) -> SpacerAssignmentResolver.Result? {
        let before = appState?.itemGroupManager.groupSet
        if case let .land(set) = groups {
            appState?.itemGroupManager.apply(set)
        }
        let commit = {
            self.commitProfileLayout(
                itemSectionMap: itemSectionMap,
                itemOrder: itemOrder,
                to: controller,
                groupsChanged: before != self.appState?.itemGroupManager.groupSet,
                input: input
            )
        }
        guard let appState else { return commit() }
        return appState.spacerManager.committingSpacers(input.descriptors, commit)
    }

    /// A profile with no item order commits no layout, so its groups land only when they drop no folder: a folder dropped
    /// without a layout would leave its members where it put them, with nothing to put them back (#336).
    func landProfileGroupsDroppingNoFolder(_ groups: ProfileGroups, spacers: [MenuBarSpacer]? = nil) {
        if let spacers { appState?.spacerManager.replaceSpacers(spacers) }
        guard case let .land(set) = groups, let appState else { return }
        let manager = appState.itemGroupManager
        let dropped = MenuBarItemGroupSet.droppedGroupIDs(from: manager.groupSet, to: set ?? .empty)
            .filter { appState.groupFolders.isFolder(.user($0)) }
        guard dropped.isEmpty else {
            MenuBarItemManager.diagLog.notice("applyProfileLayout: a profile with no item order would drop \(dropped.count) folder(s); its groups weren't applied")
            return
        }
        appState.groupFolders.forgetNonMemberNotes()
        manager.apply(set)
    }
}
