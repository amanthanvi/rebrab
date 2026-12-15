//
//  MechanismPositionStore+Plan.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarControl
import MenuBarControlCore
import MenuBarModel

/// What an order write plans with (ADR 0014, M1 notes): which items it orders, which of them it must not
/// change, and which places in the order a planned value must respect.
extension MechanismPositionStore {
    /// Where an item is on MenuBarAgent's bar.
    nonisolated enum BarPlace: Sendable {
        /// Drawn on the bar.
        case bar
        /// Collapsed into macOS's overflow (isOverflowed).
        case overflow
        /// Not drawn at all: concealed in a section, or an app outside /Applications while anything is hidden.
        case hidden
    }

    /// An order write's plan.
    struct OrderPlan {
        /// The keys it orders, in their desired order.
        var ordered: [ItemKey]
        /// Those of them it must not change: items in macOS's overflow, and hidden items, the user didn't move
        /// this edit (OverflowOrderPolicy).
        var fixed: Set<ItemKey>
        /// The keys of every item in the order whose place in it can be trusted, planned or not, in the desired
        /// order: what a planned value must not pass against the order (orderChanges).
        var members: [ItemKey]
        /// Whether an item in the order is drawn on the bar without a key its place can be read from (a system
        /// item the bar can't pin down, a second instance). A planned value could pass it unseen, so the plan
        /// places each moved key next to its neighbour instead of spreading (orderChanges).
        var hasUnknownMember = false
        /// The planned keys an explicit Layout edit named as moved (EditScope); empty for a profile switch, whose
        /// order is the profile's, and for an automatic pass. A kept run prefers the other keys (orderChanges).
        var moved: Set<ItemKey> = []
        /// The order's items whose place can be trusted, by place key, with nil for one drawn on the bar without
        /// a known key: where the plan can't see, so a moved key isn't placed past it (orderChanges).
        var sequence: [ItemKey?] = []
    }

    /// The keys of items, in their order, that an order write may move.
    func writableKeys(of items: [MenuBarItem], in table: PositionTable, peers: [MenuBarItem]) -> [ItemKey] {
        let plan = plannedKeys(of: items, in: table, peers: peers)
        return plan.ordered.filter { !plan.fixed.contains($0) }
    }

    /// The plan for putting items (an order, left to right) in the table.
    ///
    /// Items in macOS's overflow the user didn't move this edit are fixed, and stay in the plan as anchors so
    /// what did move is placed next to them. So are hidden items the user didn't move in an explicit Layout
    /// edit: Layout lists one at its retained snapshot's place, so next to drawn items the user didn't move that
    /// place is a guess, and it leaves the plan (neither kept nor moved). Among hidden items only (a concealed
    /// section's order, or one an item the user dropped in joins) their snapshots agree, and they stay as anchors. A profile switch writes hidden items: its order for them
    /// is the profile's. An automatic pass plans with Rebrab's own items only, rather than planning moves the
    /// write refuses.
    func plannedKeys(of items: [MenuBarItem], in table: PositionTable, peers: [MenuBarItem]) -> OrderPlan {
        let snapshot = barSnapshot()
        let batch = resolvedPlaces(among: items, in: table, peers: peers, snapshot: snapshot)
        let places = batch.places
        let placeKeys = batch.placeKeys
        let place = { (item: MenuBarItem) in places[item.uniqueIdentifier] ?? .overflow }
        let plannedIndices = items.indices.filter { OrderWriteOrigin.mayPlan(items[$0]) }
        let fixedIndices = plannedIndices.filter { idx in
            let item = items[idx]
            return !OverflowOrderPolicy.mayWrite(item, isInOverflow: place(item) == .overflow)
                || (place(item) == .hidden && !OverflowOrderPolicy.mayWriteHidden(item))
        }
        let fixedIDs = Set(fixedIndices.map { items[$0].uniqueIdentifier })
        let isGuess = { (item: MenuBarItem) in place(item) == .hidden && !OverflowOrderPolicy.isHiddenPlaceKnown(item) }
        let drawsAny = plannedIndices.contains { idx in
            let item = items[idx]
            return place(item) != .hidden && !OverflowOrderPolicy.isMoved(item)
        }
        let orderingIndices = plannedIndices.filter { idx in
            let item = items[idx]
            return !(drawsAny && isGuess(item) && fixedIDs.contains(item.uniqueIdentifier))
        }
        var seen = Set<ItemKey>()
        let members = zip(items, placeKeys).filter { !isGuess($0.0) }.compactMap(\.1).filter { seen.insert($0).inserted }
        let movedIndices = ExplicitLayoutEdit.isActive && ProfileOrderScope.apple == nil
            ? orderingIndices.filter { OverflowOrderPolicy.isMoved(items[$0]) }
            : []
        let writable = { (indices: [Int]) -> [ItemKey] in
            if peers.isEmpty { return self.keys(of: indices.map { items[$0] }, in: table, peers: peers) }
            guard snapshot != nil else { return [] }
            var unique = Set<ItemKey>()
            return indices.compactMap { batch.certain[$0] }.filter { unique.insert($0).inserted }
        }
        return OrderPlan(
            ordered: writable(orderingIndices),
            fixed: Set(writable(fixedIndices)),
            members: members,
            hasUnknownMember: zip(items, placeKeys).contains { Self.isUnknown($0.0, key: $0.1, place: place($0.0)) },
            moved: Set(writable(movedIndices)),
            sequence: zip(items, placeKeys).filter { !isGuess($0.0) && ($0.1 != nil || Self.isUnknown($0.0, key: nil, place: place($0.0))) }.map(\.1)
        )
    }

    /// Whether item is drawn on the bar with a table row its key can't be read for: a Live Activity pill or a
    /// pinned Control Center control has no row to pass, so neither counts.
    nonisolated static func isUnknown(_ item: MenuBarItem, key: ItemKey?, place: BarPlace) -> Bool {
        key == nil && place == .bar && !item.tag.isLiveActivityPill && !item.tag.isPinnedControlCenterControl
    }

    /// The identifiers of the items macOS has collapsed into its overflow (isOverflowed). Without a bar read
    /// it fails closed: every item counts as overflowed, so only what the user moved is writable.
    func overflowedIdentifiers(among items: [MenuBarItem], in table: PositionTable, peers: [MenuBarItem]) -> Set<String> {
        Set(barPlaces(among: items, in: table, peers: peers).filter { $0.value == .overflow }.keys)
    }

    /// MB-SEC-041's look at a Visible arrival, from one table read and one bar read: whether the icon and its anchor each
    /// have a certain key, and whether either is in macOS's overflow. Without a bar read the overflow can't be told: barRead
    /// is false, and the placement places nothing (it fails closed).
    func arrivalReadiness(of icon: MenuBarItem, anchor: MenuBarItem, peers: [MenuBarItem]) -> ArrivalPlacement.Readiness {
        guard let table = readTable() else { return .unknown }
        let snapshot = barSnapshot()
        let overflowed = snapshot == nil ? [] : overflowedIdentifiers(among: [icon, anchor], in: table, peers: peers)
        return ArrivalPlacement.Readiness(
            iconKeyed: resolve(icon, in: table, peers: peers, forWriting: false, snapshot: snapshot) != nil,
            anchorKeyed: resolve(anchor, in: table, peers: peers, forWriting: false, snapshot: snapshot) != nil,
            iconInOverflow: overflowed.contains(icon.uniqueIdentifier),
            anchorInOverflow: overflowed.contains(anchor.uniqueIdentifier),
            barRead: snapshot != nil
        )
    }

    /// Where each item is on the bar, by identifier: by its place key (an Item-N key included), else by its
    /// bounds (isDrawn). Without a bar read every item counts as overflowed.
    func barPlaces(among items: [MenuBarItem], in table: PositionTable, peers: [MenuBarItem]) -> [String: BarPlace] {
        guard let snapshot = barSnapshot() else {
            return Dictionary(items.map { ($0.uniqueIdentifier, BarPlace.overflow) }, uniquingKeysWith: { first, _ in first })
        }
        return resolvedPlaces(among: items, in: table, peers: peers, snapshot: snapshot).places
    }

    /// Resolves `items` once against `snapshot` and `table`, sharing one `ItemResolver.resolve` pass across system items and `BarOverflow`.
    private func resolvedPlaces(
        among items: [MenuBarItem],
        in table: PositionTable,
        peers: [MenuBarItem],
        snapshot: MenuBarSnapshot?
    ) -> (certain: [ItemKey?], placeKeys: [ItemKey?], places: [String: BarPlace]) {
        let resolved = snapshot.map { ItemResolver.resolve($0, table: table) }
        let certain = items.map { resolve($0, in: table, peers: peers, forWriting: false, snapshot: snapshot, bar: resolved) }
        let placeKeys = zip(items, certain).map { placeKey(of: $0, in: table, certain: $1, snapshot: snapshot) }
        let places: [String: BarPlace]
        if let snapshot, let resolved {
            let bar = BarOverflow(resolved, table: table, edge: Self.overflowEdge(of: snapshot), drawn: Self.barItems(of: snapshot))
            places = Dictionary(
                zip(items, placeKeys).map { ($0.uniqueIdentifier, Self.place(of: $0, key: $1, on: bar)) },
                uniquingKeysWith: { first, _ in first }
            )
        } else {
            places = Dictionary(items.map { ($0.uniqueIdentifier, BarPlace.overflow) }, uniquingKeysWith: { first, _ in first })
        }
        return (certain, placeKeys, places)
    }

    /// The key that holds item's place in the table, certain or not. An app's item whose key can't be written
    /// for certain (an Item-N key of an app with several) still has a place there that an order must respect. A
    /// system item has one only when the bar matches it exactly (resolve): the nearest value can be another
    /// module's key. Nil for a second instance, which has no key of its own. An item paired by position that the
    /// edit's walk doesn't list has its title from the cache, which can read as a sibling's key: it keeps that key only
    /// where the name can't be a sibling's (unlistedNameHolds), so an overflowed Item-N item still anchors the order.
    func placeKey(of item: MenuBarItem, in table: PositionTable, peers: [MenuBarItem]) -> ItemKey? {
        let snapshot = barSnapshot()
        return placeKey(of: item, in: table, certain: resolve(item, in: table, peers: peers, forWriting: false, snapshot: snapshot), snapshot: snapshot)
    }

    /// The same, from the certain key already resolved for item (nil when none is).
    func placeKey(of item: MenuBarItem, in table: PositionTable, certain: ItemKey?) -> ItemKey? {
        placeKey(of: item, in: table, certain: certain, snapshot: barSnapshot())
    }

    func placeKey(of item: MenuBarItem, in table: PositionTable, certain: ItemKey?, snapshot: MenuBarSnapshot?) -> ItemKey? {
        if let key = certain { return key }
        guard item.tag.namespace != .menuBarAgent, item.tag.instanceIndex == 0,
              let key = Self.locationCandidates(for: item).map({ ItemKey.status(location: $0, name: item.tag.title) }).first(where: { table[$0] != nil })
        else { return nil }
        guard WalkedScope.isUnlisted(item), Self.pairsByPosition(item, in: table) else { return key }
        return snapshot.map { unlistedNameHolds(key, of: item, in: table, snapshot: $0) } == true ? key : nil
    }

    /// Pins `snapshot` with a stable timestamp for the duration of `body` so batch resolutions reuse one unnamed-item pass.
    func withPinnedSnapshot<T>(_ snapshot: MenuBarSnapshot, body: () -> T) -> T {
        let outerPinned = unnamed.pinned
        let outerPinnedAt = unnamed.pinnedAt
        unnamed.pinned = snapshot
        unnamed.pinnedAt = ContinuousClock.now
        defer {
            unnamed.pinned = outerPinned
            unnamed.pinnedAt = outerPinnedAt
        }
        return body()
    }

    /// Resolves one item's unnamed mapping: uses the edit's cached batch when pinned, or pairs only its own location when read-only.
    func resolvedUnnamedMapping(
        at locations: [String],
        snapshot: MenuBarSnapshot,
        table: PositionTable
    ) -> (location: String, mapping: UnnamedItems.Mapping)? {
        if unnamed.pinned != nil {
            let mappings = unnamedMappings(snapshot: snapshot, table: table)
            guard let location = locations.first(where: { mappings[$0] != nil }), let mapping = mappings[location] else { return nil }
            return (location, mapping)
        }
        guard let location = locations.first(where: { table.hasStatusKey(at: $0) }) else { return nil }
        let mapping = UnnamedItems.mapping(
            at: location,
            snapshot: snapshot,
            table: table,
            previous: unnamed.observations[location],
            now: .now
        )
        return (location, mapping)
    }
}
