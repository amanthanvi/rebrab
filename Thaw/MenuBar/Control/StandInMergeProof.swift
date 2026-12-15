//
//  StandInMergeProof.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarControlCore
import MenuBarModel

/// #296: when the section record's `<bundle>:Item-N` key (S) and the app's other record key (T) are one icon.
///
/// macOS gives no Accessibility items for an app whose only item it has folded, so the walk lists a stand-in for it
/// (DrawnOnlyItems), named `Item-0` unless Layout's saved order holds exactly one title for the app. A commit made while
/// the app was folded records that name; once the icon is drawn under its own title and moved, the record holds two keys
/// for one icon, the plan sees a split app and keeps it shown, and the saved order's two titles name every later fold
/// `Item-0` again. The merge (RebrabSectionController+StandInMerge) forgets S once this proves the two are one icon.
///
/// The proof counts in the order table's own domain, never comparing names: the record's names come from Accessibility,
/// the table's from autosave names (or `Item-N` for an item with none), and the two need not agree. Every one of these
/// holds, on one read of the bar and the table:
/// - **(a)** the pass's walked items (before rebucket adds retained snapshots) hold exactly one item of the app, T, with
///   a title that isn't `Item-N` (and isn't the volatile-title placeholder `Item`);
/// - **(b)** the read draws exactly one status entry for the app, across every process, and it is T's process's
///   (`sourcePID ?? ownerPID`); exactly one running process has the app's bundle; the entry is on the cache's display;
/// - **(c)** the table holds exactly one key, of any name (`Item-N` included), across that entry's location candidates:
///   macOS writes a key for every item an app has created, so a second key means a second real item. Zero keys refuses
///   too: macOS writes a new item's key 7 to 25 s after the item first appears;
/// - **(d)** `UnnamedItems.mapping` pairs that entry with that key, and `ItemResolver.identityConflicts` is empty;
/// - **(e)** the record holds S, an `Item-N` key of the app (any N: it counts every item the app has created), and no key
///   of the app but S and T;
/// - **(f)** the read is at most `maximumAge` old (the caller also binds it to the pass), with a snapshot and a table;
/// - **(g)** not an Apple bundle (`com.apple.*`, MenuBarAgent's hosted items included), not Rebrab's own, not a
///   multiline-status app's (the OneDrive class), not a control item.
///
/// **The folded form** proves the same for an app whose one icon stays folded: its only walked item is the walk's
/// stand-in S (`StandInTableIdentity.isStandIn`), the read draws exactly one entry for it, in macOS's overflow
/// (`ItemResolver.isInOverflow`), with one table key and no identity conflict (no pairing: an overflowed entry has no
/// order), and T is assigned and is the app's only other record key. Then T keeps its section and the next walk names
/// the stand-in T.
///
/// **Known limit:** a hidden or removed item's key stays in the table, so an app that has ever had a second item shows
/// two keys at its location for good, and the proof refuses it: such an app is never merged, which is safe.
nonisolated enum StandInMergeProof {
    /// How old the read may be.
    static let maximumAge: Duration = .seconds(1)

    /// One proven pair: the record's stand-in key S and the app's own key T, both canonical.
    struct Candidate: Hashable, Sendable {
        let bundleID: String
        let standIn: String
        let titled: String
        let folded: Bool
    }

    /// One read of the bar and the table, and what it's judged against.
    struct Facts {
        var snapshot: MenuBarSnapshot?
        var table: PositionTable?
        /// How old the read is.
        var age: Duration
        /// The bounds of the cache's display; nil when the cache names none.
        var display: CGRect?
        /// The running apps as the pass read them; nil when unknown.
        var running: RunningApplicationSnapshot?
    }

    /// Every app the facts prove a pair for, by bundle ID.
    static func candidates(walked: [MenuBarItem], record: SectionLayoutRecord, facts: Facts, own: Set<String>) -> [Candidate] {
        guard facts.age <= maximumAge, let snapshot = facts.snapshot, let table = facts.table, let display = facts.display,
              let running = facts.running
        else { return [] }
        let apps = Dictionary(grouping: walked.filter { !$0.isControlItem }) { $0.tag.namespace.bundleIdentifier ?? "" }
        return apps.compactMap { bundleID, items -> Candidate? in
            guard !bundleID.isEmpty, items.count == 1, let item = items.first, isEligible(item, bundleID: bundleID, own: own),
                  let pair = pair(walked: item, bundleID: bundleID, record: record),
                  let entry = drawnEntry(of: item, bundleID: bundleID, snapshot: snapshot, running: running, display: display),
                  isOneKey(entry, folded: pair.folded, snapshot: snapshot, table: table)
            else { return nil }
            return pair
        }.sorted { $0.bundleID < $1.bundleID }
    }

    /// (g): not Apple's, Rebrab's own, a multiline-status app's or MenuBarAgent's.
    static func isEligible(_ item: MenuBarItem, bundleID: String, own: Set<String>) -> Bool {
        item.tag.namespace != .thaw && item.tag.namespace != .menuBarAgent && isEligible(bundleID: bundleID, own: own)
    }

    /// (g) by bundle alone (#309's UntitledKeyDrift judges record keys, not an item): not Apple's, MenuBarAgent's,
    /// Rebrab's own or a multiline-status app's.
    static func isEligible(bundleID: String, own: Set<String>) -> Bool {
        !bundleID.isEmpty && bundleID != SharedConstants.menuBarHostingBundleID && bundleID != ThawMenuBarIdentity.bundleIdentifier
            && !SharedConstants.isAppleBundleIdentifier(bundleID) && !own.contains(bundleID) && !MenuBarItemTag.hasMultilineStatusTitles(bundleID)
    }

    /// (a) and (e): S and T from the walked item and the record. The walked item is T, or in the folded form the walk's
    /// stand-in S, whose T is then the app's one other record key, assigned.
    static func pair(walked item: MenuBarItem, bundleID: String, record: SectionLayoutRecord) -> Candidate? {
        let keys = Set(record.assignment.keys.filter { MenuBarItemTag.persistentIdentifierParts($0)?.namespace == bundleID })
        let folded = StandInTableIdentity.isStandIn(item)
        let walked = item.canonicalIdentifier
        let others = keys.subtracting([walked])
        guard others.count == 1, let other = others.first else { return nil }
        let standIn = folded ? walked : other, titled = folded ? other : walked
        guard keys.contains(standIn), isGeneric(standIn), !isGeneric(titled), title(of: titled) != MenuBarItemTag.volatileTitlePlaceholder,
              !folded || record.assignedSection(of: titled) != nil
        else { return nil }
        return Candidate(bundleID: bundleID, standIn: standIn, titled: titled, folded: folded)
    }

    /// (b): the read's one status entry for the app, of the walked item's process, on the display; nil otherwise.
    static func drawnEntry(
        of item: MenuBarItem,
        bundleID: String,
        snapshot: MenuBarSnapshot,
        running: RunningApplicationSnapshot,
        display: CGRect
    ) -> DrawnItem? {
        let pid = item.sourcePID ?? item.ownerPID
        let entries = snapshot.items.filter { $0.kind == .statusItem && ($0.bundleID == bundleID || $0.ownerPID == pid) }
        let processes = Set(running.bundleIdentifiersByPID.filter { $0.value == bundleID }.keys)
        guard entries.count == 1, let entry = entries.first, entry.ownerPID == pid, processes == [pid],
              display.contains(CGPoint(x: entry.frame.midX, y: entry.frame.midY))
        else { return nil }
        return entry
    }

    /// (c) and (d), or the folded form's: one key at the entry's locations, no identity conflict, and the entry paired
    /// with it (drawn), or folded in macOS's overflow.
    static func isOneKey(_ entry: DrawnItem, folded: Bool, snapshot: MenuBarSnapshot, table: PositionTable) -> Bool {
        let candidates = entry.locationCandidates
        let keys = table.keys.filter { $0.location.map(candidates.contains) == true }
        guard keys.count == 1, let key = keys.first,
              ItemResolver.identityConflicts(of: key, table: table, snapshot: snapshot).isEmpty
        else { return false }
        guard !folded else { return ItemResolver.isInOverflow(entry, of: snapshot) }
        guard let location = key.location else { return false }
        let mapping = UnnamedItems.mapping(at: location, snapshot: snapshot, table: table)
        return mapping.refusal == nil && mapping.keys[entry.childIndex] == key
    }

    /// Whether a record key's title is `Item-N`.
    static func isGeneric(_ key: String) -> Bool {
        MenuBarItemTag.isGenericItemTitle(title(of: key))
    }

    private static func title(of key: String) -> String? {
        MenuBarItemTag.persistentIdentifierParts(key)?.title
    }
}
