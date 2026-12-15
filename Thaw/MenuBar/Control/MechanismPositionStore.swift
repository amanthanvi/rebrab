//
//  MechanismPositionStore.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControl
import MenuBarControlCore
import MenuBarModel

/// MenuBarAgent's layout table through MenuBarControl's journaled writer (ADR
/// 0014, Decision 3, Writer and Order).
///
/// Every write holds the cross-process mechanism lock from its first read to
/// its read-back, plans from that read, re-plans when a key it is not moving
/// changed rank, and changes only the entries it names: values of entries it
/// does not move, half points included, are written back exactly. The lock is
/// released before Accessibility confirmation, which the caller does.
///
/// Ambiguous keys are never moved: an Item-N key when the app has several,
/// a location two processes share, or an item whose key cannot be told apart
/// from a sibling's. A respace may shift one keeping its rank, never past another
/// key. A key the writer running now may not write counts as fixed, so a plan
/// that would change it is refused rather than trimmed (OrderWriteOrigin.mayWriteNow).
/// Under a swap's landing that is every key but the arriving items', and a plan
/// that still changes another is refused whole (SwapWriteScope).
@MainActor
final class MechanismPositionStore: MenuBarPositionStoring {
    let mechanism: MenuBarMechanism
    let diagLog = DiagLog(category: "MechanismPositionStore")
    var absence = AbsenceLedger()
    /// The last bar read that listed items: when it started (`at`, which the 1 s and 400 ms limits go by) and when it ended.
    var snapshotCache: (at: ContinuousClock.Instant, snapshot: MenuBarSnapshot, endedAt: ContinuousClock.Instant)?
    /// Whether the last bar read listed nothing (barSnapshot), as an auto-hidden bar's does.
    var lastReadWasEmpty = false
    /// When Layout was last told that the bar is hidden, so an edit that writes several times tells it once.
    var hiddenBarRefusedAt: ContinuousClock.Instant?
    /// The overflow answer's own reads, off the main actor (warmBarRead).
    var overflowRead = OverflowReadState()
    /// How apps' items pair with their keys (UnnamedItems), read by read.
    var unnamed = UnnamedPairing()

    init(mechanism: MenuBarMechanism) {
        self.mechanism = mechanism
    }

    private var table: PositionTableStore {
        mechanism.control.table
    }

    // MARK: Reading

    func readTable() -> PositionTable? {
        guard mechanism.canReadTable else { return nil }
        do {
            return try mechanism.withAccess(.table) { try table.read() }
        } catch {
            diagLog.debug("Table read refused: \(Self.errorSummary(error))")
            return nil
        }
    }

    /// The table's values rounded to whole points: a read-only view.
    static func intView(_ table: PositionTable?) -> [String: Int] {
        guard let table else { return [:] }
        return table.raw.compactMapValues { value in value.number.map { Int($0.rounded()) } }
    }

    func currentPositions() -> [String: Int] {
        Self.intView(readTable())
    }

    func readPositions() -> [String: Int] {
        currentPositions()
    }

    func readRawPositions() -> [String: Double] {
        readTable()?.raw.compactMapValues(\.number) ?? [:]
    }

    func positionsDomainIsAccessible() -> Bool {
        mechanism.canReadTable && readTable() != nil
    }

    func resolveKey(
        for item: MenuBarItem,
        existingKeys: [String],
        positions: [String: Int],
        liveItems: [MenuBarItem]
    ) -> String? {
        // When this store can't read the table, the caller's own reading of it (its keys and their values) answers:
        // never a made-up table of zeros, which would mislead the pairing. With neither, nothing resolves.
        let table = readTable() ?? Self.table(keys: existingKeys, positions: positions)
        guard !table.raw.isEmpty else { return nil }
        return resolve(item, in: table, peers: liveItems, forWriting: false)?.rawValue
    }

    /// A table of the keys a caller read, with their values; a key without one is left out.
    nonisolated static func table(keys: [String], positions: [String: Int]) -> PositionTable {
        PositionTable(raw: Dictionary(keys.compactMap { key in positions[key].map { (key, PlistValue.real(Double($0))) } }, uniquingKeysWith: { first, _ in first }))
    }

    func parseStatusKey(_ key: String) -> PositionStatusKey? {
        guard case let .status(location, name) = ItemKey(key) else { return nil }
        return PositionStatusKey(owner: location, identifier: name)
    }

    /// Rebrab never parks items at special weights: hiding is per app.
    func isParkedWeight(_: Int) -> Bool {
        false
    }

    /// The keys of items, in their order, dropping items with no certain key.
    func keys(of items: [MenuBarItem], in table: PositionTable, peers: [MenuBarItem] = []) -> [ItemKey] {
        var seen = Set<ItemKey>()
        let peers = peers.isEmpty ? items : peers
        return items.compactMap { resolve($0, in: table, peers: peers) }.filter { seen.insert($0).inserted }
    }

    /// The keys the drawn peers resolve to, plus the pinned entries: what a
    /// move's neighbours are taken among.
    func scope(_ liveItems: [MenuBarItem], in table: PositionTable, plus extra: [ItemKey]) -> Set<ItemKey> {
        Set(keys(of: liveItems, in: table)).union(extra).union(table.keys.filter(\.isPinned))
    }

    func move(
        item: MenuBarItem,
        to destination: MoveDestination,
        liveItems: [MenuBarItem],
        experimentalSystemItemHiding _: Bool
    ) -> Bool {
        guard OrderWriteOrigin.mayPlan(item) else {
            diagLog.debug("move: skipped, an automatic pass moves only Rebrab's own items")
            return false
        }
        return editing(targets: [item, destination.targetItem], failed: false, attempt: {
            moveOnce(item: item, to: destination, liveItems: liveItems)
        })
    }

    private func moveOnce(item: MenuBarItem, to destination: MoveDestination, liveItems: [MenuBarItem]) -> Bool {
        guard let table = readTable() else { return false }
        guard let key = resolve(item, in: table, peers: liveItems),
              let anchor = resolve(destination.targetItem, in: table, peers: liveItems),
              key != anchor
        else {
            diagLog.debug("move: no certain key for item or anchor")
            reportUnnamedRefusals(for: [item, destination.targetItem], in: table, peers: liveItems)
            return false
        }
        guard OverflowOrderPolicy.mayWrite(item, isInOverflow: !overflowedIdentifiers(among: [item], in: table, peers: liveItems).isEmpty) else {
            diagLog.debug("move: skipped, item is in macOS's overflow and not moved by the user")
            return false
        }
        let placement: Placement = destination.isRightward ? .after : .before
        let stamps = unnamed.stamps(for: [key, anchor])
        let present = liveItems.isEmpty ? nil : scope(liveItems, in: table, plus: [key, anchor])
        let arriving = { self.swapArrivingKeys([item], in: $0, peers: liveItems) }
        let written = write(.move(placement), requested: [key], rankScope: present, arriving: arriving) { current in
            try requireUnrenumbered(stamps, in: current)
            return try Self.refusingUnwritable(PositionPlanner.move(key, placement, anchor, in: current, present: present))
        }
        // Already in place counts as fulfilled; the caller confirms through AX.
        return !written.isEmpty || (try? PositionPlanner.move(key, placement, anchor, in: table, present: present))?.isEmpty == true
    }

    func applyOrder(
        desiredOrder: [String],
        liveItems: [MenuBarItem],
        experimentalSystemItemHiding _: Bool
    ) -> [String] {
        let byIdentifier = Dictionary(liveItems.map { ($0.uniqueIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        let items = desiredOrder.compactMap { byIdentifier[$0] }
        return editing(targets: OverflowOrderPolicy.editTargets(of: items), failed: [], attempt: {
            applyOrderOnce(items, liveItems: liveItems)
        })
    }

    private func applyOrderOnce(_ items: [MenuBarItem], liveItems: [MenuBarItem]) -> [String] {
        guard let table = readTable(), driftPlanHolds(items, in: table, peers: liveItems) else { return [] }
        // Unmoved overflowed items stay in the plan as fixed anchors, so a moved item lands next to them; unmoved
        // hidden items are fixed too (plannedKeys).
        let plan = plannedKeys(of: items, in: table, peers: liveItems)
        reportUnnamedRefusals(for: items.filter(OverflowOrderPolicy.isMoved), in: table, peers: liveItems)
        let ordered = plan.ordered.filter { !$0.isPinned }
        // The members a planned value mustn't pass were paired too, and checked under the lock as the plan's keys.
        let stamps = unnamed.stamps(for: ordered + plan.members)
        guard ordered.count > 1, ordered.contains(where: { !plan.fixed.contains($0) }) else { return [] }
        // Read back by rank among the drawn peers, as a move is: MenuBarAgent renormalizes landed values.
        let present = scope(liveItems, in: table, plus: ordered)
        // A pairing that no longer holds under the lock refuses the whole order, with no retry: the caller retries
        // only an app that refused as settling (SettledEdit). The user's next edit pairs from a fresh walk.
        let arriving = { self.swapArrivingKeys(items, in: $0, peers: liveItems) }
        return write(.orderItems(count: ordered.count), requested: ordered.filter { !plan.fixed.contains($0) }, rankScope: present, arriving: arriving) { current in
            try requireUnrenumbered(stamps, in: current)
            return try driftCheckedChanges(for: plan, ordered: ordered, in: current, peers: liveItems)
        }
    }

    func respaceOrder(
        desiredOrder: [String],
        liveItems: [MenuBarItem],
        experimentalSystemItemHiding: Bool
    ) -> [String] {
        applyOrder(desiredOrder: desiredOrder, liveItems: liveItems, experimentalSystemItemHiding: experimentalSystemItemHiding)
    }

    /// The changes, or a refusal when one is a key the writer running now may not write: a respace that reaches
    /// one would otherwise be trimmed, and the rest land past it.
    static func refusingUnwritable(_ changes: [PositionChange]) throws -> [PositionChange] {
        let unwritable = changes.map(\.key).filter { !OrderWriteOrigin.mayWriteNow($0) }
        guard unwritable.isEmpty else { throw RespacesFixedKey(keys: unwritable) }
        return changes
    }

    func applyControlItemOrder(
        desiredOrder: [MenuBarItem],
        opaqueVisibleKeys _: [String],
        liveItems: [MenuBarItem]
    ) -> [String] {
        guard let table = readTable() else { return [] }
        // Only Rebrab's own control items: sections are assignments in M1, so dividers carry no meaning
        // for the user's items, and this automatic pass never writes one of their keys.
        let controls = desiredOrder.filter(\.isControlItem)
        let ordered = writableKeys(of: controls, in: table, peers: desiredOrder).filter { !$0.isPinned }
        guard ordered.count > 1 else { return [] }
        return write(.orderControlItems, requested: ordered, rankScope: scope(liveItems, in: table, plus: ordered)) { current in
            try Self.orderChanges(ordered.filter { current[$0] != nil }, in: current, fixed: OrderWriteOrigin.unwritableKeys(in: current))
        }
    }

    // MARK: Patch and remove

    func patchPositions(_ values: [String: Double], hold: PositionWriteHold) throws -> [String] {
        try hold.check()
        let allowed = TestingWriteScope.allowedKeys(OrderWriteOrigin.allowedKeys(values.keys))
        let values = values.filter { allowed.contains($0.key) }
        return PositionWriteHold.$current.withValue(hold) {
            // The named values are written as given, half points included (a rollback puts MenuBarAgent's
            // own values back); the writer still refuses pinned keys and anything at or below Control Center.
            let named = PositionTable(raw: values.mapValues(PlistValue.real))
            return write(.patchEntries(count: values.count), requested: values.keys.map(ItemKey.init), originals: { _ in named }, plan: { current in
                values.sorted(by: { $0.key < $1.key }).map { key, value in
                    PositionChange(key: ItemKey(key), from: current[ItemKey(key)], to: value)
                }.filter { $0.from != $0.to }
            })
        }
    }

    func removePositions(_ keys: Set<String>, hold: PositionWriteHold) throws -> [String] {
        try hold.check()
        // A swap's landing writes the arriving items' keys and removes none; drift correction restores order and removes none.
        guard !SwapWriteScope.active, DriftCorrectionScope.live == nil else { return [] }
        let keys = TestingWriteScope.allowedKeys(OrderWriteOrigin.allowedKeys(keys))
        guard mechanism.canWriteTable else { return [] }
        // Without MenuBarAgent's bar a drawn item's key could be taken for a stale one; so too on an auto-hidden
        // bar's read, which lists nothing (HiddenBarGate). Removal is never the user's edit: it waits.
        guard HiddenBarGate.decision(barDrawn: HiddenBarGate.isBarDrawn(mechanism), isExplicit: false) == .write else {
            diagLog.debug("remove \(keys.count) entries: skipped while the menu bar is hidden")
            return []
        }
        guard let snapshot = barSnapshot(), let current = readTable() else { return [] }
        let live = ItemResolver.resolve(snapshot, table: current).presentKeys
        // One refused key must not keep the others: drawn, pinned or journaled keys are skipped and reported.
        let journaled = (try? mechanism.control.journal.load()).map { Set($0.table.touched.keys) }
        guard let journaled else {
            diagLog.warning("remove \(keys.count) entries not written: the journal can't be read")
            mechanism.noteJournalChanged()
            return []
        }
        let refused = keys.filter { live.contains(ItemKey($0)) || ItemKey($0).isPinned || journaled.contains($0) }
        if !refused.isEmpty {
            diagLog.info(Self.removedKeptSummary(keptCount: refused.count))
        }
        let removable = keys.subtracting(refused).sorted().map(ItemKey.init)
        guard !removable.isEmpty else { return [] }
        do {
            let auth = underLockTrustGuard(), removed = try mechanism.withAccess(.table, authorizeBeforeRetry: auth) { try table.forget(removable, present: live, authorizeBeforeWrite: auth) }
            invalidateSnapshot()
            return removed.map(\.key.rawValue)
        } catch {
            diagLog.warning("remove \(removable.count) entries not written: \(Self.errorSummary(error))")
            return []
        }
    }
}

/// Strikes against keys that a capture pass found blank. A key is settled only
/// after repeat evidence, so an app slow to draw keeps its position.
nonisolated struct AbsenceLedger: Equatable, Sendable {
    static let strikesToSettle = 3
    private(set) var strikes: [String: Int] = [:]
    private(set) var settled: Set<String> = []

    func isSettled(_ key: String) -> Bool {
        settled.contains(key)
    }

    mutating func record(seen: Set<String>, blank: Set<String>) -> Set<String> {
        for key in seen {
            strikes[key] = nil
            settled.remove(key)
        }
        var retired: Set<String> = []
        for key in blank.subtracting(seen) {
            let count = (strikes[key] ?? 0) + 1
            strikes[key] = count
            if count >= Self.strikesToSettle, settled.insert(key).inserted {
                retired.insert(key)
            }
        }
        return retired
    }
}
