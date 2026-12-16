//
//  MenuBarItemManager+ProfileApply.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarControlCore
import MenuBarModel

/// What a profile switch may write (ADR 0014, M1 notes), read before it commits: the items its order moves
/// against the current record, and the Apple-owned items (AppleScope).
struct ProfileEdit: Equatable, Sendable {
    /// Test hook invoked at the end of ``MenuBarItemManager/profileEdit`` right after the position-table scope read,
    /// allowing tests to expire a fake clock inside the scope read and prove the final check sits after it (wringer 01#8).
    @TaskLocal static var afterPositionScopeRead: (@MainActor () -> Void)?

    var moved: Set<String>
    var apple: AppleScope

    /// What an apply arms and commits, its pins and record, and the edit it carries instead of the profile's own
    /// (nil: the profile's own, read against the record). An override (Rebuild Saved Layout, a restore:
    /// LayoutBackups) works it out once the apply holds the lane, from the bar, the pins and the record as they are
    /// then, and is passed down the apply as an argument, so nothing the apply starts inherits it.
    struct InLane {
        var edit: ProfileEdit?
        var pinnedHidden: Set<String>
        var pinnedAlwaysHidden: Set<String>
        var itemSectionMap: [String: String]
        var itemOrder: [String: [String]]
        var input: SpacerAssignmentResolver.Input = .local

        /// The layout an apply holding the lane goes on with: the override's, worked out now (nil when it can't
        /// read the bar, and the apply then does nothing), else the one asked for.
        static func resolve(_ override: Deferred?, requested: InLane) -> InLane? {
            guard let override else { return requested }
            return override()
        }
    }

    /// An override, called once, when the apply holds the lane; nil refuses the apply (the bar can't be read).
    typealias Deferred = @MainActor @Sendable () -> InLane?

    /// The profile edit already running, if any (a swap's converging apply runs inside the swap's).
    static var current: ProfileEdit {
        ProfileEdit(moved: EditScope.moved, apple: ProfileOrderScope.apple ?? AppleScope(owned: [], listed: []))
    }

    func union(_ other: ProfileEdit) -> ProfileEdit {
        ProfileEdit(moved: moved.union(other.moved), apple: apple.union(other.apple))
    }

    /// Runs body as the user's own edit, carrying what this profile moved and the Apple items it lists.
    func run<Result>(_ body: () throws -> Result) rethrows -> Result {
        try ExplicitLayoutEdit.perform {
            try EditScope.$moved.withValue(moved) {
                try ProfileOrderScope.$apple.withValue(apple, operation: body)
            }
        }
    }

    func run<Result>(_ body: () async throws -> Result) async rethrows -> Result {
        try await ExplicitLayoutEdit.perform {
            try await EditScope.$moved.withValue(moved) {
                try await ProfileOrderScope.$apple.withValue(apple, operation: body)
            }
        }
    }

    /// A profile switch's steps, all as this edit: the commit, the Visible order, then each concealed section's.
    @MainActor
    @discardableResult
    func apply(
        concealed: [MenuBarSectionName],
        commit: () -> Void,
        shouldApplyOrder: () -> Bool = { true },
        applyVisible: () async -> Void,
        writeConcealed: (MenuBarSectionName) async -> Void,
        rebalance: () async -> Void = {}
    ) async -> Bool {
        let protection = SpacerOrderProtection()
        return await SpacerOrderProtection.$current.withValue(protection) {
            let applied = await run {
                commit()
                guard shouldApplyOrder() else { return false }
                await applyVisible()
                for section in concealed {
                    await writeConcealed(section)
                }
                return true
            }
            if applied {
                await ExplicitLayoutEdit.outside {
                    await SpacerOrderProtection.$current.withValue(protection, operation: rebalance)
                }
            }
            return applied
        }
    }

    /// Starts work as this edit; a Task it starts inherits the same.
    @MainActor
    func task(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        run { Task { @MainActor in await work() } }
    }

    /// The concealed sections a profile's order lists, written at once like a Layout edit's.
    static func concealedSections(in itemOrder: [String: [String]]) -> [MenuBarSectionName] {
        [.hidden, .alwaysHidden].filter { !(itemOrder[$0.rawValue] ?? []).isEmpty }
    }

    /// The Apple scope of a profile: the keys of every Apple-owned live item, decided from the item (an Apple
    /// item outside /Applications is keyed by its executable name), and those of the ones the profile lists.
    @MainActor
    static func appleScope(listed: Set<String>, items: [MenuBarItem], key: (MenuBarItem) -> String?) -> AppleScope {
        let canonicalListed = Set(listed.map(MenuBarItemTag.canonicalPersistentIdentifier))
        var owned = Set<String>(), listedKeys = Set<String>()
        for item in items where OrderWriteOrigin.isAppleOwned(item) {
            guard let itemKey = key(item) else { continue }
            owned.insert(itemKey)
            if canonicalListed.contains(MenuBarItemTag.canonicalPersistentIdentifier(item.uniqueIdentifier)) { listedKeys.insert(itemKey) }
        }
        return AppleScope(owned: owned, listed: listedKeys)
    }
}

/// A profile switch under Rebrab's controller (ADR 0014, M1 notes).
extension MenuBarItemManager {
    /// Defer cache refresh, relocation, persistence, image cleanup, and notification until the outer cacheGate is released.
    /// Inline recursion is rejected and leaves stale items; uiSettleDelay lets WindowServer settle moves and windowID churn.
    func scheduleDeferredCacheRefresh() {
        Task { [weak self] in
            try? await Task.sleep(for: MenuBarItemManager.uiSettleDelay)
            guard let self else { return }
            // Skip reapplying to avoid a windowID-churn dispatch loop; uncheckedCacheItems still updates and saves.
            await self.cacheItemsRegardless(
                skipRecentMoveCheck: true,
                skipSavedLayoutApply: true
            )
            guard let appState = self.appState else { return }
            appState.imageCache.performCacheCleanup()
            await appState.imageCache.recaptureNow(sections: MenuBarSection.Name.allCases)
        }
    }

    /// Keys sections and order per item because multiple Control Center items share a bundle ID.
    /// - Returns: false for missing app state or engine; true for cancellation by a newer apply or an empty order.
    func applyProfileLayout(
        pinnedHidden: Set<String>,
        pinnedAlwaysHidden: Set<String>,
        sectionOrder: [String: [String]],
        itemSectionMap: [String: String],
        itemOrder: [String: [String]],
        source: ApplySource = .profile,
        override: ProfileEdit.Deferred? = nil,
        groups: ProfileGroups = .leave,
        input: SpacerAssignmentResolver.Input = .local,
        existingHold: RepairLane.Hold? = nil
    ) async -> Bool {
        // MARK: Phase 0: gate on startup settling

        // cacheItemsRegardless skips restore during settling, which would silently shadow these moves.
        // performSetup re-entry can replace the settling task, so the wait follows the replacement.
        // Not while a caller holds the lane: a settle's end can apply the profile, which would wait for that lane. The
        // caller refuses a bar still settling, or a settle's end work still running, instead (LayoutBackups.inPreimageLane,
        // #473). settled() returns at once while end work runs: that work awaits this apply, so waiting for it would deadlock.
        if existingHold == nil { await barSettling.settled() }
        guard !Task.isCancelled else { return LayoutApplyReport.superseded() }

        // Taken before any state is armed, so a superseded profile leaves nothing behind, and held so repairs write neither mid-assignment nor mid-order.
        // A caller already holding it (Restore, Rebuild: LayoutBackups.inPreimageLane) passes its hold, and gives it back.
        guard !LayoutApplyReport.refusesLane(source: source, carrying: override), let hold = await laneHold(existingHold) else { return LayoutApplyReport.superseded() }
        defer { leaveLane(hold, takenHere: existingHold == nil) }

        // MARK: Phase 1: persist state and arm in-flight flags

        if source == .profile, LayoutApplyReport.current?.admitsProfileLayout() == false { return false }

        // An override's layout (Rebuild, Restore) is read now, in the lane; nil: it can't read the bar, so nothing is armed or written. savedOrder keeps its source order and skips profile state; relocateNewLeftmostItems handles its late arrivals.
        guard let layout = ProfileEdit.InLane.resolve(override, requested: ProfileEdit.InLane(edit: nil, pinnedHidden: pinnedHidden, pinnedAlwaysHidden: pinnedAlwaysHidden, itemSectionMap: itemSectionMap, itemOrder: itemOrder, input: input)) else { return LayoutApplyReport.barUnreadable() }
        guard layout.input.allowsCommit(to: appState?.spacerManager) else { return false }
        let (pinnedHidden, pinnedAlwaysHidden, itemSectionMap, itemOrder, sectionOrder) = (layout.pinnedHidden, layout.pinnedAlwaysHidden, layout.itemSectionMap, layout.itemOrder, override == nil ? sectionOrder : layout.itemOrder)
        armProfileState(
            source: source,
            pinnedHidden: pinnedHidden,
            pinnedAlwaysHidden: pinnedAlwaysHidden,
            sectionOrder: sectionOrder,
            itemSectionMap: itemSectionMap,
            itemOrder: itemOrder
        )
        // Every way out clears the gate. The early returns used to leave it set, keeping saved-layout apply, normalization and the order mirror off.
        defer { clearProfileState(source: source) }

        // Both apply sources must prevent the cache from saving intermediate positions.
        isRestoringItemOrder = true
        isRestoringItemOrderTimestamp = .now
        defer {
            isRestoringItemOrder = false
            isRestoringItemOrderTimestamp = nil
        }

        guard let appState else { return false }
        // Edits recorded before the switch could write the old layout back.
        appState.layoutUndo.removeAllActions()
        guard !itemOrder.isEmpty else {
            MenuBarItemManager.diagLog.debug("applyProfileLayout: no item order, skipping")
            landProfileGroupsDroppingNoFolder(groups, spacers: layout.input.descriptors)
            LayoutApplyReport.current?.didCommit?()
            persistProfileStateOnSuccess(source: source, controller: appState.menuBarManager.sectionController)
            await verifySwitchedProfile(source)
            return true
        }

        // MenuBarAgent hosts every item, so membership uses the section controller's assignments, not window moves.
        guard await applyProfileLayoutToController(
            appState: appState,
            itemSectionMap: itemSectionMap,
            itemOrder: itemOrder,
            source: source,
            override: layout.edit,
            groups: groups,
            input: layout.input,
            permit: StoreWritePermit(hold)
        ) else { return false }
        await verifySwitchedProfile(source)
        scheduleDeferredCacheRefresh()
        return true
    }

    private func verifySwitchedProfile(_ source: ApplySource) async {
        if source == .profile { await LayoutApplyReport.current?.verifyProfileLayout() }
    }

    /// The caller's hold, so the apply runs in the caller's turn of the lane and nothing commits between the caller's
    /// checks and the apply (wringer 03#6); otherwise the lane, requested and entered for this apply. Nil when the wait
    /// was cancelled.
    private func laneHold(_ existing: RepairLane.Hold?) async -> RepairLane.Hold? {
        if let existing { return existing }
        repairs.request(.profileLayoutApply, cause: .profileApplied)
        return await repairs.enter(.profileLayoutApply, priority: .user)
    }

    /// Gives the lane back if this apply took it; a caller's hold is the caller's to give back.
    private func leaveLane(_ hold: RepairLane.Hold, takenHere: Bool) {
        if takenHere { repairs.leave(hold) }
    }

    func applyProfileLayoutToController(
        appState: AppState,
        itemSectionMap: [String: String],
        itemOrder: [String: [String]],
        source: ApplySource,
        override: ProfileEdit?,
        groups: ProfileGroups,
        input: SpacerAssignmentResolver.Input,
        permit: borrowing StoreWritePermit
    ) async -> Bool {
        let controller = appState.menuBarManager.sectionController
        guard controller.isOperational else {
            MenuBarItemManager.diagLog.error("applyProfileLayout (macOS 27): no section controller")
            return false
        }

        // Controller assignments drive the assertion and persist via Thaw.simpleSectionAssignment; only profiles overwrite them.
        // Mirror savedSectionOrder from the controller, since restoring its lagging copy on windowID changes undoes user drags.
        if source.commitsLayout {
            await applyProfileAsUserEdit(itemSectionMap: itemSectionMap, itemOrder: itemOrder, controller: controller, override: override, groups: groups, input: input, permit: permit)
        } else {
            await ExplicitLayoutEdit.outside { await rebalanceAfterProfileApply(permit: permit) }
        }

        MenuBarItemManager.diagLog.info("applyProfileLayout (macOS 27): applied \(controller.sectionAssignment.count) assignment(s)")

        persistProfileStateOnSuccess(source: source, controller: controller)
        return true
    }

    func rebalanceAfterProfileApply(permit: borrowing StoreWritePermit) async {
        let items = await MenuBarItem.getMenuBarItems(option: .activeSpace)
        _ = await rebalanceOverflowIfNeeded(items: items, reason: .profileApply, permit: permit)
    }

    /// Applies a profile's sections and order as the user's own edit: picked, or switched to by a trigger the
    /// user set, a profile is user intent, and its order includes the user's items. What it moved is read
    /// against the record before it commits, so an item in macOS's overflow that it leaves in place stays put,
    /// and Apple's items are written only when its order lists them. Concealed sections are written at once,
    /// as a Layout edit's are (Standard never draws them).
    /// With override (Rebuild's edit, ProfileEdit.InLane), the apply carries exactly that edit, nothing of a
    /// surrounding one unioned in.
    @discardableResult
    func applyProfileAsUserEdit(
        itemSectionMap: [String: String],
        itemOrder: [String: [String]],
        controller: any MenuBarSectionControlling,
        override: ProfileEdit?,
        groups: ProfileGroups,
        input: SpacerAssignmentResolver.Input = .local,
        permit: borrowing StoreWritePermit
    ) async -> Bool {
        let edit = prepareProfileEdit(itemSectionMap: itemSectionMap, itemOrder: itemOrder, controller: controller, override: override, input: input)
        return await edit.apply(
            concealed: ProfileEdit.concealedSections(in: itemOrder),
            commit: {
                let receipt = commitProfile(groups: groups, itemSectionMap: itemSectionMap, itemOrder: itemOrder, to: controller, input: input)
                LayoutApplyReport.current?.didCommit?()
                if let receipt {
                    LayoutApplyReport.current?.noteSpacersKeptVisible(receipt.correctedInLiveRecord)
                    if receipt.onlyCorrectedSpacers { return }
                }
                profileOrderHold = ProfileOrderHold(startedAt: .now)
            },
            shouldApplyOrder: { SpacerOrderProtection.current?.onlyCorrection != true },
            // Visible items have live AX elements, but only profiles reconcile synthetically; assignment mirroring owns membership.
            applyVisible: { await applySectionItemOrder(sections: [.visible], controller: controller, reason: .profileApply, permit: permit) },
            writeConcealed: { await writeConcealedOrderNow(in: $0) },
            rebalance: { await rebalanceAfterProfileApply(permit: permit) }
        )
    }

    /// Commits a profile's layout at once as the user's edit (the swap's immediate membership) and returns the
    /// edit, so the work that follows carries the same.
    @discardableResult
    func commitProfileEdit(
        itemSectionMap: [String: String],
        itemOrder: [String: [String]],
        to controller: any MenuBarSectionControlling
    ) -> ProfileEdit {
        let edit = profileEdit(itemSectionMap: itemSectionMap, itemOrder: itemOrder, controller: controller, correctingSpacers: false)
        edit.run {
            if let controller = controller as? RebrabSectionController {
                controller.commitProfileLayout(itemSectionMap: itemSectionMap, itemOrder: itemOrder, correctingSpacers: false)
            } else {
                controller.applyProfileLayout(itemSectionMap: itemSectionMap, itemOrder: itemOrder)
            }
        }
        return edit
    }

    /// Filters the inherited or Rebuild targets against the same proposed record the controller will commit.
    func prepareProfileEdit(
        itemSectionMap: [String: String],
        itemOrder: [String: [String]],
        controller: any MenuBarSectionControlling,
        override: ProfileEdit?,
        input: SpacerAssignmentResolver.Input
    ) -> ProfileEdit {
        var edit = override ?? profileEdit(itemSectionMap: itemSectionMap, itemOrder: itemOrder, controller: controller, input: input).union(.current)
        if let preview = (controller as? RebrabSectionController)?.previewProfile(itemSectionMap: itemSectionMap, itemOrder: itemOrder, input: input) {
            edit.moved = preview.allowedMoves(edit.moved)
        }
        return edit
    }

    /// Computes the position-table scope (``profileEdit``), then calls ``beforeApply`` immediately before the commit. Like
    /// ``commitProfileEdit``, a swap's commit leaves spacer assignments as they are: Swap and Swap Back never move Rebrab's own
    /// items (SwapEnvironment.canHide). Returns nil without committing when ``beforeApply`` returns false.
    @discardableResult
    func commitProfileEditIfAllowed(
        itemSectionMap: [String: String],
        itemOrder: [String: [String]],
        to controller: any MenuBarSectionControlling,
        beforeApply: @MainActor () -> Bool
    ) -> ProfileEdit? {
        let edit = profileEdit(itemSectionMap: itemSectionMap, itemOrder: itemOrder, controller: controller, correctingSpacers: false)
        guard beforeApply() else { return nil }
        edit.run {
            if let controller = controller as? RebrabSectionController {
                controller.commitProfileLayout(itemSectionMap: itemSectionMap, itemOrder: itemOrder, correctingSpacers: false)
            } else {
                controller.applyProfileLayout(itemSectionMap: itemSectionMap, itemOrder: itemOrder)
            }
        }
        return edit
    }

    /// What a profile switch may write, read before it commits.
    func profileEdit(
        itemSectionMap: [String: String],
        itemOrder: [String: [String]],
        controller: any MenuBarSectionControlling,
        correctingSpacers: Bool = true,
        input: SpacerAssignmentResolver.Input = .local
    ) -> ProfileEdit {
        let moved = (controller as? RebrabSectionController)?.movedByProfile(
            itemSectionMap: itemSectionMap, itemOrder: itemOrder, correctingSpacers: correctingSpacers, input: input
        ) ?? []
        let items = itemCache.managedItems
        let store = MenuBarPositionStoreProvider.current
        let positions = store.currentPositions()
        let keys = Array(positions.keys)
        let apple = ProfileEdit.appleScope(listed: Set(itemOrder.values.joined()), items: items) {
            store.resolveKey(for: $0, existingKeys: keys, positions: positions, liveItems: items)
        }
        ProfileEdit.afterPositionScopeRead?()
        return ProfileEdit(moved: moved, apple: apple)
    }
}
