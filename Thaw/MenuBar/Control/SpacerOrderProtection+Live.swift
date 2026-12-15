//
//  SpacerOrderProtection+Live.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControlCore
import MenuBarModel

extension MenuBarItemManager {
    func concealedOrderIdentifiers(_ items: [MenuBarItem], spacerIDs: Set<UUID>) -> Set<String> {
        Set(items.lazy.filter { self.spacerSeatID($0, knownIDs: spacerIDs) == nil }.map(\.uniqueIdentifier))
    }

    /// Uses a live window only to protect a physical key when AppKit's title is still generic.
    func spacerSeatID(_ item: MenuBarItem, knownIDs: Set<UUID>) -> UUID? {
        if let id = MenuBarSpacerIdentity.currentID(for: item.uniqueIdentifier, knownIDs: knownIDs) {
            return id
        }
        guard let id = appState?.spacerManager.spacerID(owningWindowID: item.windowID), knownIDs.contains(id) else { return nil }
        return id
    }

    func protectSpacerSeats(_ ids: Set<UUID>) {
        guard !ids.isEmpty, let protection = SpacerOrderProtection.current else { return }
        let items = itemCache.managedItems
        let store = MenuBarPositionStoreProvider.current
        let positions = store.currentPositions()
        let keys = Array(positions.keys)
        let resolved = items.filter { spacerSeatID($0, knownIDs: ids) != nil }.compactMap {
            store.resolveKey(for: $0, existingKeys: keys, positions: positions, liveItems: items).map(ItemKey.init)
        }
        protection.protect(ids, resolvedKeys: Set(resolved))
    }
}
