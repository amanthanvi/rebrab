//
//  MenuBarLayoutSnapshot.swift
//  Project: Rebrab
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// A codable snapshot of the menu bar item layout.
nonisolated struct MenuBarLayoutSnapshot: Codable {
    var savedSectionOrder: [String: [String]]
    var pinnedHiddenBundleIDs: [String]
    var pinnedAlwaysHiddenBundleIDs: [String]
    var customNames: [String: String]

    /// Section key ("visible", "hidden", "alwaysHidden") per uniqueIdentifier.
    /// The source of truth on restore, since apps like Control Center share
    /// one bundle ID across many items.
    var itemSectionMap: [String: String]?

    /// Per-section order of uniqueIdentifiers at save time.
    var itemOrder: [String: [String]]?

    /// Nil in older profiles.
    var newItemsPlacement: MenuBarItemManager.NewItemsPlacement?

    /// Encoded KeyCombination per uniqueIdentifier, the same shape as the
    /// menuBarItemHotkeys default. Nil in older profiles.
    var itemHotkeys: [String: Data]?

    /// Nil in older profiles, meaning no groups.
    var itemGroups: MenuBarItemGroupSet?

    /// Descriptors in creation order. Older profiles leave the local list intact.
    var spacers: [MenuBarSpacer]?

    /// The import path marks saved input that may use a former build’s spacer titles.
    var imported: Bool?

    var spacerInput: SpacerAssignmentResolver.Input {
        guard let spacers else { return imported == true ? .imported : .local }
        return .snapshot(spacers, imported: imported == true)
    }
}
