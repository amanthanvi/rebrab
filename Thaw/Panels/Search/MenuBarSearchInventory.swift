//
//  MenuBarSearchInventory.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// One screened snapshot per open panel. Browsing follows the section order, while typing
/// breaks equal-rank ties from left to right. Opening the panel doesn't sort or fold text.
@MainActor
final class MenuBarSearchInventory {
    let cache: MenuBarItemCache
    let customNames: [String: String]
    private var sections: [MenuBarSectionName: [PaletteCandidate]] = [:]

    private(set) lazy var candidates = MenuBarSectionName.allCases
        .flatMap { sections[$0] ?? [] }
        .sorted { $0.item.bounds.minX < $1.item.bounds.minX }

    init(_ cache: MenuBarItemCache, customNames: [String: String] = MenuBarItemDisplayName.customNames()) {
        self.cache = cache
        self.customNames = customNames
        // The panel already screened this listing. The shared inventory also drops control
        // items and the second copy of an item caught between two sections during a move.
        for (item, section) in DisplayedItemInventory.listedItems(in: cache, unlocked: { $0 }) {
            sections[section, default: []].append(PaletteCandidate(
                item: item,
                displayName: MenuBarItemDisplayName.displayName(for: item, customNames: customNames),
                ownerName: MenuBarItemDisplayName.ownerName(for: item) ?? "",
                identityKey: item.uniqueIdentifier,
                section: section
            ))
        }
    }

    func grouped(_ recentItems: [MenuBarItem], sections order: [MenuBarSectionName]) -> [MenuBarSearchResult] {
        var results = [MenuBarSearchResult]()
        var recentIDs = Set<String>()
        if !recentItems.isEmpty {
            let byID = Dictionary(uniqueKeysWithValues: sections.values.joined().map { ($0.identityKey, $0) })
            let heading = String(localized: "Recent")
            for item in recentItems {
                let id = item.uniqueIdentifier
                guard let candidate = byID[id], recentIDs.insert(id).inserted else { continue }
                results.append(MenuBarSearchResult(candidate: candidate, section: heading))
            }
        }
        for section in order {
            guard let items = sections[section] else { continue }
            let heading = section.localizedName
            // The cache lists a section right to left.
            for candidate in items.reversed() where !recentIDs.contains(candidate.identityKey) {
                results.append(MenuBarSearchResult(candidate: candidate, section: heading))
            }
        }
        return results
    }
}
