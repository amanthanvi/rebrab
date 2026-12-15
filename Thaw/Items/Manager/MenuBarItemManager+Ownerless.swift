//
//  MenuBarItemManager+Ownerless.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

/// #231: what a press on an ownerless snapshot (RebrabSectionController+Ownerless) aims at, and what a concealed order write
/// pairs.
extension MenuBarItemManager {
    /// The item a click aims at, its process resolved (`ItemOwnerLookup.resolving`). Nil refuses an ownerless snapshot
    /// whose app has quit or runs twice: it names no process, so every method would aim at PID 0.
    func resolvedForClick(_ item: MenuBarItem) -> MenuBarItem? {
        #if DEBUG
        let resolved = ItemOwnerLookup.resolving(
            item,
            runningPIDs: ConcealedPress.runningPIDs ?? ItemOwnerLookup.runningPIDs(forBundleID:)
        )
        #else
        let resolved = ItemOwnerLookup.resolving(item, runningPIDs: ItemOwnerLookup.runningPIDs(forBundleID:))
        #endif
        guard RebrabSectionController.isOwnerless(resolved) else { return resolved }
        MenuBarItemManager.diagLog.info("clickConcealedItem: \(item.logString) not pressed: its app runs in no single process")
        #if DEBUG
        ConcealedPress.refused?("unresolved")
        #endif
        return nil
    }

    func pressConcealedItemExactlyOutcome(
        _ item: MenuBarItem,
        wasOwnerless: Bool,
        authorization: PressAuthorization,
        priorSiblings: SiblingIdentityContext? = nil
    ) async -> PressDispatchOutcome {
        if let reason = authorization.refusalReason() { return .refused(reason) }
        guard let target = await exactPressTarget(for: item, wasOwnerless: wasOwnerless) else {
            return .notDispatched
        }
        return await pressConcealedItemInPlaceOutcome(target, authorization: authorization, priorSiblings: priorSiblings)
    }

    /// The item a concealed press aims at. An ownerless snapshot carries the window ID and frame its app's item had
    /// before the app relaunched, and a press matched to that frame (`pressNearestStatusItem`) could open a sibling the
    /// relaunch put there. So once the app is presented, its items are read afresh and the one with the same key is
    /// pressed. With none, nothing is.
    ///
    /// A host's item (MenuBarAgent and the other Apple hosts, not Rebrab's own) is read afresh too, whatever its PID
    /// (#283): the host seats its other modules where a hidden one was, so its old frame can be a neighbour's.
    func exactPressTarget(for item: MenuBarItem, wasOwnerless: Bool) async -> MenuBarItem? {
        guard wasOwnerless || Self.isHostItem(item) else { return item }
        let fresh: [MenuBarItem]?
        #if DEBUG
        fresh = await (ConcealedPress.freshRead ?? { await ClickBoundsRead.ownApp(of: $0) })(item)
        #else
        fresh = await ClickBoundsRead.ownApp(of: item)
        #endif
        guard let target = Self.liveItem(matching: item, in: fresh) else {
            MenuBarItemManager.diagLog.info(
                "clickConcealedItem: \(item.logString) not pressed: its app doesn't list it under its key now"
            )
            return nil
        }
        return target
    }

    /// Whether item is a host's (`MenuBarItemTag.isSystemItem`), by tag, but Rebrab's own: a press reads the host afresh.
    nonisolated static func isHostItem(_ item: MenuBarItem) -> Bool {
        item.tag.isSystemItem && item.tag.namespace != .thaw
    }

    /// The item of a fresh read with item's key, never another ownerless snapshot.
    nonisolated static func liveItem(matching item: MenuBarItem, in fresh: [MenuBarItem]?) -> MenuBarItem? {
        fresh?.first { $0.canonicalIdentifier == item.canonicalIdentifier && !RebrabSectionController.isOwnerless($0) }
    }

    /// The items a concealed order write pairs with table keys (writeConcealedOrderNow): the cached ones but ownerless
    /// snapshots. One would pair by app and name, but a write with it couldn't be shown to match the live snapshot's
    /// (#262), so it's left out, and its table entry keeps its value.
    nonisolated static func concealedOrderPairing(_ cached: [MenuBarItem]) -> [MenuBarItem] {
        cached.filter { !RebrabSectionController.isOwnerless($0) }
    }
}
