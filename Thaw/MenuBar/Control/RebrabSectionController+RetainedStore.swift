//
//  RebrabSectionController+RetainedStore.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// #460: the retained snapshots and their dates are saved only over what this build could read (RetainedSnapshotStore).
/// A store it can't split, or dates it can't read, are system state rather than the user's work, so Rebrab sets them
/// aside by itself as the controller starts: a copy is written and read back (SetAsideCopy), and only then is the
/// unreadable key cleared for a fresh start. Without that copy nothing is saved or pruned this launch, and the next
/// launch tries again.
extension RebrabSectionController {
    /// Reads the store at init: the readable snapshots, the carried entries, and a set-aside for what can't be read.
    func loadRetainedStore(setAsideIn folder: URL?) {
        let snapshots = RetainedSnapshotStore.read(defaults.object(forKey: RetainedSnapshots.defaultsKey))
        retained = snapshots?.readable ?? [:]
        prune.store.carried = snapshots?.carried ?? [:]
        if !prune.store.carried.isEmpty {
            diagLog.notice("Carried \(prune.store.carried.count) retained snapshot(s) this build can't read; they're kept as saved")
        }
        let datesReadable = RetainedSnapshotPrune.loadIfReadable(from: defaults) != nil
        if snapshots == nil || !datesReadable {
            setAsideUnreadableRetained(snapshots: snapshots == nil, dates: !datesReadable, in: folder)
        }
    }

    /// Copies both keys aside, then clears the unreadable ones. Without a copy read back, refuses every save and the prune.
    func setAsideUnreadableRetained(snapshots: Bool, dates: Bool, in folder: URL?) {
        var values: [String: Any] = [:]
        for key in [RetainedSnapshots.defaultsKey, RetainedSnapshotPrune.lastSeenDefaultsKey] {
            if let value = defaults.object(forKey: key) { values[key] = value }
        }
        let parts = (snapshots ? ["retainedSnapshots"] : []) + (dates ? ["retainedLastSeen"] : [])
        do {
            try SetAsideCopy.write(.init(parts: parts, defaults: values), kind: .automatic, in: folder)
        } catch {
            prune.store.refusedNoCopy = true
            diagLog.error(
                "The saved list of hidden items can't be read and no copy of it could be saved, so it isn't saved or pruned this launch: \(DiagnosticLogger.errorCode(error))"
            )
            return
        }
        if snapshots { defaults.removeObject(forKey: RetainedSnapshots.defaultsKey) }
        if dates {
            defaults.removeObject(forKey: RetainedSnapshotPrune.lastSeenDefaultsKey)
            prune.lastSeen = nil
        }
        diagLog.notice("The saved list of hidden items couldn't be read in full: a copy was set aside and a new list started")
    }

    /// Saves the snapshots with the entries carried, unless the store is refused.
    func saveRetained() {
        guard !prune.store.refused,
              let data = RetainedSnapshotStore.encoded(.init(readable: retained, carried: prune.store.carried))
        else { return }
        defaults.set(data, forKey: RetainedSnapshots.defaultsKey)
    }

    /// Saves the dates, unless the store is refused: they'd be written over dates no copy holds.
    func saveRetainedDates() {
        guard !prune.store.refused else { return }
        RetainedSnapshotPrune.save(retainedLastSeen, to: defaults)
    }
}
