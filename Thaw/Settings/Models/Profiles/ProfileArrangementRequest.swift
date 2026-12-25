//
//  ProfileArrangementRequest.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

/// Decides whether the requested profile needs the arrangement admission checks.
nonisolated enum ProfileArrangementRequest {
    struct Current: Equatable {
        let pinnedHidden: Set<String>
        let pinnedAlwaysHidden: Set<String>
        let groups: MenuBarItemGroupSet
        let alwaysHiddenEnabled: Bool
        let newItemsPlacement: MenuBarItemManager.NewItemsPlacement
        var spacers: [MenuBarSpacer] = []
    }

    static func needsAdmission(_ profile: Profile, current: Current) -> Bool {
        let layout = profile.menuBarLayout
        return layout.savedSectionOrder.values.contains { !$0.isEmpty }
            || layout.itemOrder?.values.contains { !$0.isEmpty } == true
            || layout.itemSectionMap?.isEmpty == false
            || Set(layout.pinnedHiddenBundleIDs) != current.pinnedHidden
            || Set(layout.pinnedAlwaysHiddenBundleIDs) != current.pinnedAlwaysHidden
            || (layout.itemGroups ?? .empty) != current.groups
            || layout.spacers.map { $0 != current.spacers } == true
            || profile.advancedSettings.alwaysHiddenEnabled(while: current.alwaysHiddenEnabled, storesSwitch: profile.storesAlwaysHiddenSection) != current.alwaysHiddenEnabled
            || layout.newItemsPlacement.map { $0 != current.newItemsPlacement } == true
    }

    /// Called after the layout's in-lane admission check, before pins and order are committed.
    @MainActor
    static func applyPreferences(_ profile: Profile, to appState: AppState) {
        let settings = appState.settings.layout
        let alwaysHidden = profile.advancedSettings.alwaysHiddenEnabled(
            while: settings.enableAlwaysHiddenSection, storesSwitch: profile.storesAlwaysHiddenSection
        )
        if alwaysHidden != settings.enableAlwaysHiddenSection { settings.enableAlwaysHiddenSection = alwaysHidden }
        if let placement = profile.menuBarLayout.newItemsPlacement, placement != appState.itemManager.newItemsPlacement {
            appState.itemManager.applyNewItemsPlacement(placement)
        }
    }
}
