//
//  DisplayedItemInventory.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// The inventory every item list shows: the Layout bars and editor, and the Search panel.
@MainActor
enum DisplayedItemInventory {
    /// The item cache projected onto the current section assignments (`MenuBarItemManager.publishedListing`), with the Visible
    /// items listed as the bar draws them and the folded ones in saved order, kept to what publication published (#282): the
    /// record decides each item's section and order, and publication decides which items are listed, as for the Rebrab Bar. The
    /// main actor reads no running list, so a snapshot's PID and its liveness are judged by the same pass. Membership is
    /// authored state, not a physical move, so nothing is published to the manager.
    static func cache(appState: AppState) -> MenuBarItemCache {
        appState.itemManager.publishedListing(
            hider: appState.menuBarManager.sectionController,
            allowsAlwaysHidden: appState.settings.layout.enableAlwaysHiddenSection
        )
    }

    /// The inventory as a list may show it: each item behind a lock for presentation id taken out (MB-SEC-056, 06#1,
    /// 06#3). Without an id, the global answer. Every list, editor and label reads this, not `cache(appState:)`
    /// (RevealLockSurfaceScanTests).
    static func screenedCache(appState: AppState, presentationID: UUID? = nil) -> MenuBarItemCache {
        appState.menuBarManager.revealGate.screened(cache(appState: appState), for: presentationID)
    }

    /// What a list of items gives (#390, SET-021): `list-items`, List Menu Bar Items and Open Menu Bar Item's picker. The
    /// listing's items section by section in Layout's order, of the sections `including` admits, each section kept to what
    /// `unlocked` lets through (`RevealGate.unlockedItems` for a screened list), only items a press can act on, and each once,
    /// where it comes first: an item caught mid-move can sit in the listing twice. An item's section is the listing's bucket,
    /// so while Always Hidden is off, an item assigned to it is in Hidden.
    static func listedItems(
        in listing: MenuBarItemCache,
        including: (MenuBarSectionName) -> Bool = { _ in true },
        unlocked: ([MenuBarItem]) -> [MenuBarItem]
    ) -> [(item: MenuBarItem, section: MenuBarSectionName)] {
        var seen = Set<String>()
        return MenuBarSectionName.allCases.filter(including).flatMap { section in
            unlocked(listing[section])
                .filter { $0.isUserActionable && seen.insert($0.uniqueIdentifier).inserted }
                .map { (item: $0, section: section) }
        }
    }
}
