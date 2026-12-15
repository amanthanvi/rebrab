//
//  MechanismPositionStore+Overflow.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControl
import MenuBarControlCore
import MenuBarModel

// MARK: - macOS's overflow

extension MechanismPositionStore {
    /// What one read of MenuBarAgent's bar says about its overflow.
    nonisolated struct BarOverflow: Sendable {
        /// Keys the resolver places in the overflow, and on the bar.
        var overflowKeys: Set<ItemKey> = []
        var visibleKeys: Set<ItemKey> = []
        /// Processes with an item in the overflow the resolver couldn't key (an un-normalized table).
        var keylessOverflowPIDs: Set<pid_t> = []
        /// The right edge of the chevron, and the items drawn on this bar.
        var edge: CGFloat?
        var drawn: [DrawnItem] = []
        /// The frames MenuBarAgent gives the visible items of this bar, by key.
        var visibleFrames: [ItemKey: CGRect] = [:]
    }

    /// Overflowed, decided in this order:
    /// 1. its key is in the overflow: overflowed, whatever its bounds say;
    /// 2. its process has an item in the overflow the resolver couldn't key: overflowed (fails closed);
    /// 3. its key is on the bar: not overflowed, whatever its bounds say (they can come from another display);
    /// 4. otherwise, an item of its process is drawn at its place on this bar and its bounds sit left of the
    ///    chevron. A concealed item (a retained snapshot's bounds) is not drawn, so it is never overflowed.
    nonisolated static func isOverflowed(_ item: MenuBarItem, key: ItemKey?, on bar: BarOverflow) -> Bool {
        if let key, bar.overflowKeys.contains(key) { return true }
        if bar.keylessOverflowPIDs.contains(item.sourcePID ?? item.ownerPID) { return true }
        if let key, bar.visibleKeys.contains(key) { return false }
        return isDrawn(item, among: bar.drawn) && isInOverflow(item, edge: bar.edge)
    }

    /// Where item is: in macOS's overflow (isOverflowed), drawn on the bar, or hidden (not drawn at all).
    nonisolated static func place(of item: MenuBarItem, key: ItemKey?, on bar: BarOverflow) -> BarPlace {
        if isOverflowed(item, key: key, on: bar) { return .overflow }
        if let key, bar.visibleKeys.contains(key) { return .bar }
        return isDrawn(item, among: bar.drawn) ? .bar : .hidden
    }

    /// Whether an item of item's process is drawn at its place. The process is its source, when known: on macOS
    /// 26 and later every item's owner is Control Center. An item the edit's walk doesn't list isn't (WalkedScope),
    /// unless it is one of MenuBarAgent's own and this bar read still shows it (barStillShows): MenuBarAgent's
    /// answer to a walk can be partial, and a drawn system item without a key must stay a barrier.
    nonisolated static func isDrawn(_ item: MenuBarItem, among drawn: [DrawnItem]) -> Bool {
        if WalkedScope.isUnlisted(item) {
            return item.tag.namespace == .menuBarAgent && barStillShows(item, among: drawn)
        }
        let pid = item.sourcePID ?? item.ownerPID
        return drawn.contains { entry in
            entry.ownerPID == pid && entry.frame.minX <= item.bounds.midX && item.bounds.midX < entry.frame.maxX
        }
    }

    /// Whether the bar read still shows a system item a walk didn't list: an entry whose identifier is its title
    /// (raw, or a Chrono control's stable identity), or an entry of its process under its cached frame, unidentified,
    /// or identified as something the walk doesn't list (the item's stored name needn't be its bar identifier).
    nonisolated static func barStillShows(_ item: MenuBarItem, among drawn: [DrawnItem]) -> Bool {
        let pid = item.sourcePID ?? item.ownerPID
        return drawn.contains { entry in
            if let identifier = entry.identifier, entry.kind == .systemItem,
               identifier == item.tag.title || ChronoControlIdentity.stableIdentity(forAXIdentifier: identifier) == item.tag.title {
                return true
            }
            guard entry.ownerPID == pid, entry.frame.minX <= item.bounds.midX, item.bounds.midX < entry.frame.maxX else { return false }
            return entry.identifier.map { WalkedScope.listed?.listsSystemItem(titled: $0) != true } ?? true
        }
    }

    /// The right edge of macOS's overflow chevron on the snapshot's bar: items drawn left of it are collapsed
    /// into the overflow.
    nonisolated static func overflowEdge(of snapshot: MenuBarSnapshot) -> CGFloat? {
        barItems(of: snapshot).first { $0.kind == .overflowIndicator }?.frame.maxX
    }

    /// The items drawn on the snapshot's own bar (one display), so an edge and a frame always come from the same one.
    nonisolated static func barItems(of snapshot: MenuBarSnapshot) -> [DrawnItem] {
        guard let bar = snapshot.barFrame else { return snapshot.items }
        return snapshot.items.filter { $0.frame.midX >= bar.minX && $0.frame.midX <= bar.maxX }
    }

    /// Whether item is drawn left of the overflow chevron; false when there is none.
    nonisolated static func isInOverflow(_ item: MenuBarItem, edge: CGFloat?) -> Bool {
        guard let edge else { return false }
        return item.bounds.midX < edge
    }

    /// Ties are rare: MenuBarAgent rewrites drawn items' values to their real distances
    /// after many layouts (not all), and Rebrab writes distinct whole numbers.
    func breakTiedSiblingWeights(liveItems: [MenuBarItem]) -> [String] {
        guard let table = readTable() else { return [] }
        let ordered = MenuBarItem.sortByLeadingEdge(liveItems.filter { $0.isOnScreen && $0.bounds.width > 0 })
        let onBar = Set(writableKeys(of: ordered, in: table, peers: liveItems))
        let keyed = ordered.compactMap { item in resolve(item, in: table).map { (item, $0) } }.filter { onBar.contains($0.1) }
        let values = keyed.compactMap { table[$0.1] }
        guard Set(values).count < values.count else { return [] }
        let order = keyed.map(\.1).filter { !$0.isPinned }
        return write(.breakTiedWeights, rankScope: scope(liveItems, in: table, plus: order)) { current in
            try Self.orderChanges(order.filter { current[$0] != nil }, in: current, fixed: OrderWriteOrigin.unwritableKeys(in: current))
        }
    }
}

extension MechanismPositionStore.BarOverflow {
    nonisolated init(_ resolved: ResolvedBar, table: PositionTable, edge: CGFloat?, drawn: [DrawnItem]) {
        overflowKeys = Set(resolved.items.filter { $0.region == .overflow }.compactMap(\.key))
        visibleKeys = Set(resolved.items.filter { $0.region == .visible }.compactMap(\.key))
        keylessOverflowPIDs = Set(resolved.items.filter { $0.region == .overflow && $0.key == nil }.map(\.item.ownerPID))
        self.edge = edge
        self.drawn = drawn
        // The frames MenuBarAgent gives the visible items of this bar, by key.
        let onThisBar = Set(drawn.map(\.childIndex))
        let siblingIndex = BarOverflowSiblingIndex(resolved: resolved, table: table)
        visibleFrames = Dictionary(
            resolved.items.filter { $0.region == .visible && onThisBar.contains($0.item.childIndex) && !siblingIndex.mayBeSibling($0) }
                .compactMap { resolved in resolved.key.map { ($0, resolved.item.frame) } },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// Whether the key the resolver gave item may belong to a sibling, judged by its owner, not the item alone.
    /// - With as many table keys as drawn items the resolver pairs by rank, which holds once MenuBarAgent has drawn the
    ///   table's order. It is refused when an item on the bar has a table value another of the owner's keys shares: the
    ///   tie is broken by key name, which may have swapped them, and an exact match doesn't settle it.
    /// - With a different number, the resolver pairs by exact value, then nearest. A visible sibling without a key or
    ///   paired by nearest value, or an overflowed one with no place in the overflow chain, means MenuBarAgent hasn't
    ///   normalized the values (an item moved next to an unmoved sibling lands on that sibling's old value, and a sibling
    ///   pushed into the overflow breaks the chain), so even an exact match may be a sibling's: no frame for any of them.
    /// - Counts take the table's numeric entries, as the resolver does. The resolver's rank pairing also needs one process
    ///   per location; where several share the location a key names, `identityConflicts` leaves no certain key, so no
    ///   frame is looked up. (An owner whose keys sit at a second location only it claims isn't covered by that.)
    /// - Still not caught, until MenuBarAgent rewrites the values: the moment between a write and its redraw, an item
    ///   leaving to the right of same-width siblings, which then sit exactly on the old values one slot over, and a move
    ///   that lands an item on a sibling's old value while the displaced sibling lands on a stale key's. One read can't
    ///   tell these from a normalized bar; keeping an observation across reads is the follow-up.
    /// - Refused though correct: a sibling that MenuBarAgent rewrote onto a hidden item's stale value has two exact keys,
    ///   is left without one, and so refuses every frame of its owner for as long as the tie stands. This fails closed.
    nonisolated static func mayBeSibling(_ item: ResolvedItem, in resolved: ResolvedBar, table: PositionTable) -> Bool {
        BarOverflowSiblingIndex(resolved: resolved, table: table).mayBeSibling(item)
    }
}

/// Pre-indexed sibling and table-value lookup for repeated `BarOverflow.mayBeSibling` checks on one resolved bar.
nonisolated struct BarOverflowSiblingIndex: Sendable {
    private let statusSiblingsByPID: [Int32: [ResolvedItem]]
    private let valuesByLocation: [String: [Double]]

    init(resolved: ResolvedBar, table: PositionTable) {
        var byPID: [Int32: [ResolvedItem]] = [:]
        for entry in resolved.items where entry.item.kind == .statusItem {
            byPID[entry.item.ownerPID, default: []].append(entry)
        }
        statusSiblingsByPID = byPID
        var byLocation: [String: [Double]] = [:]
        for (rawKey, plistValue) in table.raw {
            guard let number = plistValue.number, case let .status(location, _) = ItemKey(rawKey) else { continue }
            byLocation[location, default: []].append(number)
        }
        valuesByLocation = byLocation
    }

    func mayBeSibling(_ item: ResolvedItem) -> Bool {
        let flagged = { (other: ResolvedItem) in
            other.ambiguities.contains { if case .valueMismatch = $0 { true } else { false } }
        }
        // Apple's items aren't rank-paired and get their certain keys by identifier; only a flagged one is doubted.
        guard item.item.kind != .systemItem else { return flagged(item) }
        let siblings = statusSiblingsByPID[item.item.ownerPID] ?? []
        var values: [Double] = []
        for candidate in item.item.locationCandidates {
            if let locValues = valuesByLocation[candidate] {
                values.append(contentsOf: locValues)
            }
        }
        if values.count == siblings.count {
            return siblings.contains { sibling in
                sibling.region == .visible && sibling.tableValue.map { value in values.count { $0 == value } > 1 } == true
            }
        }
        return siblings.contains { $0.region == .visible ? ($0.key == nil || flagged($0)) : $0.predictedValue == nil }
    }
}
