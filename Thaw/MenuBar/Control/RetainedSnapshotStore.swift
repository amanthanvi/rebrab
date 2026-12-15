//
//  RetainedSnapshotStore.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// How the retained snapshots are stored (#460): a JSON object of item snapshots by canonical key.
///
/// It's read entry by entry, so one entry this build can't decode (a newer build's) doesn't empty the list: that entry is
/// carried, never listed, published or pruned, and written back at every save until this build snapshots the same item
/// afresh or the record stops assigning its key. A store that isn't an object of item keys to objects (a wrapper such as
/// `{"version": 2, "items": {…}}`, a value that isn't Data, broken JSON) can't be split: the section controller sets it
/// aside, and saves nothing over it until a copy is written and read back (RebrabSectionController+RetainedStore).
nonisolated enum RetainedSnapshotStore {
    /// The entries read: each one this build decodes, and each one it doesn't, as stored.
    struct Contents {
        var readable: [String: MenuBarItem] = [:]
        var carried: [String: Data] = [:]
    }

    /// The section controller's side: what it carries, and whether it may save at all.
    struct State {
        var carried: [String: Data] = [:]
        /// The store or its dates can't be read and no copy of them could be made (#460).
        var refusedNoCopy = false
        /// The section layout record is held (#474): the stale rule reads a record made from the saved order, which may
        /// assign fewer keys than the held one. Set Aside of that record lifts this one only.
        var refusedLayoutHeld = false

        /// Nothing is saved or pruned this launch while either holds.
        var refused: Bool {
            refusedNoCopy || refusedLayoutHeld
        }
    }

    /// The entries in stored, or nil when it can't be split into item entries.
    static func read(_ stored: Any?) -> Contents? {
        guard let stored else { return Contents() }
        guard let data = stored as? Data,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object.allSatisfy({ MenuBarItemTag.persistentIdentifierParts($0.key) != nil && $0.value is [String: Any] })
        else { return nil }
        if let all = try? JSONDecoder().decode([String: MenuBarItem].self, from: data) {
            return Contents(readable: all)
        }
        var contents = Contents()
        for (key, value) in object {
            guard JSONSerialization.isValidJSONObject(value), let entry = try? JSONSerialization.data(withJSONObject: value) else { return nil }
            if let item = try? JSONDecoder().decode(MenuBarItem.self, from: entry) {
                contents.readable[key] = item
            } else {
                contents.carried[key] = entry
            }
        }
        return contents
    }

    /// The store to save: every readable snapshot, and each carried entry whose key no readable snapshot took over.
    /// With nothing carried, the plain JSONEncoder output saved before #460, unchanged.
    static func encoded(_ contents: Contents) -> Data? {
        guard let readable = try? JSONEncoder().encode(contents.readable) else { return nil }
        let carried = contents.carried.filter { contents.readable[$0.key] == nil }
        guard !carried.isEmpty else { return readable }
        guard var object = try? JSONSerialization.jsonObject(with: readable) as? [String: Any] else { return nil }
        for (key, entry) in carried {
            guard let value = try? JSONSerialization.jsonObject(with: entry) else { return nil }
            object[key] = value
        }
        return try? JSONSerialization.data(withJSONObject: object)
    }
}
