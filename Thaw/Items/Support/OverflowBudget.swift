//
//  OverflowBudget.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControlCore
import MenuBarModel
import ThawLayout

/// A stable row of items eligible to make room. Their snapshots count even
/// after the assertion takes them off the bar, so the next pass cannot
/// immediately undo the previous one.
nonisolated struct OverflowBudget {
    let items: [MenuBarItem]
    let savedOrder: [String]
    let groups: MenuBarItemGroupPolicy.GroupSet

    private var widths: [String: CGFloat] {
        Dictionary(items.map { ($0.uniqueIdentifier, OverflowDeficits.budgetWidth(forMeasuredWidth: $0.bounds.width)) }, uniquingKeysWith: max)
    }

    func selection(available: CGFloat) -> [MenuBarItem] {
        let recorded = Set(MenuBarItemTag.canonicalPersistentIdentifiers(savedOrder))
        let hidden = MenuBarItemTag.hiddenControlItem.tagIdentifier
        let result = LayoutSolver.planNotchOverflow(
            desiredFiltered: items.map(\.uniqueIdentifier) + [hidden],
            unmanagedUIDs: items.filter { !recorded.contains($0.canonicalIdentifier) }.map(\.uniqueIdentifier),
            controlUIDs: ControlUIDs(visible: nil, hidden: hidden, alwaysHidden: nil),
            sectionMap: [:],
            uidWidths: widths,
            availableWidth: available,
            groups: groups
        )
        let overflow = Set(result.overflowUIDs)
        return items.filter { overflow.contains($0.uniqueIdentifier) }
    }

    /// Learn only the extra shortage the model missed. The drawn bar doesn't
    /// contain already-withheld items. Its folded widths are additional demand.
    func adjustedWidth(
        _ available: CGFloat,
        display: OverflowDeficits.Display,
        withheld: Set<String>,
        foldedWidths: [CGFloat],
        coveredWidth: CGFloat,
        deficits: inout OverflowDeficits
    ) -> CGFloat {
        let width = widths
        let stillDrawn = items.filter { !withheld.contains($0.canonicalIdentifier) }
        let demand = stillDrawn.reduce(CGFloat.zero) { $0 + (width[$1.uniqueIdentifier] ?? 0) }
        let covered = deficits.updateNotchOcclusion(
            occludedControlWidth: coveredWidth,
            visibleUIDs: Set(items.map(\.canonicalIdentifier)),
            overflowUIDs: withheld,
            display: display
        )
        let folded = deficits.updateParkedLane(
            parkedWidths: foldedWidths,
            isNativeOverflowActive: !foldedWidths.isEmpty,
            modeledHeadroom: available - demand,
            display: display
        )
        return max(1, available - max(covered.width ?? 0, folded.width ?? 0))
    }

    /// Recheck all siblings and groups before spending their width. Items that
    /// cannot move, including Apple items, remain fixed reservations.
    @MainActor
    static func candidates(
        among items: [MenuBarItem],
        controller: RebrabSectionController,
        groups: MenuBarItemGroupPolicy.GroupSet
    ) -> [MenuBarItem] {
        let known = Set(controller.sectionAssignment.keys).union(items.map(\.canonicalIdentifier))
        let instances = Dictionary(grouping: items, by: \.canonicalIdentifier)
        let switchedOff = MenuBarItemAXProvider.listedOnly(in: items).switchedOff
        var eligible = items.filter { item in
            let key = item.canonicalIdentifier
            return !item.isControlItem && !item.isSystemClone && !item.isNativeOverflowControl && item.canBeHidden
                && !switchedOff.contains(key) && instances[key]?.count == 1
                && controller.authoredSection(for: key) == .visible
                && AutomaticOverflow.canConceal(key, among: known, own: controller.ownBundleIDs)
        }
        let keys = Set(eligible.map(\.uniqueIdentifier))
        let protected = Set(groups.groups.filter { !keys.isSuperset(of: $0) }.joined())
        eligible.removeAll { protected.contains($0.uniqueIdentifier) }
        return eligible
    }

    @MainActor
    static func measure(
        items: [MenuBarItem],
        controller: RebrabSectionController,
        nativeActive: Bool,
        screen: NSScreen,
        reserved: [CGRect],
        savedOrder: [String],
        groups: MenuBarItemGroupPolicy.GroupSet,
        deficits: inout OverflowDeficits
    ) -> [MenuBarItem]? {
        let displayID = screen.displayID
        let display = CGDisplayBounds(displayID)
        guard let observation = BarObservation.shared.current,
              observation.takenAt.duration(to: .now) < .seconds(3),
              let snapshot = observation.snapshot,
              let folded = OverflowPlacement.foldedWidths(in: snapshot, on: display)
        else { return nil }
        let eligible = candidates(among: items, controller: controller, groups: groups)
        let movable = Set(eligible.map(\.canonicalIdentifier))
        let fixed = items.filter {
            !movable.contains($0.canonicalIdentifier) && !controller.isEffectivelyConcealed($0)
                && !$0.isSystemClone && !$0.isNativeOverflowControl && $0.tag != .controlCenter && $0.isOnScreen
        }
        // macOS withdraws its overflow control when the last item fits. Charging
        // it again would count the same shortfall twice and prevent that return.
        let capacity = MenuBarCapacitySnapshot.capture(on: screen, items: items, reservedBounds: reserved, cachedGeometryOnly: true)
        guard let available = capacity.availableWidth(applicationMenus: .visible, reserving: fixed.map(\.bounds)),
              available.isFinite, available > 0
        else { return nil }
        let visible = MenuBarBackendProvider.current.overflowOrderedVisibleItems(
            eligible.sorted { $0.bounds.minX < $1.bounds.minX }, using: savedOrder
        )
        let budget = OverflowBudget(items: visible, savedOrder: savedOrder, groups: groups)
        let covered = items.filter { $0.isControlItem && NotchCoverage.covers($0, notchRects: NotchCoverage.rects) }
        let effective = budget.adjustedWidth(
            available,
            display: .init(id: displayID, width: display.width),
            withheld: controller.roomConcealedIdentifiers,
            foldedWidths: nativeActive ? folded : [],
            coveredWidth: covered.reduce(0) { $0 + $1.bounds.width },
            deficits: &deficits
        )
        return budget.selection(available: effective)
    }
}

extension MenuBarItemManager {
    /// A preference or a display change may arrive long after the last scan.
    /// Refresh stale readings before entering the lane, where no app may be asked.
    func prepareOverflowRead() async {
        guard !Task.isCancelled, configuration.enableMenuBarItemOverflow, !screenLockTransitions.isLocked,
              let appState, !appState.settings.layout.enableNativeAppHiding,
              let controller = rulesController as? RebrabSectionController,
              !controller.isEndingSession, !controller.hider.isPerApp, controller.isHidingAvailable, controller.recordHold == nil,
              NSScreen.screens.count == 1, let screen = NSScreen.activeMenuBarScreenOrMain,
              screen.displayID == itemDisplayID, !managedItems.isEmpty
        else { return }
        guard await BarObservation.shared.reading(maxAge: .seconds(2))?.snapshot != nil,
              !Task.isCancelled, screen.displayID == itemDisplayID
        else { return }
        _ = screen.getApplicationMenuFrame()
    }

    /// Called from the repair lane, but never exercises the write permit.
    /// Overflow changes neither assignments nor positions, even on profile apply.
    @discardableResult
    func rebalanceOverflowIfNeeded(
        items liveItems: [MenuBarItem]? = nil,
        reason: LayoutChangeReason,
        immediate: Bool = false,
        permit _: borrowing StoreWritePermit
    ) async -> Bool {
        guard let appState, let controller = appState.menuBarManager.sectionController as? RebrabSectionController else { return false }
        guard configuration.enableMenuBarItemOverflow, !controller.hider.isPerApp, !appState.settings.layout.enableNativeAppHiding,
              controller.isHidingAvailable, controller.recordHold == nil, NSScreen.screens.count == 1
        else { return resetAutomaticOverflow() }
        guard !Task.isCancelled, !controller.isEndingSession, !screenLockTransitions.isLocked, controller.revealedSection == nil,
              controller.presenting.isEmpty, !barSettling.isRevealTransitionActive, !appState.hidEventManager.isDraggingMenuBarItem,
              let screen = NSScreen.activeMenuBarScreenOrMain, screen.displayID == itemDisplayID
        else { return false }
        if !immediate, !reason.permitsOrderEnforcement, let last = lastOverflowRebalance, last.duration(to: .now) < .seconds(1) {
            return false
        }
        let items = liveItems ?? managedItems
        guard !items.isEmpty else { return false }
        let nativeActive = controller.isNativeOverflowActive(on: screen.displayID)
        let selected = OverflowBudget.measure(
            items: items,
            controller: controller,
            nativeActive: nativeActive,
            screen: screen,
            reserved: appState.notchSuite.reservedBounds(on: screen.displayID),
            savedOrder: freshestRecordedVisibleOrder(controller: controller),
            groups: Self.groupPolicySet(for: items, appState: appState),
            deficits: &overflowDeficits
        )
        guard let selected, !Task.isCancelled else { return false }
        lastOverflowRebalance = .now
        return controller.setAutomaticOverflow(selected, on: screen.displayID)
    }

    func automaticOverflowIdentifiers(on displayID: CGDirectDisplayID?) -> Set<String> {
        guard configuration.enableMenuBarItemOverflow, let controller = rulesController as? RebrabSectionController else { return [] }
        return controller.automaticOverflow.identifiers(on: displayID)
    }

    @discardableResult
    func resetAutomaticOverflow() -> Bool {
        overflowDeficits = OverflowDeficits()
        lastOverflowRebalance = nil
        return rulesController?.setOverflowHiddenIdentifiers([]) ?? false
    }
}
