//
//  FolderStyleEntries.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// How folder styles are stored (GRP-003, #460): a property list of entries keyed by group UUID.
///
/// An entry keeps what this build doesn't use, so a newer build's style data isn't lost when this one saves: fields it
/// doesn't know, of any property-list type, and known fields whose value it can't use (a longer text, another picture
/// format, a colour it can't read), which it draws as absent. A known field is rewritten only when this build changed
/// it. Only a store that isn't a dictionary, a key that isn't a UUID, two keys for one UUID (in another letter case), or an
/// entry that isn't a dictionary makes the store unreadable; then no folder or group edit is saved until it's set aside
/// (GroupFolders+SetAside). A save would keep one of two such entries and drop the other's fields (#478).
enum FolderStyleEntries {
    /// The fields this build reads and writes.
    static let knownKeys = ["symbol", "color", "text", "image"]

    /// What loading found: each entry's style, each entry as stored, and whether every entry could be read.
    struct Loaded {
        var styles: [UUID: GroupFolders.Style] = [:]
        var stored: [UUID: [String: Any]] = [:]
        var complete = true
    }

    static func load(_ saved: Any?) -> Loaded {
        guard let saved else { return Loaded() }
        guard let entries = saved as? [String: Any] else { return Loaded(complete: false) }
        var loaded = Loaded()
        for (key, value) in entries {
            guard let id = UUID(uuidString: key), loaded.stored[id] == nil, let fields = value as? [String: Any] else {
                loaded.complete = false
                continue
            }
            loaded.styles[id] = .decoded(from: fields)
            loaded.stored[id] = fields
        }
        return loaded
    }

    /// The entry to store for style, over the entry stored now (nil when there's none yet). Nil when there's nothing to
    /// store: the default look, carrying nothing.
    static func entry(for style: GroupFolders.Style, over stored: [String: Any]?) -> [String: Any]? {
        guard let stored else { return style == GroupFolders.Style() ? nil : style.encoded }
        var entry = stored
        let was = GroupFolders.Style.decoded(from: stored).encoded
        let now = style.encoded
        for key in knownKeys where now[key] != was[key] {
            entry[key] = now[key]
        }
        let carriesNothing = entry.allSatisfy { $0.key == "symbol" && ($0.value as? String) == GroupFolders.Style.defaultSymbol }
        return style == GroupFolders.Style() && carriesNothing ? nil : entry
    }

    /// The store to save: each folder's entry merged over what's stored, and, as stored, the entries of groups that
    /// weren't folders when the store was read (foreign), whose groups the reconcile prune keeps them only while they exist.
    static func store(
        styles: [UUID: GroupFolders.Style],
        stored: [UUID: [String: Any]],
        folders: Set<UUID>,
        foreign: Set<UUID>
    ) -> [UUID: [String: Any]] {
        var entries: [UUID: [String: Any]] = [:]
        for id in folders {
            entries[id] = entry(for: styles[id] ?? GroupFolders.Style(), over: stored[id])
        }
        for id in foreign.subtracting(folders) {
            entries[id] = stored[id]
        }
        return entries
    }

    /// Every one of Rebrab's own picture names in a stored value, at any depth, keys included (#460, B3): a field this
    /// build doesn't know can name a picture too.
    static func pictureNames(in value: Any) -> Set<String> {
        switch value {
        case let string as String:
            GroupFolderIcons.isOwnName(string) ? [string] : []
        case let array as [Any]:
            array.reduce(into: Set<String>()) { $0.formUnion(pictureNames(in: $1)) }
        case let dictionary as [String: Any]:
            dictionary.reduce(into: Set<String>()) { names, field in
                names.formUnion(pictureNames(in: field.key))
                names.formUnion(pictureNames(in: field.value))
            }
        default:
            []
        }
    }
}
