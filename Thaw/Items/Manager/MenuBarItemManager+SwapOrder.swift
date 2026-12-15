//
//  MenuBarItemManager+SwapOrder.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// The authored Visible order apply's convergence, which a Layout edit's apply and a swap's landing share.
extension MenuBarItemManager {
    /// Converges rather than firing once. A single pass can place some of the order and stall on the rest, an anchor
    /// that moved under it, a write MenuBarAgent had not yet consumed, and the pane then shows an arrangement the bar does
    /// not have. So attempt is run until the live order satisfies the authored one, up to authoredVisibleOrderApplyAttempts,
    /// a second apart, with authoredVisibleOrderPendingPhysicalApply armed meanwhile so the cache mirror can't overwrite
    /// the user's intent with the arrangement that failed to change. Giving up lets the bar win: holding the edit pending
    /// would keep the pane showing an arrangement that doesn't exist and lock the mirror out of the real one; a pane that
    /// snaps back is at least honest about what happened.
    ///
    /// - Parameter attempt: one apply and its confirmation: whether the bar shows the order, nil when cancelled or the
    ///   lane refused it.
    /// - Returns: Whether the bar showed it, disarming the flag either way; nil when cancelled, leaving the flag to the
    ///   apply that replaced this one.
    func convergeVisibleOrder(_ count: Int, attempt: (Int) async -> Bool?) async -> Bool? {
        for number in 1 ... Self.authoredVisibleOrderApplyAttempts {
            guard !Task.isCancelled else { return nil }
            MenuBarItemManager.diagLog.info("macOS 27: applying authored visible order physically (\(count) item(s), attempt \(number))")
            guard let confirmed = await attempt(number) else { return nil }
            if confirmed {
                authoredVisibleOrderPendingPhysicalApply = false
                MenuBarItemManager.diagLog.info("macOS 27: authored visible order realized on the bar after \(number) attempt(s)")
                return true
            }
            if number < Self.authoredVisibleOrderApplyAttempts {
                try? await Task.sleep(for: .seconds(1))
            }
        }
        authoredVisibleOrderPendingPhysicalApply = false
        MenuBarItemManager.diagLog.error(
            "macOS 27: authored visible order still not on the bar after \(Self.authoredVisibleOrderApplyAttempts) attempt(s); "
                + "releasing it so the pane reflects the bar"
        )
        return false
    }

    /// One authored apply of identifiers as Visible's order, with the authored apply's fresh walk, pairing, owner rule,
    /// overflow refusal and hidden-bar gate, and its confirmation from a fresh bar read: whether the bar shows the order;
    /// nil when cancelled or the lane refused it.
    func applyVisibleOrderOnce(_ identifiers: [String], controller: any MenuBarSectionControlling) async -> Bool? {
        guard let hold = await repairs.enterForUserEdit() else { return nil }
        await applySectionItemOrder(
            sections: [.visible],
            controller: controller,
            whileRevealing: controller.revealedSection,
            orderOverride: [.visible: identifiers],
            reason: .userReorder,
            permit: StoreWritePermit(hold)
        )
        repairs.leave(hold)
        // The cache pass's own writes aren't the landing's to report.
        await SwapLandingReport.$current.withValue(nil) { await cacheItemsRegardless(skipRecentMoveCheck: true) }
        guard !Task.isCancelled else { return nil }
        let liveItems = await MenuBarItem.getMenuBarItems(option: .activeSpace)
        guard !Task.isCancelled else { return nil }
        return liveOrderConfirmed(identifiers, section: .visible, controller: controller, items: liveItems)
    }
}

/// The swap's landing (rounds 4 to 6 on #62).
extension MenuBarItemManager {
    /// The swap's Visible order, written as a Layout edit that moves only the items arriving from Hidden. The departing
    /// items keep their values: Hidden conceals them wherever they sit, and swapping back finds them there. The attempts
    /// are the authored apply's (convergeVisibleOrder), run in the caller's task rather than in the shared slot, so
    /// cancelling the swap cancels only this and never a newer edit's apply. The writer may change only the arriving
    /// items' keys, as each write's own pairing resolves them (SwapWriteScope): what it refuses, and why, comes back in
    /// the result. Before each attempt the landing yields to an order the user made since it began (userOrderedVisible):
    /// theirs stands, and the landing ends as done.
    /// - Parameter attempt: one apply and its confirmation (tests); applyVisibleOrderOnce by default.
    func applySwapOrder(
        moving arriving: Set<String>,
        attempt: ((_ identifiers: [String], _ controller: any MenuBarSectionControlling) async -> Bool?)? = nil
    ) async -> SwapLanding {
        guard !arriving.isEmpty else { return .done }
        guard let controller = rulesController else { return SwapLanding(confirmed: false) }
        let identifiers = savedSectionOrder[sectionKey(for: .visible)] ?? []
        guard !identifiers.isEmpty else { return .done }
        let started = ContinuousClock.now
        var yielded = false
        authoredVisibleOrderPendingPhysicalApply = true
        let landing = await Self.landSwapOrder(arriving: arriving, report: SwapLandingReport()) {
            await self.convergeVisibleOrder(identifiers.count) { _ in
                // The user ordered Visible since the landing began (a Layout edit, or a ⌘-drag): theirs stands.
                guard !self.userOrderedVisible(since: started) else {
                    yielded = true
                    return nil
                }
                if let attempt { return await attempt(identifiers, controller) }
                return await self.applyVisibleOrderOnce(identifiers, controller: controller)
            }
        }
        // A stopped landing leaves the flag armed for no apply, unless a newer edit's apply holds it now.
        if !authoredVisibleOrderApply.isPending { authoredVisibleOrderPendingPhysicalApply = false }
        return yielded ? .done : landing
    }

    /// Whether the user ordered Visible since start: a Layout edit's apply pending, a Layout edit committed, or a ⌘-drag
    /// in progress or ended since.
    func userOrderedVisible(since start: ContinuousClock.Instant) -> Bool {
        Self.userOrderedVisible(
            explicitApplyPending: authoredVisibleOrderApply.isPending && authoredVisibleOrderApply.isExplicit,
            dragging: appState?.isDraggingMenuBarItem == true,
            lastDragEnd: lastUserMenuBarDragEnd,
            lastLayoutEdit: SwapController.lastLayoutEdit,
            since: start
        )
    }

    nonisolated static func userOrderedVisible(
        explicitApplyPending: Bool,
        dragging: Bool,
        lastDragEnd: ContinuousClock.Instant?,
        lastLayoutEdit: ContinuousClock.Instant? = nil,
        since start: ContinuousClock.Instant
    ) -> Bool {
        explicitApplyPending || dragging || lastDragEnd.map { $0 > start } == true || lastLayoutEdit.map { $0 > start } == true
    }

    /// The landing's routing: converge runs as an explicit Layout edit (ExplicitLayoutEdit) that moved the arriving
    /// items and nothing else (EditScope), under the swap's scope naming them (SwapWriteScope, whose keys each write
    /// resolves for itself), and with a report the writer notes its refusals in, by item (SwapLandingReport). A refusal
    /// or a missed confirmation comes back in the result.
    static func landSwapOrder(
        arriving: Set<String>,
        report: SwapLandingReport,
        converge: () async -> Bool?
    ) async -> SwapLanding {
        let moved = Set(arriving.map(MenuBarItemTag.canonicalPersistentIdentifier))
        let confirmed = await ExplicitLayoutEdit.$isActive.withValue(true) {
            await EditScope.$moved.withValue(moved) {
                await SwapWriteScope.$active.withValue(true) {
                    await SwapWriteScope.$arriving.withValue(moved) {
                        await SwapLandingReport.$current.withValue(report) { await converge() }
                    }
                }
            }
        }
        return SwapLanding(confirmed: confirmed == true, refused: confirmed == true ? [:] : report.refused, placed: report.placed, posted: report.posted)
    }
}
