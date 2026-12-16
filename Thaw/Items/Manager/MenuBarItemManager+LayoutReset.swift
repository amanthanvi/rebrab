//
//  MenuBarItemManager+LayoutReset.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Cocoa
import CoreGraphics
import MenuBarModel
import ThawLayout

// MARK: Layout Reset

extension MenuBarItemManager {
    enum LayoutResetError: LocalizedError {
        case missingAppState
        case missingControlItems
        /// No assignments were read or written; callers must not report this as a reset with zero failures.
        case engineNotRunning

        var errorDescription: String? {
            switch self {
            case .missingAppState:
                "Unable to access app state"
            case .missingControlItems:
                "Couldn't find section dividers in the menu bar"
            case .engineNotRunning:
                "The menu bar engine is not running, so nothing was moved"
            }
        }

        var recoverySuggestion: String? {
            "Make sure \(Constants.displayName) is running and try again."
        }
    }

    /// Indivisible groups resolved against the budgeted items so member IDs match desiredFiltered.
    static func groupPolicySet(
        for items: [MenuBarItem],
        appState: AppState?
    ) -> MenuBarItemGroupPolicy.GroupSet {
        guard let appState,
              !items.isEmpty
        else {
            return .empty
        }
        let resolved = MenuBarItemGroupResolver.resolve(
            tags: items.map(\.tag),
            groupSet: appState.itemGroupManager.groupSet
        )
        return MenuBarItemGroupPolicy.GroupSet(
            groups: resolved.map { group in
                group.memberIndices.compactMap { index in
                    items.indices.contains(index) ? items[index].uniqueIdentifier : nil
                }
            }
        )
    }

    /// Reassigns movable, hideable items except Thaw's control; protected system items require experimental hiding.
    /// - Returns: Always 0, since there are no physical moves; an unavailable engine throws LayoutResetError.engineNotRunning.
    private func resetAssignments(to target: MenuBarSection.Name = .hidden) async throws -> Int {
        isResettingLayout = true
        defer { isResettingLayout = false }

        guard let appState else { throw LayoutResetError.missingAppState }
        let controller = appState.menuBarManager.sectionController
        guard controller.isOperational else {
            MenuBarItemManager.diagLog.warning("macOS 27 reset: no section controller; nothing to do")
            throw LayoutResetError.engineNotRunning
        }

        // Refresh inventory to include layout-anchored system items for experimental hiding.
        await cacheItemsRegardless(skipRecentMoveCheck: true)

        // Use the cached inventory so the reset covers the same items as the layout bars.
        var assignment = [String: MenuBarSection.Name]()
        var skippedProtectedItems = [String]()
        let experimentalSystemItemHiding = configuration.enableExperimentalSystemItemHiding
        for item in itemCache.managedItems
            where MenuBarBackendProvider.current.canAssign(
                item,
                to: target,
                experimentalSystemItemHiding: experimentalSystemItemHiding
            )
        {
            guard !MenuBarBackendProvider.current.isProtectedAssignmentItem(
                item,
                experimentalSystemItemHiding: experimentalSystemItemHiding
            ) else {
                skippedProtectedItems.append(item.uniqueIdentifier)
                continue
            }
            assignment[item.uniqueIdentifier] = target
        }

        await resetControllerAssignmentInLane(to: assignment, controller: controller)
        if !skippedProtectedItems.isEmpty {
            MenuBarItemManager.diagLog.info("macOS 27 reset: skipped \(skippedProtectedItems.count) protected item(s): \(skippedProtectedItems)")
        }
        MenuBarItemManager.diagLog.info("macOS 27 reset: swept \(assignment.count) item(s) to \(target.rawValue)")

        await cacheItemsRegardless(skipRecentMoveCheck: true)

        // Clock, Control Center, and Siri need an assertion teardown/reactivation to leave the bar after assignment.
        if experimentalSystemItemHiding,
           assignment.contains(where: { identifier, _ in
               itemCache.managedItems.contains {
                   $0.uniqueIdentifier == identifier && $0.tag.needsRestrictionAssertionToHide
               }
                   || controller.snapshot(for: identifier)?.tag.needsRestrictionAssertionToHide == true
           })
        {
            MenuBarItemManager.diagLog.info("macOS 27 reset: pulsing restriction for Clock, Control Center and Siri")
            controller.refresh(forceRestrictionPulse: true)
            await cacheItemsRegardless(skipRecentMoveCheck: true)
        }

        await MainActor.run {
            appState.imageCache.performCacheCleanup()
        }
        if itemCache.displayID != nil {
            await appState.imageCache.recaptureNow(sections: MenuBarSection.Name.allCases)
        } else {
            try? await Task.sleep(for: .milliseconds(350))
            await appState.imageCache.recaptureNow(sections: MenuBarSection.Name.allCases)
        }

        return 0
    }

    /// Resets layout data and moves movable, hideable items except Thaw's icon to Hidden.
    /// - Returns: The number of items that failed to move.
    /// - Throws: LayoutResetError.engineNotRunning if nothing ran; do not treat that as zero failures.
    func resetLayoutToFreshState() async throws -> Int {
        MenuBarItemManager.diagLog.info("Resetting menu bar layout to fresh state")
        return try await executeReset(for: .freshInstallHidden)
    }

    private func executeReset(for target: SectionResetTarget) async throws -> Int {
        if let appState { try LayoutBackups.makeBeforeReset(appState: appState) }
        // Reassigning every item ends the swap once it commits (resetControllerAssignment); until then it stops.
        appState?.menuBarManager.stopSwap()
        switch target {
        case .freshInstallHidden:
            return try await resetAssignments(to: .hidden)
        case .allVisible:
            return try await clearAssignmentsToVisible()
        case .allAlwaysHidden:
            return try await resetAssignments(to: .alwaysHidden)
        @unknown default:
            return try await clearAssignmentsToVisible()
        }
    }

    /// Clears assignments to return hideable items to Visible through the section controller.
    /// - Returns: Always 0, since there are no physical moves; an unavailable engine throws LayoutResetError.engineNotRunning.
    private func clearAssignmentsToVisible() async throws -> Int {
        isResettingLayout = true
        defer { isResettingLayout = false }

        guard let appState else { throw LayoutResetError.missingAppState }
        let controller = appState.menuBarManager.sectionController
        guard controller.isOperational else {
            MenuBarItemManager.diagLog.warning("macOS 27 reset-to-visible: no section controller; nothing to do")
            throw LayoutResetError.engineNotRunning
        }

        pinnedHiddenBundleIDs.removeAll()
        pinnedAlwaysHiddenBundleIDs.removeAll()
        persistPinnedBundleIDs()

        await resetControllerAssignmentInLane(to: [:], controller: controller)
        MenuBarItemManager.diagLog.info("macOS 27 reset-to-visible: cleared all section assignments")

        await cacheItemsRegardless(skipRecentMoveCheck: true)

        await MainActor.run {
            appState.imageCache.clearAll()
            appState.imageCache.performCacheCleanup()
        }
        await appState.imageCache.recaptureNow(sections: MenuBarSection.Name.allCases)

        return 0
    }

    /// Moves every movable, hideable item to the always-hidden section.
    /// - Returns: The number of items that failed to move.
    /// - Throws: LayoutResetError.engineNotRunning if nothing ran; do not treat that as zero failures.
    func resetLayoutToAlwaysHidden() async throws -> Int {
        MenuBarItemManager.diagLog.info("Resetting menu bar layout to always-hidden")
        return try await executeReset(for: .allAlwaysHidden)
    }

    /// Moves every movable, hideable item to the visible section.
    /// - Returns: The number of items that failed to move.
    /// - Throws: LayoutResetError.engineNotRunning if nothing ran; do not treat that as zero failures.
    func resetLayoutToVisible() async throws -> Int {
        MenuBarItemManager.diagLog.info("Resetting menu bar layout to visible")
        return try await executeReset(for: .allVisible)
    }

    /// Restores saved order without profile-specific state; on assignment backends only the Visible control is restored.
    /// Returns true when dispatched, with its own follow-up cache cycle (end the caller's cycle); false if guarded out.
    func applySavedLayout(
        items: [MenuBarItem],
        previousWindowIDs _: [CGWindowID],
        controlItems _: ControlItemPair,
        previousDisplayID _: CGDirectDisplayID? = nil,
        currentDisplayID _: CGDirectDisplayID? = nil
    ) async -> Bool {
        guard !isNotificationCenterLayoutSuspended else {
            MenuBarItemManager.diagLog.debug("applySavedLayout: deferred during Notification Center assertion suspension")
            return false
        }
        guard !moveCircuitBreaker.isOpen else {
            MenuBarItemManager.diagLog.debug("Move circuit breaker open; skipping applySavedLayout")
            return false
        }
        // Log distinct guard reasons and check cheap state before building windowID/tag sets.
        // Manual arrangement forbids engine restores, repairs, and reorders because the user owns the order.
        guard !arrangementIsManual else {
            MenuBarItemManager.diagLog.debug("applySavedLayout: skipping, manual arrangement is on")
            return false
        }
        guard !savedSectionOrder.isEmpty else {
            MenuBarItemManager.diagLog.debug("applySavedLayout: skipping, savedSectionOrder is empty")
            return false
        }
        guard !suppressNextNewLeftmostItemRelocation else {
            MenuBarItemManager.diagLog.debug("applySavedLayout: skipping, suppressNextNewLeftmostItemRelocation armed")
            scheduleDeferredLayoutReconcile(after: .seconds(2), reason: "leftmost relocation suppressed")
            return false
        }
        // A savedOrder apply would fight the in-flight profile layout.
        guard !isApplyingProfileLayout else {
            MenuBarItemManager.diagLog.debug("applySavedLayout: skipping, profile apply in flight")
            scheduleDeferredLayoutReconcile(after: .seconds(2), reason: "profile apply in flight")
            return false
        }
        // A 5 s move cooldown prevents cascading applies during rapid app relaunches.
        guard !lastMoveOperationOccurred(within: .seconds(5)) else {
            MenuBarItemManager.diagLog.debug("applySavedLayout: skipping, within 5s move cooldown")
            scheduleDeferredLayoutReconcile(after: .seconds(5), reason: "move cooldown")
            return false
        }
        // Events Thaw posts during a user ⌘-drag can duplicate icons or crash Finder.
        // The drop republishes itemCache and starts the move cooldown before applying.
        if appState?.isDraggingMenuBarItem ?? false {
            MenuBarItemManager.diagLog.debug("applySavedLayout: skipping, user ⌘-drag in progress")
            scheduleDeferredLayoutReconcile(after: .seconds(1), reason: "user drag in progress")
            return false
        }
        if barSettling.hold(for: .layoutReorder) != nil {
            MenuBarItemManager.diagLog.debug(
                "applySavedLayout: skipping, within restriction-reflow settle window"
            )
            scheduleDeferredLayoutReconcile(
                after: BarSettling.restrictionReflowWindow,
                reason: "restriction-reflow settle"
            )
            return false
        }
        // Reset the deferral budget once reconciliation passes all transient guards.
        noteLayoutReconcileRan()
        // Mirror savedSectionOrder from assignments; items left of Hidden can still be Visible after assertion reflow.
        // Spatial-divergence reorders collide with volatile neighbors and can strand them off-bar.
        return await restoreVisibleControlOrder(items: items)
    }

    private func restoreVisibleControlOrder(items: [MenuBarItem]) async -> Bool {
        let desiredOrder = savedSectionOrder[sectionKey(for: .visible)] ?? []
        guard let plannedMove = MenuBarLayoutPlannerProvider.current.visibleControlRestoreMove(
            items: items,
            desiredOrder: desiredOrder,
            experimentalSystemItemHiding: configuration.enableExperimentalSystemItemHiding
        ) else {
            // Distinguish unresolved saved entries from an actual match; both produce a nil plan.
            let liveIdentifiers = Set(items.map(\.uniqueIdentifier))
            let unresolved = desiredOrder.filter { !liveIdentifiers.contains($0) }
            let listsControl = items.contains {
                $0.tag.matchesVisibleControlItem && desiredOrder.contains($0.uniqueIdentifier)
            }
            if !desiredOrder.isEmpty, !listsControl {
                MenuBarItemManager.diagLog.debug(
                    "applySavedLayout: skipping, saved visible order (\(desiredOrder.count) entries, \(unresolved.count) unresolved) does not list the visible control"
                )
            } else if !unresolved.isEmpty {
                MenuBarItemManager.diagLog.debug(
                    "applySavedLayout: skipping, macOS 27 visible control order matches the saved entries that resolve; \(unresolved.count) of \(desiredOrder.count) resolve to no live item"
                )
            } else {
                MenuBarItemManager.diagLog.debug(
                    "applySavedLayout: skipping, macOS 27 visible control order already matches saved layout"
                )
            }
            return false
        }

        // Rate-limit by control, not destination: changing neighbors bypass destination-scoped failure backoff.
        // Count every outcome to cap futile nudges, including placements MenuBarAgent reverts.
        if let lastAttempt = lastVisibleControlRestoreAttempt,
           ContinuousClock.now - lastAttempt < Self.visibleControlRestoreCooldown
        {
            MenuBarItemManager.diagLog.debug(
                "applySavedLayout: skipping macOS 27 visible control restore; within attempt cooldown"
            )
            return false
        }

        lastVisibleControlRestoreAttempt = .now
        recordVisibleControlHostState(reason: "before-restore")
        do {
            let fulfilled = try await move(
                item: plannedMove.item,
                to: plannedMove.destination,
                options: ItemMoveOptions(skipInputPause: true, allowParkedOffMenuBarSource: true)
            )
            guard fulfilled else {
                // MenuBarAgent can store a position without resorting; the control has no synthetic-drag fallback.
                // Retry once after a width nudge for fresh invalidation, except when the lock screen blocked the write.
                if !screenLockTransitions.isLocked,
                   appState?.menuBarManager.requestMenuBarAgentPositionRefresh() == true
                {
                    MenuBarItemManager.diagLog.info(
                        "applySavedLayout: re-nudging MenuBarAgent and retrying visible control restore for \(plannedMove.item.logString)"
                    )
                    let retried = try await move(
                        item: plannedMove.item,
                        to: plannedMove.destination,
                        options: ItemMoveOptions(skipInputPause: true, allowParkedOffMenuBarSource: true)
                    )
                    guard retried else {
                        recordVisibleControlHostState(reason: "restore-unfulfilled")
                        MenuBarItemManager.diagLog.debug(
                            "applySavedLayout: could not fulfill macOS 27 visible control restore via preferred positions " +
                                "\(plannedMove.item.logString) \(plannedMove.destination.logString)"
                        )
                        return false
                    }
                    MenuBarItemManager.diagLog.info(
                        "applySavedLayout: restored macOS 27 visible control order for \(plannedMove.item.logString) after re-nudge"
                    )
                    recordVisibleControlHostState(reason: "restore-fulfilled")
                    scheduleDeferredCacheRefresh()
                    return true
                }
                recordVisibleControlHostState(reason: "restore-unfulfilled")
                MenuBarItemManager.diagLog.debug(
                    "applySavedLayout: could not fulfill macOS 27 visible control restore via preferred positions " +
                        "\(plannedMove.item.logString) \(plannedMove.destination.logString)"
                )
                return false
            }
            MenuBarItemManager.diagLog.info(
                "applySavedLayout: restored macOS 27 visible control order for \(plannedMove.item.logString)"
            )
            recordVisibleControlHostState(reason: "restore-fulfilled")
            scheduleDeferredCacheRefresh()
            return true
        } catch {
            recordVisibleControlHostState(reason: "restore-error")
            MenuBarItemManager.diagLog.error(
                "applySavedLayout: failed macOS 27 visible control restore \(plannedMove.item.logString): \(error)"
            )
            return false
        }
    }

    /// Stable termination call site; MenuBarAgent compositing leaves no blocked off-screen items to restore.
    @MainActor
    func restoreBlockedItemsToVisible() async -> Int {
        0
    }
}
