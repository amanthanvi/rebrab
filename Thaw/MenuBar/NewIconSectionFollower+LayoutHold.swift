//
//  NewIconSectionFollower+LayoutHold.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// #474: a new icon that arrives while the saved layout is held isn't assigned or asked about, since nothing may change
/// the layout. It waits, kept across a quit, and once the hold ends (Set Aside, or a launch that reads the layout, once
/// the bar is listed) it is placed as on arrival: the section the New Items setting gave it, the marker, and Ask me's
/// question. One the record in use already assigns by then was placed meanwhile, as by another build, and stays.
extension NewIconSectionFollower {
    /// Where the waiting arrivals are kept.
    static let heldArrivalsKey = "RebrabHeldNewIconArrivals"
    /// At most this many wait; later ones aren't kept (their icons stay unassigned, in Visible).
    static let heldArrivalsCapacity = 200

    /// Whether the arrival waits: while held it's kept, once, and nothing else is done with it.
    static func holdsArrival(_ placement: NewIconArrivals.Placement, appState: AppState, defaults: UserDefaults = Defaults.store) -> Bool {
        guard appState.menuBarManager.layoutHold != nil else { return false }
        var held = heldArrivals(in: defaults)
        if !held.contains(where: { $0.identifier == placement.identifier }), held.count < heldArrivalsCapacity {
            held.append(placement)
            save(held, to: defaults)
        }
        holdLog.info("A new icon waits: the saved layout can't be read (\(held.count) waiting)")
        return true
    }

    /// Places each arrival that waited, as on arrival, once nothing is held; they're forgotten first, so none is placed twice.
    /// What the person decided while one waited wins, as in ArrivalPlacement: one the record already assigns isn't moved.
    static func placeHeldArrivals(appState: AppState, defaults: UserDefaults = Defaults.store) {
        guard appState.menuBarManager.layoutHold == nil else { return }
        let held = heldArrivals(in: defaults)
        guard !held.isEmpty else { return }
        defaults.removeObject(forKey: heldArrivalsKey)
        let controller = appState.menuBarManager.sectionController
        let waiting = held.filter { controller.sectionAssignment[SectionLayoutRecord.key($0.identifier)] == nil }
        holdLog.info("Placing \(waiting.count) new icon(s) that waited while the saved layout couldn't be read; \(held.count - waiting.count) placed since")
        for placement in waiting {
            place(placement, appState: appState, controller: controller)
        }
    }

    static func heldArrivals(in defaults: UserDefaults = Defaults.store) -> [NewIconArrivals.Placement] {
        guard let data = defaults.data(forKey: heldArrivalsKey) else { return [] }
        return (try? JSONDecoder().decode([NewIconArrivals.Placement].self, from: data)) ?? []
    }

    private static func save(_ held: [NewIconArrivals.Placement], to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(held) else { return }
        defaults.set(data, forKey: heldArrivalsKey)
    }

    private static let holdLog = DiagLog(category: "NewIconSectionFollower")
}
