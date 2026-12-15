//
//  UntitledKeyDrift.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarControlCore
import MenuBarModel

/// #309: the record's `<bundle>:Item-K` keys that no item of a fully walked app wears.
///
/// The walk names an app's untitled items `Item-0`, `Item-1`, … in the order of its untitled children with a frame
/// (MenuBarItemAXProvider.collectApp), so when the app removes, hides or adds an untitled item, or one of its items gains or
/// loses a title, the names shift: a record key `Item-K` then gives its section to whichever item wears that name now. Rebrab
/// can't tell untitled items apart, so it doesn't repair that. It only finds the keys no item wears, so Layout can say the
/// app's items changed (UntitledDriftNotice), lists no tile for them (`withheldFromPublication`), and lets the user forget
/// them (`forgetMissingUntitledItems`). It changes nothing on its own: not the record, not the plan.
///
/// An app is judged only on a complete walk, on one read of the bar at most `StandInMergeProof.maximumAge` old:
/// - it is eligible as #296's (g) (`StandInMergeProof.isEligible(bundleID:own:)`) and has two or more `Item-K` record keys;
/// - exactly one running process has its bundle;
/// - the read draws at least one status entry for it (an app Rebrab hides draws none and walks none, and would otherwise
///   have every key unworn), every one on the cache's display and none in macOS's overflow;
/// - every entry is one walked item's (`MechanismPositionStore.isDrawnEntry`), titled ones included, and every walked item
///   of the app is one entry's.
///
/// With m the walk's untitled items, the walk wears exactly `Item-0` … `Item-(m-1)`, so a record key `Item-K` with K ≥ m is
/// unworn. A pure permutation (names that swap with no item gone) leaves no key unworn, and isn't found.
nonisolated enum UntitledKeyDrift {
    /// The passes in a row an app's unworn keys must be the same in before it is held drifted.
    static let passes = 2

    /// Every judged app's unworn record keys, by bundle ID; an app with none isn't listed.
    static func find(walked: [MenuBarItem], record: SectionLayoutRecord, facts: StandInMergeProof.Facts, own: Set<String>) -> [String: Set<String>] {
        guard facts.age <= StandInMergeProof.maximumAge, let snapshot = facts.snapshot, let display = facts.display,
              let running = facts.running
        else { return [:] }
        var found: [String: Set<String>] = [:]
        for (bundleID, keys) in untitledKeys(in: record) where keys.count >= 2 && StandInMergeProof.isEligible(bundleID: bundleID, own: own) {
            guard let worn = untitledCount(of: bundleID, walked: walked, snapshot: snapshot, running: running, display: display) else {
                continue
            }
            let unworn = Set(keys.filter { (index(of: $0) ?? -1) >= worn })
            if !unworn.isEmpty { found[bundleID] = unworn }
        }
        return found
    }

    /// The record's `Item-K` keys, by their namespace.
    static func untitledKeys(in record: SectionLayoutRecord) -> [String: [String]] {
        var keys: [String: [String]] = [:]
        for key in record.assignment.keys {
            guard let parts = MenuBarItemTag.persistentIdentifierParts(key), MenuBarItemTag.isGenericItemTitle(parts.title) else { continue }
            keys[parts.namespace, default: []].append(key)
        }
        return keys
    }

    /// K of a key `<namespace>:Item-K`.
    static func index(of key: String) -> Int? {
        MenuBarItemTag.persistentIdentifierParts(key).flatMap { Int($0.title.dropFirst("Item-".count)) }
    }

    /// The app's walked untitled items on a complete walk (above), or nil when the walk isn't complete.
    static func untitledCount(
        of bundleID: String,
        walked: [MenuBarItem],
        snapshot: MenuBarSnapshot,
        running: RunningApplicationSnapshot,
        display: CGRect
    ) -> Int? {
        let processes = Set(running.bundleIdentifiersByPID.filter { $0.value == bundleID }.keys)
        guard processes.count == 1, let pid = processes.first else { return nil }
        let items = walked.filter { !$0.isControlItem && $0.tag.namespace.bundleIdentifier == bundleID }
        let entries = snapshot.items.filter { $0.kind == .statusItem && ($0.bundleID == bundleID || $0.ownerPID == pid) }
        guard !entries.isEmpty,
              entries.allSatisfy({ display.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) && !ItemResolver.isInOverflow($0, of: snapshot) }),
              entries.allSatisfy({ entry in items.count(where: { MechanismPositionStore.isDrawnEntry(entry, of: $0) }) == 1 }),
              items.allSatisfy({ item in entries.count(where: { MechanismPositionStore.isDrawnEntry($0, of: item) }) == 1 })
        else { return nil }
        return items.count(where: { MenuBarItemTag.isGenericItemTitle($0.tag.title) })
    }

    /// Whether Layout tells the user about a drifted app: only when its `Item-K` keys sit in two or more sections, the one
    /// case where an item taking another's name changes where it is.
    static func needsNotice(_ bundleID: String, record: SectionLayoutRecord) -> Bool {
        Set((untitledKeys(in: record)[bundleID] ?? []).compactMap(record.assignedSection(of:))).count >= 2
    }
}

/// What the controller keeps of the detector between passes, in memory only.
struct UntitledKeyDriftState {
    /// An app's unworn keys and how many passes in a row they have been the same, up to `UntitledKeyDrift.passes`.
    struct Held: Equatable {
        let unworn: Set<String>
        let passes: Int
    }

    private(set) var held: [String: Held] = [:]
    /// Tells Layout which apps to name (UntitledDriftNotice), by bundle ID; nil outside a live session.
    var publish: (@MainActor (Set<String>) -> Void)?
    /// What was last published, so an unchanged pass publishes nothing.
    var published: Set<String> = []

    /// The apps held drifted, with their unworn keys.
    var drifted: [String: Set<String>] {
        held.filter { $0.value.passes >= UntitledKeyDrift.passes }.mapValues(\.unworn)
    }

    /// Takes one judged pass: an app found with the same unworn keys as before counts another pass; any other app starts
    /// again or is dropped.
    mutating func note(_ found: [String: Set<String>]) {
        held = found.reduce(into: [:]) { next, entry in
            let before = held[entry.key].flatMap { $0.unworn == entry.value ? $0.passes : nil } ?? 0
            next[entry.key] = Held(unworn: entry.value, passes: min(before + 1, UntitledKeyDrift.passes))
        }
    }

    /// Forgets one app, as after its keys were forgotten.
    mutating func clear(_ bundleID: String) {
        held[bundleID] = nil
    }
}
