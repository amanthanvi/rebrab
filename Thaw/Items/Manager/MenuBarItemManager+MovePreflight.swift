//
//  MenuBarItemManager+MovePreflight.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

extension MenuBarItemManager {
    /// Post-buffer preflight snapshot deciding whether `liveOrderSatisfiesDestination`
    /// may short-circuit a move after `waitForMoveOperationBuffer()`.
    struct PostBufferMovePreflight {
        let liveItems: [MenuBarItem]
        let destination: MoveDestination
        let allowsEarlySuccess: Bool
        /// Whether the anchor was found on the read the move uses: the post-wait read when there was one.
        let anchorResolved: Bool
    }

    /// The automatic-pass refusals, run on the read before the buffer wait and again on the read after it, so an item
    /// that parks during the wait isn't moved by an automatic pass (N4). `subject` is the item as that read found it.
    ///
    /// x == -1 means not placed yet. A user's drag is often the fix, so only automatic passes are refused, except in
    /// the rescue direction. Same for the reflow's parking band: automatic passes leave it alone, the user's drag
    /// unparks it.
    static func refuseBlockedAutomaticMove(
        item: MenuBarItem,
        as subject: MenuBarItem,
        destination: MoveDestination,
        options: ItemMoveOptions,
        among livePeers: [MenuBarItem],
        displays: [CGRect]? = nil
    ) throws {
        if (try? Self.moveGuardBounds(for: item, among: livePeers))?.origin.x == -1 {
            let rescueDirection = destination.isRightward || item.tag.matchesVisibleControlItem
            let allowsBlockedMove = options.isUserInitiated || rescueDirection
            guard allowsBlockedMove else {
                MenuBarItemManager.diagLog.warning("Skipping move for \(item.logString) - item is blocked (x=-1)")
                throw EventError.cannotComplete
            }
            MenuBarItemManager.diagLog.debug("Proceeding with move of blocked \(item.logString); recovery to visible")
        }

        let parked = subject.isParkedOffMenuBarBand(among: livePeers, screens: displays ?? BarAxis.liveDisplayBounds())
        if !options.allowParkedOffMenuBarSource, !options.isUserInitiated, parked {
            MenuBarItemManager.diagLog.warning(
                "Skipping move for \(item.logString) - item is parked off the menu bar band"
            )
            throw EventError.cannotComplete
        }
        if options.isUserInitiated, parked {
            MenuBarItemManager.diagLog.debug(
                "Proceeding with move of parked \(item.logString); the user's drop is the unpark"
            )
        }
    }

    /// Re-reads fresh `liveItems` and re-resolves `destination` whenever
    /// `waitForMoveOperationBuffer()` actually suspended OR `layoutPublication.generation`
    /// changed during the wait (wringer 02#7, Carbon 6), and runs the automatic-pass refusals
    /// again on that read. If the fresh read fails, early success is bypassed rather than
    /// trusting pre-wait `livePeers`.
    ///
    /// The read's cost on a back-to-back move (N8): the wait suspends only when the last move
    /// was stamped less than 25 ms before this move's own geometry read ended. Either that
    /// read, which this one repeats with the same priority apps, took under 25 ms, or the bar
    /// was disturbed while it ran and the pre-wait read is the stale one this guards against.
    /// A move whose read takes longer never waits and never reads again, and skipping the read
    /// instead would turn an already-placed item's early success into a store write and its
    /// verification, which cost more than the read.
    func resolvePostBufferMovePreflight(
        preWaitItems: [MenuBarItem],
        originalDestination: MoveDestination,
        preWaitAnchorResolved: Bool = true,
        item: MenuBarItem,
        options: ItemMoveOptions = ItemMoveOptions(),
        displays: [CGRect]? = nil,
        didWaitForBuffer: Bool,
        generationBeforeWait: UInt64,
        refreshItems: () async -> [MenuBarItem]?
    ) async throws -> PostBufferMovePreflight {
        guard didWaitForBuffer || layoutPublication.generation != generationBeforeWait else {
            return PostBufferMovePreflight(
                liveItems: preWaitItems,
                destination: originalDestination,
                allowsEarlySuccess: true,
                anchorResolved: preWaitAnchorResolved
            )
        }
        guard let refreshed = await refreshItems() else {
            return PostBufferMovePreflight(
                liveItems: preWaitItems,
                destination: originalDestination,
                allowsEarlySuccess: false,
                anchorResolved: preWaitAnchorResolved
            )
        }
        try Task.checkCancellation()
        let subject = refreshed.first { $0.windowID == item.windowID && $0.tag == item.tag } ?? item
        try Self.refuseBlockedAutomaticMove(
            item: item,
            as: subject,
            destination: originalDestination,
            options: options,
            among: refreshed,
            displays: displays
        )
        let resolvedDestination = MoveTargeting.resolvedDestination(
            for: originalDestination,
            fallbacks: options.anchorFallbacks,
            item: item,
            among: refreshed
        )
        return PostBufferMovePreflight(
            liveItems: refreshed,
            destination: resolvedDestination ?? originalDestination,
            allowsEarlySuccess: true,
            anchorResolved: resolvedDestination != nil
        )
    }

    /// Runs `waitForMoveOperationBuffer()` and refreshes/validates preflight geometry
    /// when the wait suspended or layout publication advanced.
    func preparePostBufferMovePreflight(
        preWaitItems: [MenuBarItem],
        originalDestination: MoveDestination,
        preWaitAnchorResolved: Bool,
        item: MenuBarItem,
        options: ItemMoveOptions,
        priorityPIDs: Set<pid_t>
    ) async throws -> PostBufferMovePreflight {
        let generationBeforeWait = layoutPublication.generation
        let didWait = try await waitForMoveOperationBuffer()
        return try await resolvePostBufferMovePreflight(
            preWaitItems: preWaitItems,
            originalDestination: originalDestination,
            preWaitAnchorResolved: preWaitAnchorResolved,
            item: item,
            options: options,
            didWaitForBuffer: didWait,
            generationBeforeWait: generationBeforeWait,
            refreshItems: { await MenuBarItem.getFreshMenuBarItemsForMove(priorityPIDs: priorityPIDs) }
        )
    }
}
