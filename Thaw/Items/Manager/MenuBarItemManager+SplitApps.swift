//
//  MenuBarItemManager+SplitApps.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel

// MARK: - Split Apps

extension MenuBarItemManager {
    /// Where macOS puts an item of a split app under the hiding that is
    /// running, or nil when its section in Layout holds. Only its own app's items count, so a
    /// caller asking about many items can pass each one those (itemsByApp).
    func appWideOverride(for item: MenuBarItem, among items: [MenuBarItem]? = nil, appState: AppState) -> AppWideOverride? {
        let menuBarManager = appState.menuBarManager
        let controller = menuBarManager.sectionController
        return AppSiblingSections.appWideOverride(
            of: item,
            among: items ?? itemCache.managedItems,
            rule: AppWideHidingRule(nativeAppHidingActive: menuBarManager.nativeAppHidingExperiment.isActive),
            section: { controller.authoredSection(for: $0.uniqueIdentifier) }
        )
    }

    /// Every item by its app, for a caller asking about many of them.
    func itemsByApp() -> [MenuBarItemTag.Namespace: [MenuBarItem]] {
        Dictionary(grouping: itemCache.managedItems, by: \.tag.namespace)
    }

    /// Every item of item's app, so the app can be moved as one.
    func appItems(for item: MenuBarItem) -> [MenuBarItem] {
        itemCache.managedItems.filter {
            $0.tag.namespace == item.tag.namespace && MenuBarItemGrouping.isGroupable($0.tag)
        }
    }
}
