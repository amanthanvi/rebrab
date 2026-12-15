//
//  SpotlightSource.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarModel

/// Which items the spotlight may outline: the ones drawn on a menu bar now.
///
/// The accessibility walk lists every item it can find, with `isOnScreen` true for all of them, and its frames can't tell an
/// overflowed item or one macOS isn't drawing from a drawn one (ADR 0014, `NotShownOnBar`). So an item is kept only when
/// MenuBarAgent's own bar says it is on the bar (`MechanismPositionStore.drawnFrames`) and nothing else says it isn't: not
/// concealed by a section or by overflow, not reported as left off the bar, not parked, beside another item's seat or a
/// sliver, and on a display whose bar is on screen. With no bar read, nothing is kept: every item counts as overflowed, as
/// ADR 0014 says, and an outline over the application menus is worse than none. Pure, so each refusal is tested without a
/// menu bar.
nonisolated enum SpotlightSource {
    /// The items to outline, by identity, with the bar read's frames, or nil when there is no bar read.
    /// - Parameters:
    ///   - items: the walk's items.
    ///   - concealed: identifiers concealed by a section or overflow (`effectivelyConcealedIdentifiers`), canonical.
    ///   - notShown: tags the item manager has seen macOS leave off the bar for several passes in a row.
    ///   - drawnOnBar: the frames MenuBarAgent's bar read gives the items it places on the bar, by identifier, or nil when there is
    ///     no bar read. The outline uses these frames, never the walk's.
    ///   - drawnBars: the bounds of each display whose bar is on screen now, in the items' coordinates.
    static func drawnItems(
        _ items: [MenuBarItem],
        concealed: Set<String>,
        notShown: Set<MenuBarItemTag>,
        drawnOnBar: [String: CGRect]?,
        drawnBars: [CGRect]
    ) -> [(identifier: String, frame: CGRect)]? {
        guard let drawnOnBar else { return nil }
        guard !drawnBars.isEmpty else { return [] }
        // Concealed items report parked frames on other items' seats, so only the ones that aren't concealed can be peers.
        let peers = items.filter { !ItemConcealment.isConcealed($0.uniqueIdentifier, in: concealed) }
        return peers.compactMap { item -> (identifier: String, frame: CGRect)? in
            guard let frame = drawnOnBar[item.uniqueIdentifier],
                  isDrawn(item, among: peers, notShown: notShown, drawnBars: drawnBars),
                  // The bar read's frame, not the walk's, is on a display whose bar is positively drawn.
                  MenuBarItemGeometry.barScreen(holding: frame, among: drawnBars) != nil
            else { return nil }
            return (item.uniqueIdentifier, frame)
        }
    }

    private static func isDrawn(_ item: MenuBarItem, among peers: [MenuBarItem], notShown: Set<MenuBarItemTag>, drawnBars: [CGRect]) -> Bool {
        guard !item.isControlItem, !item.isSystemClone, !notShown.contains(item.tag) else { return false }
        // Off the bar, on a bar that isn't drawn, or on another item's seat.
        guard !NotShownOnBar.looksNotShown(item, among: peers, screens: drawnBars) else { return false }
        // A frame too narrow to be a glyph is a sliver, except for the system items that are narrow by design.
        return item.bounds.width >= MenuBarItemImageCache.minimumTrustedGlyphWidth || item.tag.isLayoutAnchoredSystemItem
    }
}
