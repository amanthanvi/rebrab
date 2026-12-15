//
//  MenuBarItemCache+Published.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

/// #277, #282: every list the user reads (Layout, Search, the Rebrab Bar, the Always Hidden panel) is kept to what publication
/// published. These members are that rule, so no reader can keep a copy of it that drifts.
nonisolated extension MenuBarItemCache {
    /// The canonical identifiers of the items this cache holds: what publication published, when this is the published
    /// `itemCache`. The "present" test `RebrabMenuBarBackend.rebucket` uses.
    var publishedIdentifiers: Set<String> {
        Set(managedItems.map(\.canonicalIdentifier))
    }

    /// This listing with every section kept to the items whose canonical identifier is in `identifiers`, in the order it has.
    /// The record still decides each item's section and order; the identifiers decide which items are listed.
    func keeping(identifiers: Set<String>) -> Self {
        var listing = self
        for section in MenuBarSectionName.allCases {
            let kept = listing[section].filter { identifiers.contains($0.canonicalIdentifier) }
            if kept.count != listing[section].count { listing[section] = kept }
        }
        return listing
    }

    /// This cache without the items whose canonical identifier is in `identifiers`: publication's retained snapshots of
    /// keys it withholds (`HidingStateProviding.withheldFromPublication`, #309), which the caller has already kept to keys
    /// no walked item wears.
    func withholding(_ identifiers: Set<String>) -> Self {
        guard !identifiers.isEmpty else { return self }
        return keeping(identifiers: publishedIdentifiers.subtracting(identifiers))
    }
}
