//
//  DrawnObservation.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel

/// One read of the bar: where MenuBarAgent puts each item, and the frame of the bar window the read came from.
nonisolated struct BarRead {
    var places: [String: MechanismPositionStore.BarPlace]
    var barFrame: CGRect?
}

/// Which items the bar verifiably draws, taken once for one cache generation and for one display. Layout lists the Visible items
/// by it once the bar has settled (RebrabSectionController.layoutOrdered), and an item that first leaves Visible takes its slot
/// from it.
///
/// "Drawn" is one rule, the one drift correction uses: the store places the item on the bar (`.bar`) and its frame is on that
/// display's bar band (not parked at x = −1 or off it). An item the read did not place (one that appeared since) is not drawn.
/// A read that is missing, or came from another display's bar, or a cache with no display, makes no observation at all, and
/// Layout then lists the authored order.
nonisolated struct DrawnObservation: Equatable {
    let displayID: CGDirectDisplayID
    /// The identifiers of the items drawn, left to right.
    let order: [String]

    func isDrawn(_ item: MenuBarItem) -> Bool {
        order.contains(item.uniqueIdentifier)
    }

    /// The observation of `items` (the cache's items) on `displayID`, or nil when it can't be told: no read, or a bar window that
    /// isn't that display's.
    static func make(
        items: [MenuBarItem],
        displayID: CGDirectDisplayID?,
        read: BarRead?,
        displayBounds: (CGDirectDisplayID) -> CGRect = { CGDisplayBounds($0) }
    ) -> DrawnObservation? {
        guard let read, let displayID else { return nil }
        let bounds = displayBounds(displayID)
        guard let frame = read.barFrame, bounds.intersects(frame) else { return nil }
        let screens = [bounds]
        let drawn = items.filter { item in
            read.places[item.uniqueIdentifier] == .bar && !item.isParkedOffMenuBarBand(among: items, screens: screens)
        }
        return DrawnObservation(
            displayID: displayID,
            order: MenuBarItem.sortByLeadingEdge(drawn).map(\.uniqueIdentifier)
        )
    }
}
