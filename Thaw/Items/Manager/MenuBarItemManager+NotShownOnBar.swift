//
//  MenuBarItemManager+NotShownOnBar.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarModel

// MARK: - Not Shown On Bar

extension MenuBarItemManager {
    /// Drops streaks and published not-shown tags for items no longer in the Visible cache
    /// without advancing any streak. Called from `itemCache.didSet` so cache purges and
    /// non-scan writes never increment streaks (wringer 02#9).
    func pruneItemsNotShownOnBar() {
        let visibleTags = Set(itemCache.managedItems(for: .visible).map(\.tag))
        notShownStreaks = notShownStreaks.filter { visibleTags.contains($0.key) }
        let pruned = itemsNotShownOnBarTags.intersection(visibleTags)
        if pruned != itemsNotShownOnBarTags {
            itemsNotShownOnBarTags = pruned
        }
    }

    /// Advances not-shown streaks once for an accepted fresh, trusted, non-observationOnly scan.
    ///
    /// Only items actually present in `freshVisibleItems` (excluding retained/merged snapshots)
    /// may advance their streak. Items fresh in this scan that look shown reset their streak;
    /// items not in the Visible cache are pruned.
    func advanceItemsNotShownOnBar(
        using freshVisibleItems: [MenuBarItem],
        screens: [CGRect] = BarAxis.liveDisplayBounds()
    ) {
        let visible = itemCache.managedItems(for: .visible)
        let visibleTags = Set(visible.map(\.tag))
        let freshByTag = Dictionary(
            freshVisibleItems.map { ($0.tag, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        // Visible peers only: concealed items report parked frames on the
        // Thaw icon's seat. The Thaw icon itself is a visible item.
        let peers = visible
        var streaks = notShownStreaks.filter { visibleTags.contains($0.key) }
        for (tag, item) in freshByTag where visibleTags.contains(tag) {
            if NotShownOnBar.looksNotShown(item, among: peers, screens: screens) {
                streaks[tag] = (streaks[tag] ?? 0) + 1
            } else {
                streaks.removeValue(forKey: tag)
            }
        }
        notShownStreaks = streaks
        let tags = Set(streaks.filter { $0.value >= NotShownOnBar.notShownStreakThreshold }.keys)
        guard tags != itemsNotShownOnBarTags else { return }
        let added = tags.subtracting(itemsNotShownOnBarTags)
        if !added.isEmpty {
            MenuBarItemManager.diagLog.info(
                "macOS is not drawing \(added.count) Visible item(s) on the bar; offering them in the Rebrab Bar"
            )
        }
        itemsNotShownOnBarTags = tags
    }
}
