//
//  TriggersManager+ImportedDrafts.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

extension TriggersManager {
    /// Adds the drafts an import left in Rebrab's defaults (``ImportedTriggerDrafts``), switched off, and clears them once they
    /// are saved. Nothing is added while the saved triggers can't be read or saved, and the key stays for next time. It also
    /// stays while the list is full, holding the drafts that didn't fit until there is room.
    /// Returns how many were added.
    ///
    /// The key is cleared only if it still holds what was read. A write that lands between that comparison and the removal is
    /// lost, and it takes a second import finishing in that instant.
    @discardableResult
    public func adoptImportedDrafts(from hostDefaults: UserDefaults?) -> Int {
        let key = ImportedTriggerDraftLimits.key
        guard canEdit, let hostDefaults, let data = hostDefaults.data(forKey: key) else { return 0 }
        let reading = ImportedTriggerDrafts.triggers(from: data, adding: triggers)
        if !reading.added.isEmpty, !persist(triggers + reading.added) { return 0 }
        // Once a row has been saved, deleting it must not let the next launch import it again.
        if reading.deferred.isEmpty {
            if hostDefaults.data(forKey: key) == data { hostDefaults.removeObject(forKey: key) }
        } else if !reading.added.isEmpty,
                  let remaining = try? JSONEncoder().encode(ImportedTriggerDraftBatch(rules: reading.deferred)),
                  remaining.count <= ImportedTriggerDraftLimits.maximumBytes,
                  hostDefaults.data(forKey: key) == data {
            hostDefaults.set(remaining, forKey: key)
        }
        return reading.added.count
    }
}
