//
//  HidingPlan+ConcealsAlone.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

extension HidingPlan {
    /// Whether moving this item to Hidden would conceal it and no other live item.
    ///
    /// Hiding is per app: an app is hidden only when every item the record assigns is in a concealed section, and an
    /// item never assigned follows its app (RebrabSectionController.section(for:)). So moving one item can hide its app's
    /// other items, drawn ones included, or hide nothing while one of them is assigned to Visible. True only when the
    /// concealed live items (live plus the item: concealedLive) under `make(assignment: record + [identifier: .hidden],
    /// revealed: nil)`, less those under `make(assignment: record, revealed: nil)`, are exactly `{identifier}`. An item
    /// already concealed gains nothing, so it is false. Layout's out-of-room "Move to Hidden" (#180) and the notch's out-of-room page
    /// (#177) move an item only when this holds.
    /// - Parameters:
    ///   - identifier: the item's canonical identifier.
    ///   - record: the saved assignment, canonical identifier → section.
    ///   - live: every live item's canonical identifier: drawn or folded, assigned or not.
    static func concealsAlone(_ identifier: String, record: [String: MenuBarSectionName], live: Set<String>) -> Bool {
        var moved = record
        moved[identifier] = .hidden
        let before = make(assignment: record, revealed: nil)
        let after = make(assignment: moved, revealed: nil)
        let items = live.union([identifier])
        return concealedLive(items, by: after).subtracting(concealedLive(items, by: before)) == [identifier]
    }

    /// Of items, those plan conceals: by their own entry (concealedIdentifiers), or because their app is hidden (an item
    /// never assigned follows its app). MenuBarAgent's items count by title only, never as an app: `make` never puts
    /// MenuBarAgent in hiddenApps today, so the exclusion is reached only by a plan built another way (tested directly).
    static func concealedLive(_ items: Set<String>, by plan: HidingPlan) -> Set<String> {
        items.filter { identifier in
            if plan.concealedIdentifiers.contains(identifier) { return true }
            guard let owner = MenuBarItemTag.persistentIdentifierParts(identifier)?.namespace,
                  owner != SharedConstants.menuBarHostingBundleID
            else { return false }
            return plan.hiddenApps.contains(owner)
        }
    }
}
