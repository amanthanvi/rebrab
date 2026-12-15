//
//  MenuBarItemManager+ManualMembership.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControlCore
import MenuBarModel

extension MenuBarItemManager {
    /// macOS writes positions after the drop; wait before reading the table.
    static let manualMembershipSettle = Duration.milliseconds(1500)

    /// Holds structural writes through post-drag settling, membership adoption, and a safety margin.
    static let userArrangementQuietPeriod = Duration.seconds(4)

    /// Suppresses reveal re-seats and boundary repairs during and just after ⌘-drag so they cannot undo the drop.
    var isUserArrangingMenuBar: Bool {
        if appState?.isDraggingMenuBarItem == true {
            return true
        }
        guard let lastUserMenuBarDragEnd else { return false }
        return lastUserMenuBarDragEnd.duration(to: .now) < Self.userArrangementQuietPeriod
    }

    /// The stored weights as a baseline for a ⌘-drag starting now; nil unless the dividers read in order.
    func dragStartReading() -> ObservedMembership.DragBaseline? {
        currentObservedMembership().flatMap { observed in
            guard case let .ordered(dividers) = observed.reading else { return nil }
            return ObservedMembership.DragBaseline(candidates: observed.candidates, dividers: dividers)
        }
    }

    /// Records the end of a ⌘-drag and reads the sections it produced.
    func noteUserMenuBarDragEnded() {
        lastUserMenuBarDragEnd = .now
        noteSwapDrag()
        // What the drag grabbed is the user's (MB-SEC-042); a grab that wasn't read could have been any item.
        UserMoveLog.note(managedItems.filter { dragMembership.grabbedTags.contains($0.tag) }.map(\.canonicalIdentifier))
        if dragMembership.unreadGrabs > 0 { UserMoveLog.noteUnreadGrab() }
        // Coalesced drags share one adoption, so the last drop's visibility is what counts: as the stop recorded it.
        let alwaysHiddenShownAtDrop = Self.dropVisibility(
            recorded: dragMembership.alwaysHiddenShownAtDrop,
            live: appState?.menuBarManager.sectionController.revealedSection == .alwaysHidden
        )
        dragMembership.alwaysHiddenShownAtDrop = nil
        scheduleObservedMembershipAdoption(
            reason: "⌘-drag",
            afterUserDrag: true,
            alwaysHiddenShownAtDrop: alwaysHiddenShownAtDrop
        )
    }

    /// A ⌘-drag stopped (HIDEventManager.handleMenuBarItemDragStop): records whether Always Hidden is out at the drop,
    /// before the stop runs anything that could change it, such as the restore Zen's end held (MB-REV-016).
    func noteDragStopped() {
        dragMembership.alwaysHiddenShownAtDrop = appState?.menuBarManager.sectionController.revealedSection == .alwaysHidden
    }

    /// Whether Always Hidden was out at the drop: as the stop recorded it, else as it is now.
    nonisolated static func dropVisibility(recorded: Bool?, live: Bool) -> Bool {
        recorded ?? live
    }

    /// A ⌘-drag starting: what it grabbed, read once, now: the item under the press, or else the one drawn item whose
    /// cached frame spans where it was pressed (grabbedItem). A recovered grab feeds the drop-side reader as any grab.
    func noteDragStarted(pressing tag: MenuBarItemTag?) {
        let recovered = tag == nil ? dragMembership.pressLocation.flatMap { Self.grabbedItem(at: $0, in: managedItems)?.tag } : nil
        dragMembership.dragStarted(pressing: tag ?? recovered, proof: appState?.menuBarManager.revealGate.dragUnlockProof())
    }

    /// Synchronous drag-start handoff carrying immutable press-time origin so a fast mouse-up cannot wipe it (wringer 04#1.9).
    func noteDragStarted(origin: DragPressOrigin) {
        let recovered = origin.tag == nil ? Self.grabbedItem(at: origin.location, in: managedItems)?.tag : nil
        dragMembership.dragStarted(pressing: origin.tag ?? recovered, proof: appState?.menuBarManager.revealGate.dragUnlockProof())
    }

    /// A ⌘-drag while swapped is the user's: what it grabbed, read at its start (noteDragStarted), is
    /// SwapController.noteDrag's to keep.
    private func noteSwapDrag() {
        guard SwapMemory.load() != nil else { return }
        let grabbed = managedItems.filter { dragMembership.grabbedTags.contains($0.tag) }
        if !grabbed.isEmpty {
            let store = MenuBarPositionStoreProvider.current
            let positions = store.currentPositions()
            let keys = Array(positions.keys)
            SwapController.noteDrag(grabbed: grabbed.map { item in
                Self.swapDragGrab(item, key: store.resolveKey(for: item, existingKeys: keys, positions: positions, liveItems: managedItems))
            })
        }
        // A grab read neither at the press nor from where it was: the swap back keeps what it can't tell apart.
        if dragMembership.unreadGrabs > 0 || grabbed.isEmpty { SwapController.noteDrag(grabbed: nil) }
    }

    /// What SwapController.noteDrag keeps of a grabbed item. Its app name is persisted (SwapMemory.unnamedApps) and shown
    /// later, so it is the name without a sibling label, which is display only (ItemSiblingLabels).
    static func swapDragGrab(_ item: MenuBarItem, key: String?) -> (identifier: String, appName: String, isUnnamed: Bool) {
        (item.uniqueIdentifier, item.displayNameWithoutLabel, key.map { ItemKey($0).isPositionallyNamed } ?? true)
    }

    /// The one drawn item whose cached frame spans point's x; nil when none does, or more than one, so the grab stays
    /// unread. Only x counts: the press that missed may have been above or below the frame.
    nonisolated static func grabbedItem(at point: CGPoint, in items: [MenuBarItem]) -> MenuBarItem? {
        let spanning = items.filter { $0.isOnScreen && $0.bounds.minX <= point.x && point.x < $0.bounds.maxX }
        return spanning.count == 1 ? spanning.first : nil
    }

    /// Adopt divider-weight membership without moving items: Manual after drags, mode switches, and launch; Automatic only after user drags.
    /// Leave unweighted, unhideable, Thaw Bar Only, and divider-slot items unchanged.
    /// keepingAuthored only places items that have no section yet. After a drag, only items it carried across a divider move.
    func adoptObservedMembership(
        reason: String,
        afterUserDrag: Bool = false,
        keepingAuthored: Bool = false,
        alwaysHiddenShownAtDrop: Bool? = nil
    ) {
        guard readsMembershipOffTheBar(afterUserDrag: afterUserDrag), let appState, let observed = currentObservedMembership() else {
            return
        }
        switch observed.reading {
        case .ordered:
            break
        case .unavailable:
            MenuBarItemManager.diagLog.debug("observed membership (\(reason)): divider weights unavailable; skipping")
        case .outOfOrder:
            MenuBarItemManager.diagLog.warning(
                "observed membership (\(reason)): dividers out of order (\(observed.found.logString)); skipping"
            )
        }
        let baseline = afterUserDrag ? dragMembership.baseline : nil
        if afterUserDrag, baseline == nil {
            MenuBarItemManager.diagLog.debug("observed membership (\(reason)): no reading from the drag's start; skipping")
            return
        }
        if afterUserDrag {
            let grabbed = dragMembership.pressed.map { $0.map(\.description).sorted().joined(separator: ", ") } ?? "unknown"
            MenuBarItemManager.diagLog.debug("observed membership (\(reason)): grabbed \(grabbed)")
        }
        let moves = membershipMoves(
            observed.reading,
            candidates: observed.candidates,
            reason: reason,
            baseline: baseline,
            keepingAuthored: keepingAuthored,
            alwaysHiddenShownAtDrop: alwaysHiddenShownAtDrop
        )
        ObservedMembershipAdoption.commit(moves, reason: reason, afterUserDrag: afterUserDrag, appState: appState)
    }

    /// What a reading moves. After a drag (baseline set), Rebrab's controller reads where the grabbed item was
    /// dropped (ObservedMembership.dropMoves); Thaw's reads which items' weights crossed a divider.
    private func membershipMoves(
        _ reading: ObservedMembership.DividerReading,
        candidates: [ObservedMembership.Candidate],
        reason: String,
        baseline: ObservedMembership.DragBaseline?,
        keepingAuthored: Bool,
        alwaysHiddenShownAtDrop: Bool?
    ) -> [(section: MenuBarSectionName, items: [MenuBarItem])] {
        guard let baseline, Self.readsDragsByDropSide(under: appState?.menuBarManager.sectionController) else {
            return reading.moves(
                for: candidates,
                keepingAuthored: keepingAuthored,
                since: baseline,
                pressed: baseline == nil ? nil : dragMembership.pressed,
                alwaysHiddenShownAtDrop: alwaysHiddenShownAtDrop
            )
        }
        guard let pressed = dragMembership.pressed, case let .ordered(dividers) = reading else {
            MenuBarItemManager.diagLog.debug("observed membership (\(reason)): no grabbed item or divider reading; skipping")
            return []
        }
        return ObservedMembership.dropMoves(
            for: candidates,
            dividers: dividers,
            since: baseline,
            pressed: pressed,
            alwaysHiddenShownAtDrop: alwaysHiddenShownAtDrop
        )
    }

    /// A user's ⌘-drag is always read; Manual's adoption without one only where sections are positions.
    private func readsMembershipOffTheBar(afterUserDrag: Bool) -> Bool {
        afterUserDrag || (arrangementIsManual && Self.adoptsPositionalMembership(under: appState?.menuBarManager.sectionController))
    }

    /// The stored weights read against the dividers, with the items a reading may move. Nil when the table can't be read.
    private func currentObservedMembership() -> (
        found: ObservedMembership.DividerWeights,
        reading: ObservedMembership.DividerReading,
        candidates: [ObservedMembership.Candidate]
    )? {
        guard let controller = appState?.menuBarManager.sectionController else { return nil }
        let items = itemCache.managedItems
        let weights = StoredWeights(among: items)
        guard weights.isAvailable else { return nil }
        let weight = weights.weight(of:)
        let found = ObservedMembership.DividerWeights(among: items, dividers: cacheDividers(), weight: weight)
        let experimentalSystemItemHiding = configuration.enableExperimentalSystemItemHiding
        let candidates = ObservedMembership.candidates(
            among: items,
            weight: { weight($0).flatMap { weights.isParked($0) ? nil : $0 } },
            assignment: controller.sectionAssignment,
            isEligible: {
                !$0.isControlItem && $0.tag.canBeHidden
                    && $0.isMovable(experimentalSystemItemHiding: experimentalSystemItemHiding)
            }
        )
        return (found, found.reading(alwaysHiddenEnabled: configuration.isAlwaysHiddenSectionEnabled), candidates)
    }

    /// Whether an explicit edit writes a concealed section's order at once: in Manual, and under Rebrab's controller.
    var writesConcealedOrderNow: Bool {
        Self.writesConcealedOrderNow(arrangementIsManual: arrangementIsManual, controller: rulesController)
    }

    static func writesConcealedOrderNow(arrangementIsManual: Bool, controller: (any MenuBarSectionControlling)?) -> Bool {
        arrangementIsManual || writesConcealedOrderAtEditTime(under: controller)
    }

    /// One concealed order write on the list it pairs from, undone when it renumbered another section's items.
    func writeConcealedOrder(
        _ desiredOrder: [String],
        members: Set<String>,
        of section: MenuBarSection.Name,
        pairing items: [MenuBarItem],
        store: PermittedPositionStore,
        permit: borrowing StoreWritePermit
    ) -> [String] {
        let before = store.readPositions()
        let rawBefore = store.readRawPositions()
        let keys = Array(before.keys)
        // Each member's key resolved once, for the rollback check and for a landing's unkeyed arrivals.
        let resolved = items.filter { members.contains($0.uniqueIdentifier) }.map {
            ($0, store.resolveKey(for: $0, existingKeys: keys, positions: before, liveItems: items))
        }
        let memberKeys = Set(resolved.compactMap(\.1))
        // A landing's item with no key yet (a new app hidden before MenuBarAgent first drew it): said precisely (MB-SEC-041).
        if SwapWriteScope.active, !SwapWriteScope.arriving.isEmpty {
            let unkeyed = resolved.filter { SwapWriteScope.arriving.contains($0.0.canonicalIdentifier) && $0.1 == nil }
            SwapLandingReport.noteSkipped(String(localized: "macOS hasn’t given it a place in the order yet"), items: unkeyed.map(\.0.canonicalIdentifier))
        }
        let changed = store.respaceOrder(
            desiredOrder: desiredOrder,
            liveItems: items,
            experimentalSystemItemHiding: configuration.enableExperimentalSystemItemHiding,
            mayRewriteAroundUnplaceableItems: false,
            permit: permit
        )
        guard ConcealedOrderGuard.rollback(changed: changed, memberKeys: memberKeys, before: before, current: store.readPositions()) != nil else {
            return changed
        }
        // Only the keys the write changed go back; a key it added is removed explicitly.
        store.rollBack(changed, to: rawBefore, permit: permit)
        MenuBarItemManager.diagLog.error("manual arrangement: undid a concealed \(section.logString) write that renumbered other sections' items")
        return []
    }

    /// Waits for the position table to settle before adopting membership.
    func scheduleObservedMembershipAdoption(
        reason: String,
        afterUserDrag: Bool = false,
        keepingAuthored: Bool = false,
        alwaysHiddenShownAtDrop: Bool? = nil
    ) {
        guard readsMembershipOffTheBar(afterUserDrag: afterUserDrag) else { return }
        manualMembershipTask?.cancel()
        if !afterUserDrag {
            dragMembership.clear()
        }
        manualMembershipTask = ExplicitLayoutEdit.automaticTask { [weak self] in
            try? await Task.sleep(for: Self.manualMembershipSettle)
            guard !Task.isCancelled, let self else { return }
            await cacheItemsRegardless(skipRecentMoveCheck: true, skipSavedLayoutApply: true)
            guard !Task.isCancelled else { return }
            adoptObservedMembership(
                reason: reason,
                afterUserDrag: afterUserDrag,
                keepingAuthored: keepingAuthored,
                alwaysHiddenShownAtDrop: alwaysHiddenShownAtDrop
            )
            dragMembership.clear()
            manualMembershipTask = nil
            // The structural pass held off while this read the bar, so it runs
            // now, from the sections just read.
            scheduleStructuralNormalization(cause: afterUserDrag ? .userDragEnded : .rearmed)
        }
    }
}
