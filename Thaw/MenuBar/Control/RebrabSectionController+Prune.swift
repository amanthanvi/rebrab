//
//  RebrabSectionController+Prune.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// The 30-day prune of retained snapshots (RetainedSnapshotPrune): every application dates what the bar draws; the
/// session runs the prune once a launch, after the bar has been read settled.
extension RebrabSectionController {
    /// When each retained snapshot's item was last drawn, for the 30-day prune (RetainedSnapshotPrune).
    var retainedLastSeen: [String: Date] {
        get {
            if let seen = prune.lastSeen { return seen }
            let loaded = RetainedSnapshotPrune.load(from: defaults)
            prune.lastSeen = loaded
            return loaded
        }
        set { prune.lastSeen = newValue }
    }

    var hasPrunedRetained: Bool {
        get { prune.hasPruned }
        set { prune.hasPruned = newValue }
    }

    /// What the prune reads of the Mac and the saved profiles; the session supplies the profiles.
    var pruneInputs: RetainedSnapshotPrune.Inputs {
        get { prune.inputs }
        set { prune.inputs = newValue }
    }

    /// Retains what the bar lists and dates what it draws, on every application.
    func retainAndDate(_ liveItems: [MenuBarItem]) {
        retain(liveItems)
        noteRetainedItemsSeen(liveItems)
    }

    /// The retained entries the bar draws now.
    func drawnRetainedIdentifiers(_ liveItems: [MenuBarItem]) -> Set<String> {
        Set(liveItems.filter { !$0.isControlItem && $0.isOnScreen && $0.bounds.width > 0 }.map(\.canonicalIdentifier))
            .intersection(retained.keys)
    }

    /// Dates the retained entries the bar draws. Carried entries keep their dates (#460).
    func noteRetainedItemsSeen(_ liveItems: [MenuBarItem]) {
        let drawn = drawnRetainedIdentifiers(liveItems)
        let keys = Set(retained.keys).union(prune.store.carried.keys)
        if let next = RetainedSnapshotPrune.lastSeen(retainedLastSeen, retained: keys, drawn: drawn, now: pruneInputs.now()) {
            retainedLastSeen = next
            saveRetainedDates()
        }
    }

    /// Drops the snapshots RetainedSnapshotPrune says have expired, once a launch, against what the bar draws now.
    /// Their items keep their sections.
    func pruneRetainedSnapshotsNow() {
        guard !hasPrunedRetained else { return }
        guard !prune.store.refused, let saved = pruneInputs.savedLayoutIdentifiers() else {
            if !prune.skipLogged {
                prune.skipLogged = true
                DiagLog(category: "RebrabSectionController").notice(
                    "Retained-snapshot prune skipped: the saved layout, groups, profiles or hidden-item list can't be read in full; the next launch tries again"
                )
            }
            return
        }
        hasPrunedRetained = true
        let liveItems = context?.liveItems ?? []
        // Dated first, so an item drawn now never counts as unseen.
        noteRetainedItemsSeen(liveItems)
        let expired = RetainedSnapshotPrune.expired(
            retained: Set(retained.keys),
            lastSeen: retainedLastSeen,
            drawn: drawnRetainedIdentifiers(liveItems),
            savedLayoutIdentifiers: saved,
            now: pruneInputs.now(),
            isInstalled: pruneInputs.isAppInstalled
        )
        guard !expired.isEmpty else { return }
        for key in expired {
            retained[key] = nil
            retainedLastSeen[key] = nil
        }
        saveRetained()
        saveRetainedDates()
        DiagLog(category: "RebrabSectionController").info("Pruned \(expired.count) retained snapshot(s) of apps gone for 30 days")
    }
}
