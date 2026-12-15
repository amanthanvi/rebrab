//
//  FolderPriorSections.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// Where each folder's members were before the folder took them (#291), so turning Folder off puts them back.
///
/// Each note holds two sections: the one a member was in before, and the one the folder placed it in. At Folder off a
/// current member still in its placed section goes back to its before-section, whichever edit last put it there; every
/// other member stays where it is. A folder with no entry at all was made before this was kept: its live members in
/// Hidden go to Visible, as they did then. See `GroupFolders+Dissolve.swift` for the restoration order.
///
/// Kept beside the folder flags, not in the section record or the group store: a profile, a backup or a reset replaces
/// the record whole, and neither carries folders.
nonisolated struct FolderPriorSections: Equatable, Sendable {
    struct Note: Equatable, Sendable {
        var before: MenuBarSectionName
        var placed: MenuBarSectionName
    }

    /// A folder's notes, by member's canonical identifier.
    typealias Entry = [String: Note]

    static let defaultsKey = "MenuBarItemGroupManager.folderPriorSections"

    private(set) var entries: [UUID: Entry] = [:]

    func entry(for id: UUID) -> Entry? {
        entries[id]
    }

    /// Starts a folder's notes afresh: a leftover entry from an earlier time it was a folder goes.
    mutating func begin(_ id: UUID) {
        entries[id] = [:]
    }

    /// Notes each key the folder hasn't noted yet: within one time as a folder the first note wins. A folder with no
    /// entry (made before notes were kept) gets none.
    mutating func note(_ notes: [(key: String, note: Note)], in id: UUID) {
        guard var entry = entries[id] else { return }
        for (key, note) in notes where entry[key] == nil {
            entry[key] = note
        }
        entries[id] = entry
    }

    /// Puts a folder's entry back as it was, or removes it (nil).
    mutating func replace(_ entry: Entry?, for id: UUID) {
        entries[id] = entry
    }

    /// Sets these keys' notes, replacing any the folder has: members carried in from another folder (#337). A folder
    /// with no entry (made before notes were kept) gets none.
    mutating func overwrite(_ notes: [(key: String, note: Note)], in id: UUID) {
        guard var entry = entries[id] else { return }
        for (key, note) in notes {
            entry[key] = note
        }
        entries[id] = entry
    }

    /// Drops the notes of keys whose member is in place; the entry goes with its last note.
    mutating func drop(_ keys: Set<String>, in id: UUID) {
        guard var entry = entries[id] else { return }
        for key in keys {
            entry[key] = nil
        }
        entries[id] = entry.isEmpty ? nil : entry
    }

    /// Forgets these keys' notes, keeping the entry even when it empties (#364): unlike `drop`, it never turns a folder
    /// into one made before notes were kept, whose Folder off sends every member in Hidden to Visible (`restore`).
    mutating func forget(_ keys: Set<String>, in id: UUID) {
        guard var entry = entries[id] else { return }
        for key in keys {
            entry[key] = nil
        }
        entries[id] = entry
    }

    /// The notes a rejoin replaces (#364): keys an Add to put in the folder that it still holds a note for from an
    /// earlier membership, less those the carry just wrote (#337 wins).
    static func stale(joined: Set<String>, carried: Set<String>, entry: Entry) -> Set<String> {
        joined.intersection(entry.keys).subtracting(carried)
    }

    /// An entry's notes for keys that aren't members.
    static func nonMembers(of entry: Entry, members: Set<String>) -> Set<String> {
        Set(entry.keys).subtracting(members)
    }

    /// Keeps only the entries of these groups.
    mutating func prune(keeping ids: Set<UUID>) {
        entries = entries.filter { ids.contains($0.key) }
    }

    // MARK: The restore

    /// Where Folder off sends each member that moves; a member already where it goes isn't listed.
    /// - Parameters:
    ///   - members: the group's current members, canonical. Notes of anything else are never restored.
    ///   - entry: the folder's notes; nil for a folder made before notes were kept.
    ///   - current: a key's section now.
    ///   - live: the live items' canonical keys, with their apps for the ones grouped by app.
    static func restore(
        members: [String],
        entry: Entry?,
        current: (String) -> MenuBarSectionName,
        live: [String: String?]
    ) -> [String: MenuBarSectionName] {
        guard let entry else {
            // Made before notes were kept: its live members in Hidden go to Visible, as they did then.
            return Dictionary(members.filter { live[$0] != nil && current($0) == .hidden }.map { ($0, MenuBarSectionName.visible) }) { first, _ in first }
        }
        var moves: [String: MenuBarSectionName] = [:]
        var appSections: [String: (targets: Set<MenuBarSectionName>, placed: Set<MenuBarSectionName>)] = [:]
        for key in members {
            guard let note = entry[key], current(key) == note.placed else { continue }
            if let app = app(of: key) {
                appSections[app, default: ([], [])].targets.insert(note.before)
                appSections[app, default: ([], [])].placed.insert(note.placed)
            }
            if note.before != note.placed {
                moves[key] = note.before
            }
        }
        // An app's item that arrived while the folder was on was placed with its siblings and isn't a member: it
        // follows its app when the app's restored members agree on one section.
        let memberKeys = Set(members)
        for (key, app) in live where !memberKeys.contains(key) && entry[key] == nil {
            guard let app, let sections = appSections[app], sections.targets.count == 1, sections.placed.count == 1,
                  let target = sections.targets.first, current(key) == sections.placed.first, target != current(key)
            else { continue }
            moves[key] = target
        }
        return moves
    }

    /// The carry (#337): the notes a folder takes for members an edit brought in from another folder. Each keeps where
    /// it was before that folder, with its section now as placed, while it's still in the section that folder placed it
    /// in; a member moved since carries nothing, as Folder off would leave it.
    /// - Parameters:
    ///   - members: the receiving folder's members now, canonical.
    ///   - id: the receiving folder.
    ///   - holder: the group that held a key before the edit, if any.
    ///   - entries: a group's notes as they were before the edit, for a group that was a folder then; nil otherwise.
    ///   - current: a key's section now.
    static func carried(
        members: [String],
        into id: UUID,
        holder: (String) -> UUID?,
        entries: (UUID) -> Entry?,
        current: (String) -> MenuBarSectionName
    ) -> [(key: String, note: Note)] {
        members.compactMap { key in
            guard let from = holder(key), from != id, let note = entries(from)?[key] else { return nil }
            let now = current(key)
            guard now == note.placed else { return nil }
            return (key, Note(before: note.before, placed: now))
        }
    }

    /// The notes settled once the restore has run: everything but a member that was to move and isn't there now
    /// (refused, or carried elsewhere), whose note waits for the next try.
    static func settled(entry: Entry, moves: [String: MenuBarSectionName], now: (String) -> MenuBarSectionName) -> Set<String> {
        Set(entry.keys.filter { key in moves[key].map { now(key) == $0 } ?? true })
    }

    /// The app a key belongs to, for keys grouped by app.
    static func app(of key: String) -> String? {
        MenuBarItemTag.persistentIdentifierParts(key)?.namespace
    }

    // MARK: Storage

    /// The stored names, fixed here so renaming a section in code never changes what's saved.
    private static let storedNames: [MenuBarSectionName: String] = [.visible: "visible", .hidden: "hidden", .alwaysHidden: "alwaysHidden"]

    /// folder UUID → member → ["before": name, "placed": name], a property list like the folder styles.
    var stored: [String: [String: [String: String]]] {
        var stored: [String: [String: [String: String]]] = [:]
        for (id, entry) in entries {
            stored[id.uuidString] = entry.compactMapValues { note in
                guard let before = Self.storedNames[note.before], let placed = Self.storedNames[note.placed] else { return nil }
                return ["before": before, "placed": placed]
            }
        }
        return stored
    }

    init() {}

    /// Keeps readable notes and reports whether it is safe to replace the stored value.
    static func load(from defaults: UserDefaults = Defaults.store) -> (values: Self, complete: Bool) {
        guard let saved = defaults.object(forKey: defaultsKey) else { return (Self(), true) }
        guard let stored = saved as? [String: Any] else { return (Self(), false) }
        let sections = Dictionary(uniqueKeysWithValues: Self.storedNames.map { ($0.value, $0.key) })
        var values = Self()
        var complete = true
        for (folder, value) in stored {
            guard let id = UUID(uuidString: folder), values.entries[id] == nil else {
                complete = false
                continue
            }
            let entry = decodedEntry(value, sections: sections)
            values.entries[id] = entry.values
            complete = complete && entry.complete
        }
        return (values, complete)
    }

    private static func decodedEntry(_ stored: Any, sections: [String: MenuBarSectionName]) -> (values: Entry, complete: Bool) {
        // Keep an unreadable folder entry present. An absent entry denotes a folder made before notes were kept.
        guard let stored = stored as? [String: Any] else { return ([:], false) }
        var values: Entry = [:]
        var complete = true
        for (key, value) in stored {
            guard let fields = value as? [String: Any],
                  let beforeName = fields["before"] as? String, let before = sections[beforeName],
                  let placedName = fields["placed"] as? String, let placed = sections[placedName]
            else {
                complete = false
                continue
            }
            // Extra fields can come from a newer version and would be lost when rewriting a note.
            complete = complete && fields.count == 2
            values[key] = Note(before: before, placed: placed)
        }
        return (values, complete)
    }

    func save(to defaults: UserDefaults = Defaults.store) {
        defaults.set(stored, forKey: Self.defaultsKey)
    }
}
