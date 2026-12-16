//
//  SectionLayoutRecord.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// The user's section layout as Rebrab's section controller records it: which
/// section each item is assigned to, and the order of each section.
///
/// Pure data, keyed by canonical persistent identifiers. Every edit keeps the
/// two halves consistent: an assigned item is listed in exactly its own
/// section's order, and an item listed in an order is assigned there. Only assigned items are listed: an item never
/// assigned is Visible by default and sits where the bar draws it, so a section's order is of some of its items (see
/// `RebrabSectionController.layoutOrdered`). `departed` remembers where items that left a section sat: an item gets a slot when it moves, and is assigned to where it went. A profile keeps the slots it finds, so an item a profile leaves unassigned keeps its slot until reset starts a new record or `remove` forgets it.
nonisolated struct SectionLayoutRecord: Equatable, Codable, Sendable {
    private(set) var assignment: [String: MenuBarSectionName] = [:]
    private(set) var order: [MenuBarSectionName: [String]] = [:]
    /// Where an item sat in the section it left, so a move back puts it there again instead of at the end of the order. Nil
    /// in a record saved before this was kept; one slot per item and section it left, dropped when it is used there or the
    /// item is forgotten.
    private(set) var departed: [String: [MenuBarSectionName: Slot]]?

    /// A place in a section's order: the members on either side of it, nearest first, and where it sat. A move of several
    /// adjacent members takes every slot against the order as it stood before any of them left, so they come back in their
    /// original relative order, each after the nearest of its predecessors that is there.
    struct Slot: Equatable, Codable, Sendable {
        var index: Int
        var after: [String]
        var before: [String]

        /// How many neighbours each side remembers: a long departure sequence, so a surviving anchor is found well past the
        /// nearest few (a group of a dozen, a section moved wholesale).
        static let reach = 64
    }

    init(departed: [String: [MenuBarSectionName: Slot]]? = nil) { self.departed = departed }

    /// A record seeded from a saved section order (section raw value → identifiers).
    /// The first section that lists an identifier wins, so a duplicate cannot
    /// assign one item twice.
    init(savedOrder: [String: [String]]) {
        for section in MenuBarSectionName.allCases {
            for identifier in savedOrder[section.rawValue] ?? [] {
                let key = Self.key(identifier)
                guard assignment[key] == nil else { continue }
                assignment[key] = section
                order[section, default: []].append(key)
            }
        }
    }

    static func key(_ identifier: String) -> String {
        MenuBarItemTag.canonicalPersistentIdentifier(identifier)
    }

    /// The assigned section, or nil when the item has never been assigned.
    func assignedSection(of identifier: String) -> MenuBarSectionName? {
        assignment[Self.key(identifier)]
    }

    func members(of section: MenuBarSectionName) -> [String] {
        order[section] ?? []
    }

    /// Assigns one item. See `setSection(_:identifiers:drawn:)`.
    @discardableResult
    mutating func setSection(_ section: MenuBarSectionName, identifier: String, drawn: [String] = []) -> Bool {
        setSection(section, identifiers: [identifier], drawn: drawn)
    }

    /// Assigns items to a section. An item new to it goes to the end of its order; one coming back to a section it left goes
    /// where it was (see `Slot`). Every item's slot in the section it leaves is read before any of them leaves.
    ///
    /// An item never assigned is Visible by default and is listed in no order, so when it leaves Visible its slot is taken
    /// from `drawn`, the identifiers of the drawn items from left to right: its neighbours among the members Visible lists.
    /// Returns whether anything changed.
    @discardableResult
    mutating func setSection(_ section: MenuBarSectionName, identifiers: [String], drawn: [String] = []) -> Bool {
        let before = self
        var seen = Set<String>()
        let keys = identifiers.map(Self.key).filter { seen.insert($0).inserted }
        // One sequence per section as it stood before any member left, so members that leave together (recorded or not) anchor
        // each other and come back in the order they left.
        var sequences = order
        sequences[.visible] = visibleSequence(including: keys.filter { assignment[$0] == nil }, drawn: drawn.map(Self.key))
        var slots = departed ?? [:]
        for key in keys {
            let previous = assignment[key] ?? .visible
            guard previous != section else { continue }
            if let slot = slot(of: key, in: sequences[previous] ?? []) {
                slots[key, default: [:]][previous] = slot
            }
            order[previous]?.removeAll { $0 == key }
        }
        departed = slots
        // Back in their original relative order, whether they come back together or one by one.
        let returning = keys.enumerated().sorted {
            (slots[$0.element]?[section]?.index ?? Int.max, $0.offset) < (slots[$1.element]?[section]?.index ?? Int.max, $1.offset)
        }.map(\.element)
        for key in returning {
            assignment[key] = section
            if !(order[section] ?? []).contains(key) {
                var members = order[section] ?? []
                members.insert(key, at: insertionIndex(of: key, in: members, for: section, slots: slots))
                order[section] = members
            }
            if slots[key]?[section] != nil {
                slots[key]?[section] = nil
                if slots[key]?.isEmpty == true { slots[key] = nil }
            }
        }
        departed = slots.isEmpty ? nil : slots
        return self != before
    }

    /// The slot an item leaves in a section, from the sequence the section had before the move; nil when it isn't in it.
    private func slot(of key: String, in sequence: [String]) -> Slot? {
        guard let index = sequence.firstIndex(of: key) else { return nil }
        return Slot(
            index: index,
            after: Array(sequence[..<index].reversed().prefix(Slot.reach)),
            before: Array(sequence[(index + 1)...].prefix(Slot.reach))
        )
    }

    /// The Visible order with the items never assigned that are about to leave (`unlisted`: Visible by default, listed in no order)
    /// put where the bar draws them: after the nearest drawn predecessor already in the sequence, else before the nearest drawn
    /// successor. An item that isn't in `drawn` (it isn't known where it is) is left out, and so gets no slot.
    private func visibleSequence(including unlisted: [String], drawn: [String]) -> [String] {
        var sequence = order[.visible] ?? []
        let positions = Dictionary(drawn.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        for key in unlisted.filter({ positions[$0] != nil }).sorted(by: { (positions[$0] ?? 0) < (positions[$1] ?? 0) }) {
            let index = positions[key] ?? 0
            func position(of other: String) -> Int? { sequence.firstIndex(of: other) }
            if let after = drawn[..<index].reversed().lazy.compactMap(position(of:)).first {
                sequence.insert(key, at: after + 1)
            } else if let before = drawn[(index + 1)...].lazy.compactMap(position(of:)).first {
                sequence.insert(key, at: before)
            } else {
                sequence.append(key)
            }
        }
        return sequence
    }

    /// Where an item that comes back to the section it left goes: after the nearest member that preceded it and is still
    /// there, else before the nearest that followed it, else the end, which is also where an item new to the section goes.
    private func insertionIndex(of key: String, in members: [String], for section: MenuBarSectionName, slots: [String: [MenuBarSectionName: Slot]]) -> Int {
        guard let slot = slots[key]?[section] else { return members.count }
        for after in slot.after {
            if let index = members.firstIndex(of: after) { return index + 1 }
        }
        for before in slot.before {
            if let index = members.firstIndex(of: before) { return index }
        }
        return members.count
    }

    /// The record's keys that move with identifiers to section: those with no live item, of an app whose every live
    /// item moves and one of whose moving items is listed from the table as overflowed (listedOverflowed). That item
    /// is listed under its key's name, a second identity for one item, and the old one would keep its section and
    /// split the app; hiding is per app anyway. Never Apple's items (hidden one by one), Rebrab's own (own), or an
    /// item the user put in Always Hidden when the move is to Hidden.
    func strandedKeys(
        movingWith identifiers: [String],
        to section: MenuBarSectionName,
        live: [String],
        listedOverflowed: Set<String>,
        own: Set<String>
    ) -> [String] {
        let moving = Set(identifiers.map(Self.key)), liveKeys = Set(live.map(Self.key)), listed = Set(listedOverflowed.map(Self.key))
        let owner = { (key: String) -> String? in
            MenuBarItemTag.persistentIdentifierParts(key)?.namespace
        }
        let apps = Set(moving.intersection(listed).compactMap(owner)).filter { app in
            guard app != "null", app != SharedConstants.menuBarHostingBundleID, !own.contains(app) else { return false }
            return liveKeys.filter { owner($0) == app }.isSubset(of: moving)
        }
        return assignment.filter { key, assigned in
            !moving.contains(key) && !liveKeys.contains(key) && owner(key).map(apps.contains) == true
                && !(section == .hidden && assigned == .alwaysHidden)
        }.keys.sorted()
    }

    /// Sets a section's order. Identifiers assigned elsewhere are not moved
    /// here (membership changes go through setSection). Members of the section
    /// the new order leaves out keep their place after the listed ones, so a
    /// lane that omits an undrawn member does not unassign it.
    @discardableResult
    mutating func setOrder(_ identifiers: [String], for section: MenuBarSectionName) -> Bool {
        let before = self
        var seen = Set<String>()
        var listed: [String] = []
        for identifier in identifiers {
            let key = Self.key(identifier)
            guard seen.insert(key).inserted else { continue }
            switch assignment[key] {
            case section:
                listed.append(key)
            case nil:
                // An order names an item that was never assigned: it lives here now.
                assignment[key] = section
                listed.append(key)
            default:
                continue
            }
        }
        let omitted = (order[section] ?? []).filter { !seen.contains($0) && assignment[$0] == section }
        order[section] = listed + omitted
        return self != before
    }

    /// Reorders recorded members to match an observed order, section by
    /// section. Membership never changes: an observed order cannot move an item
    /// to another section, and unrecorded identifiers are ignored. Returns
    /// whether the order changed.
    @discardableResult
    mutating func adoptObserved(_ observed: [MenuBarSectionName: [String]]) -> Bool {
        let before = self
        for (section, identifiers) in observed {
            guard let recorded = order[section], !recorded.isEmpty else { continue }
            let recordedSet = Set(recorded)
            var seen = Set<String>()
            let observedMembers = identifiers.map(Self.key).filter { recordedSet.contains($0) && seen.insert($0).inserted }
            let observedSet = Set(observedMembers)
            var next = observedMembers.makeIterator()
            order[section] = recorded.map { observedSet.contains($0) ? (next.next() ?? $0) : $0 }
        }
        return self != before
    }

    /// Replaces the layout with a profile's: membership from sectionMap
    /// (identifier → section raw value) and order from itemOrder. An item
    /// listed in two sections keeps its first. Existing return slots survive a profile apply.
    mutating func applyProfile(sectionMap: [String: String], itemOrder: [String: [String]]) {
        var next = SectionLayoutRecord(departed: departed)
        for section in MenuBarSectionName.allCases {
            for identifier in itemOrder[section.rawValue] ?? [] {
                let key = Self.key(identifier)
                guard next.assignment[key] == nil else { continue }
                if let mapped = sectionMap[identifier].flatMap(MenuBarSectionName.init(rawValue:)), mapped != section { continue }
                next.assignment[key] = section
                next.order[section, default: []].append(key)
            }
        }
        for (identifier, raw) in sectionMap.sorted(by: { $0.key < $1.key }) {
            guard let section = MenuBarSectionName(rawValue: raw) else { continue }
            let key = Self.key(identifier)
            guard next.assignment[key] == nil else { continue }
            next.assignment[key] = section
            next.order[section, default: []].append(key)
        }
        self = next
    }

    /// Replaces the assignment. The Visible order survives for items still in
    /// Visible; other sections start from the assignment's own order.
    mutating func reset(to newAssignment: [String: MenuBarSectionName]) {
        var next = SectionLayoutRecord()
        let keyed = Dictionary(newAssignment.map { (Self.key($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        next.assignment = keyed
        let visibleKept = (order[.visible] ?? []).filter { keyed[$0] == .visible }
        next.order[.visible] = visibleKept
        for (key, section) in keyed.sorted(by: { $0.key < $1.key }) where !(next.order[section] ?? []).contains(key) {
            next.order[section, default: []].append(key)
        }
        self = next
    }

    /// Forgets an item entirely.
    mutating func remove(_ identifier: String) {
        let key = Self.key(identifier)
        departed?[key] = nil
        if departed?.isEmpty == true { departed = nil }
        guard let section = assignment.removeValue(forKey: key) else { return }
        order[section]?.removeAll { $0 == key }
    }

    /// An imported spacer can use another build's owner or an older title. Keep the chosen slot in its own section.
    mutating func unifySpacerKeys(_ obsolete: Set<String>, preferred: String?, current: String) {
        let keys = obsolete.union([current])
        let saved = preferred.flatMap { assignment[$0] }
        let slots = departed?[current] ?? obsolete.sorted().compactMap { departed?[$0] }.first
        for section in MenuBarSectionName.allCases {
            order[section] = order[section]?.compactMap { key in
                if key == preferred, section == saved { return current }
                return keys.contains(key) ? nil : key
            }
        }
        departed?[current] = slots
        for key in obsolete {
            assignment[key] = nil
            renameDepartedAnchors(from: key, to: current)
        }
        assignment[current] = saved
    }

    /// What `forget(_:)` took of one key, so `restore(_:)` can put it back as it was (#309's Forget Missing Items).
    struct Forgotten: Equatable, Sendable {
        let key: String
        let section: MenuBarSectionName
        /// Its place in its section's order before any of the keys forgotten with it left.
        let index: Int
        let departed: [MenuBarSectionName: Slot]?
    }

    /// Forgets keys as `remove(_:)` does, and returns what each held; a key that isn't assigned is skipped.
    mutating func forget(_ identifiers: Set<String>) -> [Forgotten] {
        let forgotten = Set(identifiers.map(Self.key)).sorted().compactMap { key -> Forgotten? in
            guard let section = assignment[key] else { return nil }
            return Forgotten(key: key, section: section, index: order[section]?.firstIndex(of: key) ?? 0, departed: departed?[key])
        }
        forgotten.forEach { remove($0.key) }
        return forgotten
    }

    /// Puts forgotten keys back in their sections, at their places in the order (lowest first, so each lands where it
    /// was), with their departed slots. A key assigned again since is left as it is now.
    mutating func restore(_ forgotten: [Forgotten]) {
        for item in forgotten.sorted(by: { $0.index < $1.index }) where assignment[item.key] == nil {
            assignment[item.key] = item.section
            var members = order[item.section] ?? []
            members.insert(item.key, at: min(item.index, members.count))
            order[item.section] = members
            if let slots = item.departed { departed = (departed ?? [:]).merging([item.key: slots]) { $1 } }
        }
    }

    /// The order as Thaw's saved section order stores it.
    var savedOrder: [String: [String]] {
        Dictionary(uniqueKeysWithValues: order.map { ($0.key.rawValue, $0.value) })
    }
}

// MARK: - A stand-in key merged into its app's own key (#296)

extension SectionLayoutRecord {
    /// Forgets standIn, a `<bundle>:Item-N` key proven to be the walk's placeholder for the one icon titled names
    /// (StandInMergeProof), in favour of titled. The app's recorded section wins:
    /// - titled recorded: standIn is removed, and titled keeps its section and slot;
    /// - titled unrecorded: it takes standIn's section. In a concealed section it takes standIn's slot; in Visible its drawn
    ///   place (`drawn`, the drawn items left to right, as `visibleSequence(including:drawn:)` works it out), else standIn's
    ///   slot, after standIn's nearest recorded predecessor.
    ///
    /// Other keys' departed anchors that name standIn name titled instead; standIn's own departed slots are dropped, not
    /// inherited. Returns whether anything changed.
    @discardableResult
    mutating func mergeStandIn(_ standIn: String, into titled: String, drawn: [String] = []) -> Bool {
        let before = self
        let standIn = Self.key(standIn), titled = Self.key(titled)
        guard standIn != titled, let section = assignment[standIn] else { return false }
        let slot = order[section]?.firstIndex(of: standIn)
        order[section]?.removeAll { $0 == standIn }
        assignment[standIn] = nil
        if assignment[titled] == nil {
            let drawn = drawn.map(Self.key)
            if section == .visible, drawn.contains(titled) {
                order[.visible] = visibleSequence(including: [titled], drawn: drawn)
            } else {
                var members = order[section] ?? []
                members.insert(titled, at: min(slot ?? members.count, members.count))
                order[section] = members
            }
            assignment[titled] = section
        }
        renameDepartedAnchors(from: standIn, to: titled)
        return self != before
    }

    /// Drops from's own departed slots, and names to instead of from in every other key's anchors, each anchor once.
    private nonisolated mutating func renameDepartedAnchors(from: String, to: String) {
        guard var slots = departed else { return }
        slots[from] = nil
        for (key, sections) in slots {
            for (section, slot) in sections {
                func renamed(_ anchors: [String]) -> [String] {
                    var seen = Set<String>()
                    return anchors.map { $0 == from ? to : $0 }.filter { $0 != key && seen.insert($0).inserted }
                }
                slots[key]?[section] = Slot(index: slot.index, after: renamed(slot.after), before: renamed(slot.before))
            }
        }
        departed = slots.isEmpty ? nil : slots
    }
}
