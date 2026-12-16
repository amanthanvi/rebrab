//
//  MenuBarControlSession+Resilience.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import MenuBarModel
import Observation

/// The session's resilience (M2 S2): MenuBarAgent restarts, drift correction and the once-a-launch snapshot prune.
extension MenuBarControlSession {
    /// The prune waits at least this long after launch, past the late login looks (LateLoginArrivals).
    static let pruneDelay = Duration.seconds(120)
    /// Then looks for a settled, steady, unlocked bar this often.
    static let pruneRetry = Duration.seconds(60)
    /// And gives up after this many looks find no items at all (no Accessibility, say): the next launch tries again.
    static let pruneEmptyLooks = 10

    func startResilience(controller: RebrabSectionController, appState: AppState) {
        // Once a session: a second start replaces the first.
        stopResilience()
        observeMenuBarAgentRestarts()
        // Offers to force quit an app that stopped responding, and refreshes a stuck menu bar (MB-SEC-028, 063).
        ownerHealth.start()
        let corrector = DriftCorrector(environment: driftEnvironment(controller: controller, appState: appState))
        driftCorrector = corrector
        // An edit, a profile apply or an adopted ⌘-drag changes the record: a pending correction would write the old order.
        resilienceObservations = [
            controller.layoutChanges.sink { [weak corrector] in corrector?.callOff() },
            controller.revealedSectionChanges.sink { [weak corrector] _ in corrector?.callOff() },
        ] + RevealRoomTransitions.ending(controller, invalidations: appState.displayEnvironment.invalidations, sleeps: RevealRoomTransitions.sleeps)
        // A ⌘-drag starting or ending calls a correction off, even when it reveals nothing.
        // The loops hold neither the app's state nor the corrector; stopResilience ends them.
        resilienceTasks.append(Task { @MainActor [weak appState, weak corrector] in
            for await _ in Observations({ [weak appState] in appState?.isDraggingMenuBarItem }) {
                corrector?.callOff()
            }
        })
        observePlacementEdits(controller: controller, appState: appState)
        // Manual arrangement stops it; leaving Manual starts it again.
        resilienceTasks.append(Task { @MainActor [weak appState, weak corrector] in
            var manual = false
            for await mode in Observations({ [weak appState] in appState?.settings.layout.menuBarArrangementMode }) {
                corrector?.updateRunning()
                if manual, mode == .automatic { await appState?.itemManager.restoreTemporaryPlacement() }
                manual = mode == .manual
            }
        })
        corrector.updateRunning()
        resilienceTasks.append(Task { @MainActor [weak controller, weak appState] in
            try? await Task.sleep(for: Self.pruneDelay)
            var emptyLooks = 0
            while !Task.isCancelled, emptyLooks < Self.pruneEmptyLooks {
                guard let controller, let manager = appState?.itemManager else { return }
                if Self.barIsSettledForPrune(manager) {
                    controller.pruneRetainedSnapshotsNow()
                    return
                }
                emptyLooks = manager.itemCache.isEmpty ? emptyLooks + 1 : 0
                try? await Task.sleep(for: Self.pruneRetry)
            }
        })
        // Quitting ends the ticks and tasks before the app's state goes.
        resilienceObservations.append(
            NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
                .sink { [weak self] _ in MainActor.assumeIsolated { self?.stopResilience() } }
        )
    }

    private func observePlacementEdits(controller: RebrabSectionController, appState: AppState) {
        // A menu may close while an edit holds the table. Restore once that edit has settled.
        resilienceTasks.append(Task { @MainActor [weak appState, weak controller] in
            var wasEditing = false
            for await editing in Observations({ [weak appState] in
                guard let appState else { return false }
                return appState.isDraggingMenuBarItem || appState.itemManager.isApplyingProfileLayout || appState.itemManager.isResettingLayout
            }) {
                if wasEditing, !editing, controller?.mayHaveTemporaryPosition == true {
                    await appState?.itemManager.restoreTemporaryPlacement()
                }
                wasEditing = editing
            }
        })
    }

    /// Stops the resilience work: on quit, Restore and Quit and the restore flag, and before a second start. A
    /// stand-down stops only the ticks (updateDriftCorrection).
    func stopResilience() {
        driftCorrector?.stop()
        driftCorrector = nil
        resilienceTasks.forEach { $0.cancel() }
        resilienceTasks = []
        resilienceObservations = []
        restartTask?.cancel()
        restartTask = nil
        agentRestarts?.stop()
        agentRestarts = nil
        // Nothing restarts MenuBarAgent or asks to force quit during Restore and Quit or after quit.
        ownerHealth.stop()
    }

    /// The bar the prune may judge: settled, read steadily (no identity change waiting to be confirmed), with the
    /// screen unlocked.
    static func barIsSettledForPrune(_ manager: MenuBarItemManager) -> Bool {
        !manager.barSettling.isSettling && !manager.signatureStabilityGate.isPending && !ScreenLock.isLocked
            && !manager.itemCache.isEmpty
    }

    // MARK: MenuBarAgent restarts

    private func observeMenuBarAgentRestarts() {
        guard agentRestarts == nil else { return }
        let watcher = MenuBarAgentRestartWatcher { [weak self] in self?.noteMenuBarAgentRestarted() }
        watcher.start()
        agentRestarts = watcher
    }

    /// One restart handled at a time: a newer restart replaces the one still running.
    func noteMenuBarAgentRestarted() {
        // What macOS had folded was the old agent's (M2 S3).
        BarObservation.shared.invalidate()
        appState?.nativeOverflowPresence.didResetEngine(displays: Set(NSScreen.screens.map(\.displayID)))
        restartTask?.cancel()
        restartTask = Task { @MainActor [weak self] in
            await self?.menuBarAgentRestarted()
            // A newer restart cancelled this one and holds the slot.
            if !Task.isCancelled { self?.restartTask = nil }
        }
    }

    /// A new MenuBarAgent draws every app until hiding is in force again: the assertion goes back first, then the
    /// layout is applied and only then is the bar read again, so nothing Rebrab didn't plan is written.
    func menuBarAgentRestarted() async {
        diagLog.info("MenuBarAgent restarted")
        driftCorrector?.callOff()
        // Room ends first (#132 round 1, item 6). The old assertion made it, so the plan without it is installed instead
        // of the old one, retried as a reinstall is.
        if let controller, controller.endRoom(because: "MenuBarAgent restarted") {
            await mechanism.menuBarAgentRestarted(installing: { try await controller.applyNowReportingFailure() })
        } else {
            await mechanism.menuBarAgentRestarted()
        }
        guard !Task.isCancelled else { return }
        await controller?.applyNow()
        guard !Task.isCancelled else { return }
        await appState?.itemManager.cacheItemsRegardless(skipRecentMoveCheck: true)
    }

    /// Stand-downs, grants and the arrangement mode decide whether drift correction runs at all.
    func updateDriftCorrection() {
        driftCorrector?.updateRunning()
    }

    // MARK: Drift correction

    private func driftEnvironment(controller: RebrabSectionController, appState: AppState) -> DriftCorrector.Environment {
        let mechanism = mechanism
        let store = MechanismPositionStore(mechanism: mechanism)
        let lastWalk = WalkedItems()
        return DriftCorrector.Environment(
            shouldRun: { [weak appState] in
                guard let appState else { return false }
                return mechanism.canWriteTable && mechanism.standDownReason == nil && !appState.itemManager.arrangementIsManual
            },
            eligibility: { [weak self, weak controller, weak appState] in
                Self.driftEligibility(controller: controller, appState: appState, mechanism: mechanism, restarting: self?.restartTask != nil)
            },
            tableValues: { Self.tableValues(store) },
            readDrawn: {
                await Self.readDrawn(store: store) {
                    let walk = await MenuBarItem.getFreshMenuBarItemsForMove()
                    lastWalk.items = walk ?? []
                    return walk
                }
            },
            walked: { lastWalk.items },
            userWorkIsWaiting: { [weak appState] in appState?.itemManager.repairs.userWorkIsWaiting ?? true },
            recordedVisible: { [weak controller] in controller?.sectionItemOrder[.visible] ?? [] },
            lastUserDragEnd: { [weak appState] in appState?.itemManager.lastUserMenuBarDragEnd },
            keys: { items, peers in
                let positions = store.readPositions()
                let keys = Array(positions.keys)
                return Dictionary(items.compactMap { item in
                    store.resolveKey(for: item, existingKeys: keys, positions: positions, liveItems: peers).map { (item.canonicalIdentifier, $0) }
                }, uniquingKeysWith: { first, _ in first })
            },
            write: { [weak controller, weak appState] prepare in
                await Self.writeDriftCorrection(
                    manager: appState?.itemManager,
                    prepare: prepare,
                    tableValues: { Self.tableValues(store) },
                    apply: { order, permit in
                        guard let controller, let manager = appState?.itemManager else { return }
                        await manager.applySectionItemOrder(
                            sections: [.visible], controller: controller, orderOverride: [.visible: order], reason: .driftCorrection, permit: permit
                        )
                    }
                )
            },
            withdraw: { [weak appState] in appState?.itemManager.repairs.withdraw(.driftCorrection) }
        )
    }

    /// The items one bar draws, without macOS's overflow and items parked off it. Nil, so nothing counts, when an app
    /// couldn't be read afresh, the walk found nothing, or there's no table to place the overflow by. `displays` are those an
    /// item's centre must be on; nil reads the live ones (`BarAxis.liveDisplayBounds()`), and tests give a fixed bar.
    static func readDrawn(
        store: MechanismPositionStore,
        displays: [CGRect]? = nil,
        walk: @MainActor () async -> [MenuBarItem]?
    ) async -> [MenuBarItem]? {
        guard let items = await walk(), !items.isEmpty, let table = store.readTable() else { return nil }
        // Only what the bar draws: neither macOS's overflow nor an item concealed in a section (BarPlace.hidden).
        let places = store.barPlaces(among: items, in: table, peers: items)
        let bounds = displays ?? BarAxis.liveDisplayBounds()
        let drawn = items.filter {
            places[$0.uniqueIdentifier] == .bar && !$0.isParkedOffMenuBarBand(among: items, screens: bounds)
        }
        // Nothing on the bar is what a missing bar read looks like.
        return drawn.isEmpty ? nil : drawn
    }

    /// The order table's values, or nil when it can't be read (an empty table reads as nil too).
    static func tableValues(_ store: MechanismPositionStore) -> [String: Double]? {
        let values = store.readRawPositions()
        return values.isEmpty ? nil : values
    }

    static func driftEligibility(
        controller: RebrabSectionController?,
        appState: AppState?,
        mechanism: MenuBarMechanism,
        restarting: Bool = false
    ) -> DriftCorrection.Eligibility {
        guard let controller, let appState else { return DriftCorrection.Eligibility(canWriteTable: false) }
        let manager = appState.itemManager
        var eligibility = DriftCorrection.Eligibility(
            isRevealed: controller.revealedSection != nil,
            isUserDragging: appState.isDraggingMenuBarItem,
            dragNotYetMirrored: manager.savedOrderMirrorGate.mirrorIsBehind(userDragEndedAt: manager.lastUserMenuBarDragEnd),
            editOrMoveInFlight: manager.authoredVisibleOrderPendingPhysicalApply || manager.authoredVisibleOrderApply.isPending
                || manager.profileOrderHold != nil || manager.isApplyingProfileLayout || manager.isResettingLayout
                || manager.moveActivity.occurred(within: .seconds(2))
                // A New Items placement between its commit and its move, and its move just made (MB-SEC-041).
                || ArrivalPlacement.pending > 0,
            isSettling: manager.barSettling.isSettling,
            arrangementIsManual: manager.arrangementIsManual,
            canWriteTable: mechanism.canWriteTable && mechanism.standDownReason == nil && !manager.menuBarAgentIgnoresPreferredPositions,
            isScreenLocked: ScreenLock.isLocked,
            idleWorkPaused: !IdleGate.shared.mayRunIdleWork,
            agentRestarting: restarting
        )
        // Discovering a full-screen Space can involve another process. No need to ask if a
        // local gate already rules out a correction.
        if eligibility.allowsCorrection {
            eligibility.barHidden = HiddenBarGate.isBarDrawn(mechanism) == false
        }
        return eligibility
    }

    /// One drift pass: takes the lane, asks for the order and scope, writes under the scope, and says what came of it:
    /// written when a scope key's value changed, even if the pass was called off meanwhile; unchanged for a refused
    /// or empty write or a table already in order; unreadable when the table can't be read before or after; refused
    /// when the lane or the budget turned it away. The scope ends when the pass returns, so work it started writes
    /// nothing under it.
    static func writeDriftCorrection(
        manager: MenuBarItemManager?,
        prepare: @MainActor () async -> (order: [String], scope: DriftCorrectionScope.Scope)?,
        tableValues: @MainActor () -> [String: Double]?,
        apply: @MainActor (_ order: [String], _ permit: borrowing StoreWritePermit) async -> Void
    ) async -> DriftCorrector.WriteResult {
        guard let manager else { return .refused }
        manager.repairs.request(.driftCorrection, cause: .driftDetected)
        // Automatic priority: AutomaticWriteBudget and user input can still turn it away.
        guard let hold = await manager.repairs.enter(.driftCorrection) else { return .refused }
        defer { manager.repairs.leave(hold) }
        guard let prepared = await prepare() else { return .unchanged }
        defer { prepared.scope.token.end() }
        // A table that can't be read before the write gives nothing to compare: nothing is written or counted.
        guard let before = tableValues().map({ Self.values(of: prepared.scope.keys, in: $0) }) else { return .unchanged }
        await DriftCorrectionScope.$current.withValue(prepared.scope) {
            await apply(prepared.order, StoreWritePermit(hold))
        }
        guard let after = tableValues().map({ Self.values(of: prepared.scope.keys, in: $0) }) else { return .unreadable }
        guard before != after else { return .unchanged }
        await manager.cacheItemsRegardless(skipRecentMoveCheck: true)
        return .wrote
    }

    private static func values(of keys: Set<String>, in table: [String: Double]) -> [String: Double] {
        table.filter { keys.contains($0.key) }
    }

    // MARK: Retained snapshot prune

    /// Every item the saved profiles and item groups name, as the record keys them. Nil skips pruning while the
    /// groups, any profile, or the profile list is unreadable, or when the list differs from what ProfileManager holds.
    static func savedLayoutIdentifiers(in profileManager: ProfileManager, groups: MenuBarItemGroupSet?) -> Set<String>? {
        guard let groups, profileManager.manifestLoadError == nil,
              let listed = listedProfileIDs(manifest: profileManager.manifestURL),
              listed == Set(profileManager.profiles.map(\.id))
        else { return nil }
        var identifiers = Set(groups.groups.flatMap(\.memberIdentifiers).map(SectionLayoutRecord.key))
        for metadata in profileManager.profiles {
            guard let layout = try? profileManager.loadProfile(id: metadata.id).menuBarLayout else { return nil }
            identifiers.formUnion(named(in: layout))
        }
        return identifiers
    }

    /// Every item a saved layout names: its section orders, its section map and its item groups.
    static func named(in layout: MenuBarLayoutSnapshot) -> Set<String> {
        var named = Set(layout.savedSectionOrder.values.joined())
        named.formUnion((layout.itemOrder ?? [:]).values.joined())
        named.formUnion((layout.itemSectionMap ?? [:]).keys)
        named.formUnion(layout.itemGroups?.groups.flatMap(\.memberIdentifiers) ?? [])
        return Set(named.map(SectionLayoutRecord.key))
    }

    /// The profile IDs the list on disk holds, decoded as ProfileManager decodes it: none when there's no list yet in
    /// a Profiles folder that can be read, nil when the folder can't be read, or the list exists but can't be read or
    /// decoded, an empty file included. ProfileManager then lists no profiles, which would read as none naming
    /// anything.
    static func listedProfileIDs(manifest: URL) -> Set<UUID>? {
        guard FileManager.default.fileExists(atPath: manifest.path) else {
            // Absent only by a listing that worked and doesn't name it.
            let listing = try? FileManager.default.contentsOfDirectory(atPath: manifest.deletingLastPathComponent().path)
            guard let listing, !listing.contains(manifest.lastPathComponent) else { return nil }
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: manifest), let list = try? decoder.decode([ProfileMetadata].self, from: data) else { return nil }
        return Set(list.map(\.id))
    }
}

/// The last walk drift correction made, kept for the keys it resolves among.
@MainActor
private final class WalkedItems {
    var items: [MenuBarItem] = []
}

extension MenuBarControlSession {
    /// The owner-health monitor this session starts and stops with its resilience work (the app's own).
    var ownerHealth: OwnerHealthMonitor {
        OwnerHealthMonitor.shared
    }
}
