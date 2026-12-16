//
//  MenuBarItemManager+SettleRetry.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// One explicit Layout edit against the position store, run so an app known by its place on the bar is paired from
/// a fresh list (ADR 0014, M2 notes):
/// - when the store pairs one of the edit's items by position (needsFreshWalk), the bar is walked just before the
///   first attempt, every owner answering in that walk (MenuBarItem.getFreshMenuBarItemsForMove). The edit's list is
///   that walk plus every cached item it doesn't list (concealed, retained, table-listed, parked), kept so the plan
///   still has them as anchors; the edit runs with the walk's own items as the drawn ones (WalkedScope), so the store
///   pairs none of the others by position, and counts none of them as on the bar but MenuBarAgent's own while the
///   edit's bar read still shows them (barStillShows). A walk that fails, is cancelled or comes back empty writes
///   nothing;
/// - when a target refused only because its app's key order hadn't stood for half a second, the store leaves a
///   deadline; the edit sleeps until it without blocking the main thread, walks the bar again and runs once more as
///   the retry (SettleRetryScope), and always ends it (endRetry).
///
/// Automatic passes don't walk: they write only Rebrab's own named keys. Drift correction is the exception, since its
/// scope makes some of the user's keys writable: it pairs as an edit does. The result covers both attempts.
@MainActor
enum SettledEdit {
    /// What the runner asks of the store.
    protocol Store {
        func needsFreshWalk(for items: [MenuBarItem]) -> Bool
        func takeSettleDeadline() -> ContinuousClock.Instant?
        func endRetry()
    }

    /// The list an edit pairs from, and when it was walked, what the walk listed.
    struct PairingList {
        let items: [MenuBarItem]
        let listed: WalkedScope.Listed?

        var walked: Bool {
            listed != nil
        }

        /// Runs body on items with the walk's items as the drawn ones (WalkedScope).
        func run<T>(_ body: ([MenuBarItem]) -> T) -> T {
            WalkedScope.$listed.withValue(listed) { body(items) }
        }
    }

    private static let diagLog = DiagLog(category: "SettledEdit")

    /// Runs edit on liveItems, or on a fresh walk merged with them when the store pairs one of paired by position.
    static func run<T>(
        paired: [MenuBarItem],
        liveItems: [MenuBarItem],
        store: some Store,
        admission: NativeMoveAdmission = .unrestricted,
        walk: () async -> [MenuBarItem]?,
        failed: T,
        merge: (T, T) -> T,
        edit: (_ items: [MenuBarItem], _ walked: Bool) -> T
    ) async -> T {
        // Drift correction (DriftCorrectionScope) writes the user's keys as an edit does, so it pairs as one does.
        let needsWalk = (ExplicitLayoutEdit.isActive || DriftCorrectionScope.live != nil) && store.needsFreshWalk(for: paired)
        guard let list = await admission.prepare({ await pairingList(liveItems, walkIf: needsWalk, walk: walk) }) else { return failed }
        let first = list.run { edit($0, list.walked) }
        guard let deadline = store.takeSettleDeadline() else { return first }
        defer { store.endRetry() }
        do {
            try await Task.sleep(until: deadline, clock: .continuous)
        } catch {
            return first
        }
        // The retry always walks the bar again: the list the first attempt used is older than the order that stood.
        guard let fresh = await admission.prepare({ await pairingList(liveItems, walkIf: true, walk: walk) }) else { return first }
        return merge(first, SettleRetryScope.$isRetry.withValue(true) { fresh.run { edit($0, true) } })
    }

    /// liveItems, or with walkIf, the fresh walk merged with the cache (merged) and what the walk listed; nil when
    /// the walk failed, was cancelled or came back empty.
    static func pairingList(
        _ liveItems: [MenuBarItem],
        walkIf needed: Bool,
        walk: () async -> [MenuBarItem]?
    ) async -> PairingList? {
        guard needed else { return PairingList(items: liveItems, listed: nil) }
        guard let fresh = await walk(), !Task.isCancelled, !fresh.isEmpty else {
            diagLog.info("Layout edit not written: the menu bar couldn't be read afresh")
            return nil
        }
        return PairingList(items: merged(cached: liveItems, fresh: fresh), listed: WalkedScope.Listed(fresh))
    }

    /// fresh, plus every cached item it doesn't list, whatever its flags: retained concealed snapshots and table-listed
    /// overflowed items keep their last frames and still count as on screen. Kept, they stay in the plan as anchors;
    /// the edit runs with only fresh's items as drawn (PairingList.run), so none of the others is paired by position.
    nonisolated static func merged(cached: [MenuBarItem], fresh: [MenuBarItem]) -> [MenuBarItem] {
        fresh + cached.filter { refreshed($0, in: fresh) == nil }
    }

    /// item as list has it; nil when list doesn't.
    nonisolated static func refreshed(_ item: MenuBarItem, in list: [MenuBarItem]) -> MenuBarItem? {
        list.first { $0.tag.matchesIgnoringWindowID(item.tag) }
    }

    nonisolated static func refreshed(_ destination: MoveDestination, in list: [MenuBarItem]) -> MoveDestination? {
        switch destination {
        case let .leftOfItem(target): refreshed(target, in: list).map { .leftOfItem($0) }
        case let .rightOfItem(target): refreshed(target, in: list).map { .rightOfItem($0) }
        }
    }

    /// Walks the bar with every known owner answering, the edit's own owners first.
    static func freshWalk(for items: [MenuBarItem]) -> () async -> [MenuBarItem]? {
        let owners = Set(items.map { $0.sourcePID ?? $0.ownerPID })
        return { await MenuBarItem.getFreshMenuBarItemsForMove(priorityPIDs: owners) }
    }
}

extension PermittedPositionStore: SettledEdit.Store {}

extension MenuBarItemManager {
    func settledApplyOrder(
        desiredOrder: [String],
        liveItems: [MenuBarItem],
        experimentalSystemItemHiding: Bool,
        mayRewriteAroundUnplaceableItems: Bool,
        permit: borrowing StoreWritePermit
    ) async -> [String] {
        let store = MenuBarPositionStoreProvider.forLayoutEdit
        let ids = Set(desiredOrder)
        let ordered = liveItems.filter { ids.contains($0.uniqueIdentifier) }
        return await SettledEdit.run(
            paired: ordered,
            liveItems: liveItems,
            store: store,
            admission: .protecting(ordered, in: appState),
            walk: SettledEdit.freshWalk(for: ordered),
            failed: [],
            merge: { first, second in first + second.filter { !first.contains($0) } },
            edit: { items, _ in
                store.applyOrder(
                    desiredOrder: desiredOrder,
                    liveItems: items,
                    experimentalSystemItemHiding: experimentalSystemItemHiding,
                    mayRewriteAroundUnplaceableItems: mayRewriteAroundUnplaceableItems,
                    permit: permit
                )
            }
        )
    }

    func settledMove(
        item: MenuBarItem,
        to destination: MoveDestination,
        liveItems: [MenuBarItem],
        peers: ([MenuBarItem]) -> [MenuBarItem],
        experimentalSystemItemHiding: Bool,
        mayRewriteAroundUnplaceableItems: Bool,
        permit: borrowing StoreWritePermit
    ) async -> Bool {
        let store = MenuBarPositionStoreProvider.forLayoutEdit
        let named = [item, destination.targetItem]
        return await SettledEdit.run(
            paired: named,
            liveItems: liveItems,
            store: store,
            admission: .protecting(named, in: appState),
            walk: SettledEdit.freshWalk(for: named),
            failed: false,
            merge: { $0 || $1 },
            edit: { items, walked in
                // After a walk, as the list has them, or as given when it doesn't: one known by its key (a collapsed
                // stand-in divider, a named anchor) still resolves by it, and the store refuses one paired by position
                // as not drawn (WalkedScope). Without a walk, as given.
                store.move(
                    item: walked ? SettledEdit.refreshed(item, in: items) ?? item : item,
                    to: walked ? SettledEdit.refreshed(destination, in: items) ?? destination : destination,
                    liveItems: peers(items),
                    experimentalSystemItemHiding: experimentalSystemItemHiding,
                    mayRewriteAroundUnplaceableItems: mayRewriteAroundUnplaceableItems,
                    permit: permit
                )
            }
        )
    }

    func settledMoveCluster(
        _ cluster: [MenuBarItem],
        to destination: MoveDestination,
        liveItems: [MenuBarItem],
        permit: borrowing StoreWritePermit
    ) async -> Bool {
        let store = MenuBarPositionStoreProvider.forLayoutEdit
        let named = cluster + [destination.targetItem]
        return await SettledEdit.run(
            paired: named,
            liveItems: liveItems,
            store: store,
            admission: .protecting(named, in: appState),
            walk: SettledEdit.freshWalk(for: named),
            failed: false,
            merge: { $0 || $1 },
            edit: { items, walked in
                store.moveClusterAcrossDivider(
                    walked ? cluster.map { SettledEdit.refreshed($0, in: items) ?? $0 } : cluster,
                    to: walked ? SettledEdit.refreshed(destination, in: items) ?? destination : destination,
                    liveItems: items,
                    permit: permit
                )
            }
        )
    }
}
