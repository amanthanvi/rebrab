//
//  LayoutAppSiblings.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

/// Every other item one app has in the menu bar, with the section each is in (MB-LAY-015): the multi-item app view
/// in Layout's item inspector. Read-only; moving one still goes through Layout's own edits.
enum LayoutAppSiblings {
    struct Sibling: Equatable {
        var item: MenuBarItem
        var section: MenuBarSectionName
    }

    /// The other items of item's app, in section order (Visible, Hidden, Always Hidden) and bar order within each.
    /// None for an item of MenuBarAgent's own (Apple's modules share it, so they aren't one app) or one of
    /// Rebrab's control items.
    static func of(_ item: MenuBarItem, in cache: MenuBarItemCache) -> [Sibling] {
        guard item.tag.namespace != .menuBarAgent, !item.isControlItem else { return [] }
        return MenuBarSectionName.allCases.flatMap { section in
            cache.managedItems(for: section)
                .filter { $0.tag.namespace == item.tag.namespace && $0.tag != item.tag && !$0.isControlItem }
                .map { Sibling(item: $0, section: section) }
        }
    }

    /// item's siblings as Layout lists them (`DisplayedItemInventory`), so Visible's are in the bar's order (#390), and a locked
    /// section's items aren't named (MB-SEC-056), by the section each is assigned to now.
    @MainActor
    static func listed(for item: MenuBarItem, in appState: AppState) -> [Sibling] {
        of(item, in: DisplayedItemInventory.screenedCache(appState: appState))
    }
}
