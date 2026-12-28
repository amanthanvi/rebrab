//
//  SwapEnvironment+Live.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

private let swapLog = DiagLog(category: "Swap")

extension SwapEnvironment {
    #if DEBUG
    /// Test hook invoked synchronously right after the final authorization check passes in
    /// `LiveSession.commitAuthorized`'s `beforeApply`, before `persistBeforeApply()` runs (wringer 01#8). Debug only:
    /// the order-write path carries no test seam into Release (#437).
    @TaskLocal static var afterFinalAuthorizationPassed: (@MainActor () -> Void)?
    #endif

    /// Per-operation authorization and prepared-apply state for one live swap or swap-back invocation.
    @MainActor
    private final class LiveSession {
        private weak var manager: MenuBarManager?
        private let itemManager: MenuBarItemManager
        private let controller: any MenuBarSectionControlling
        private let forRecovery: Bool
        private var authorization: RevealGate.SwapAuthorization?

        init(
            manager: MenuBarManager,
            itemManager: MenuBarItemManager,
            authorization: RevealGate.SwapAuthorization?,
            forRecovery: Bool
        ) {
            self.manager = manager
            self.itemManager = itemManager
            self.controller = manager.sectionController
            self.forRecovery = forRecovery
            self.authorization = forRecovery ? nil : (authorization ?? manager.revealGate.immediateSwapAuthorization())
        }

        func isAllowed() -> Bool {
            forRecovery || authorization.flatMap { manager?.revealGate.allowsSwapCommit($0) } == true
        }

        func prepare() -> Set<String> {
            guard let manager else { return [] }
            let hideRevealed: (RevealGate.OwnSwapHideToken?) -> Void = { token in
                if let revealed = manager.sections.first(where: { !$0.isHidden }) {
                    revealed.hide(using: manager, ownSwapHide: token)
                }
            }
            if !forRecovery, let current = authorization {
                authorization = manager.revealGate.consumeSwapGrantDuringOwnHide(current, hide: hideRevealed)
            } else {
                hideRevealed(nil)
            }
            return itemManager.suspendExplicitOrderApplyForSwap()
        }

        func restorePrepared(_: Set<String>, stopped: Bool) {
            guard itemManager.authoredVisibleOrderApply.suspended != nil else { return }
            if !stopped {
                itemManager.resumeSuspendedExplicitOrderApplyIfUnchanged()
                return
            }
            // Stopped by a replacement (e.g. Restore Backup): keep ownership in `suspended` so `repairs.onLaneIdle`
            // resumes it if the replacement refuses, or `noteSupersedingLayoutCommitted` suppresses it if it commits.
            // If no replacement takes the lane at all, resume once the next turn sees the lane idle.
            Task { @MainActor [itemManager] in
                await Task.yield()
                if itemManager.repairs.isLaneIdle {
                    itemManager.resumeSuspendedExplicitOrderApplyIfUnchanged()
                }
            }
        }

        func commitAuthorized(
            _ layout: SwapLayout,
            persistBeforeApply: @MainActor () -> Void
        ) -> ((@escaping @MainActor () async -> Void) -> Task<Void, Never>)? {
            guard let edit = itemManager.commitProfileEditIfAllowed(
                itemSectionMap: layout.sectionMap,
                itemOrder: layout.order,
                to: controller,
                beforeApply: {
                    guard isAllowed() else { return false }
                    #if DEBUG
                    SwapEnvironment.afterFinalAuthorizationPassed?()
                    #endif
                    persistBeforeApply()
                    return true
                }
            ) else {
                return nil
            }
            SwapEnvironment.saveRecordIfUnsaved(of: controller)
            itemManager.noteSupersedingLayoutCommitted()
            itemManager.adoptControllerOrder(from: controller)
            return edit.task
        }
    }

    /// The live system the swap reads and writes (SwapController). A recovery its caller runs in its own turn of the lane
    /// (Rebuild, wringer 03#6) passes that hold: the swap's lane is that turn, given back by the caller.
    static func live(
        appState: AppState,
        manager: MenuBarManager,
        authorization: RevealGate.SwapAuthorization? = nil,
        forRecovery: Bool = false,
        holding held: RepairLane.Hold? = nil
    ) -> SwapEnvironment {
        let itemManager = appState.itemManager
        let controller = manager.sectionController
        let session = LiveSession(
            manager: manager,
            itemManager: itemManager,
            authorization: authorization,
            forRecovery: forRecovery
        )
        return SwapEnvironment(
            revealLockAllows: session.isAllowed,
            zenAllowsSwapIn: { [weak manager] in manager?.isZenModeActive != true },
            layoutHeld: { [weak manager] in manager?.layoutHold?.newerVersion },
            layout: { [weak appState] in appState.flatMap { recordLayout(appState: $0, controller: controller) } },
            canHide: { [itemManager] identifier in
                canHide(identifier, item: item(identifier, in: itemManager), backend: MenuBarBackendProvider.current)
            },
            layoutApplying: { [weak appState] in appState.map(layoutApplying(appState:)) ?? false },
            layoutEditPending: { [itemManager] in
                (itemManager.authoredVisibleOrderApply.isPending && itemManager.authoredVisibleOrderApply.isExplicit)
                    || MenuBarItemManager.concealedEditsPending > 0 || ArrivalPlacement.pending > 0
            },
            barReadable: {
                // An empty read is no read (an auto-hidden bar's): nothing on the bar could be placed.
                MechanismPositionStore(mechanism: .shared).barSnapshot() != nil && NSScreen.screens.first?.isSystemMenuBarDrawn() != false
            },
            drawn: { [itemManager] identifiers in drawn(identifiers, in: itemManager) },
            drawnOrder: { await drawnOrder(controller: controller) },
            name: { [itemManager, weak manager] in screenedItemName($0, in: itemManager, manager: manager) },
            appName: { [weak manager] in screenedAppName(bundleID: $0, fallback: $1, manager: manager) },
            isScreened: { [weak manager] in manager?.revealGate.isScreened($0) == true },
            isAppScreened: { [weak manager] in manager?.revealGate.hasLockedItem(forOwner: $0) == true },
            membershipSettled: membershipSettled(itemManager, holding: held),
            enterLane: { [itemManager] in
                if held != nil { return {} }
                itemManager.repairs.request(.profileLayoutApply, cause: .profileApplied)
                guard let hold = await itemManager.repairs.enter(.profileLayoutApply, priority: .user) else { return nil }
                return { itemManager.repairs.leave(hold) }
            },
            prepare: session.prepare,
            restorePrepared: session.restorePrepared,
            commit: { [itemManager] layout in commitLayout(layout, itemManager: itemManager, controller: controller) },
            commitAuthorized: session.commitAuthorized,
            verifyCommitted: { [weak manager] in verifyCommitted($0, controller: manager?.sectionController) },
            savedRecord: { savedRecord(of: controller) },
            applyArrivingOrder: { [itemManager] arriving in await applyOrder(arriving, itemManager: itemManager) },
            show: { symbol, text in
                swapLog.info("swap said: \(text)")
                // A warning is a sentence, often with a way out, so it stays as long as the app's other warnings do.
                let warning = symbol == "exclamationmark.triangle"
                RebrabHUD.show(symbol: symbol, text: "\(text)", displayDuration: warning ? .seconds(4) : RebrabHUD.duration)
            }
        )
    }

    /// Whether the running section controller now holds traded, membership and order: Rebrab's controller by the record
    /// read back from its defaults, which it saves as it commits; any other (a test's) by the order it committed. False
    /// without a running controller.
    static func verifyCommitted(_ traded: SwapSections.TradeBack, controller: (any MenuBarSectionControlling)?) -> Bool {
        guard let controller, controller.isOperational else { return false }
        if let rebrab = controller as? RebrabSectionController {
            return SwapSections.matches(expected: traded, saved: SectionLayoutRecord.load(from: rebrab.defaults))
        }
        let committed = SwapLayout(sectionMap: [:], order: OrderRecording.savedOrder(from: controller.sectionItemOrder))
        return SwapSections.matches(expected: traded, actual: committed)
    }

    /// The record Rebrab's running controller last saved to its defaults, as a trade back with no memory trades it (R462
    /// F2). `.running` when it's the one the controller runs, when none was ever saved, and for another controller.
    static func savedRecord(of controller: any MenuBarSectionControlling) -> SwapSavedRecord {
        guard let rebrab = controller as? RebrabSectionController, rebrab.defaults.object(forKey: SectionLayoutRecord.defaultsKey) != nil
        else { return .running }
        guard let saved = SectionLayoutRecord.load(from: rebrab.defaults) else { return .unreadable }
        guard saved.assignment != rebrab.record.assignment || saved.order != rebrab.record.order else { return .running }
        return .saved(SwapLayout(sectionMap: saved.assignment.mapValues(\.rawValue), order: OrderRecording.savedOrder(from: saved.order)))
    }

    /// Saves the record Rebrab's running controller holds when its defaults don't hold it. A commit that changes nothing
    /// saves nothing (RebrabSectionController.commit), so a trade an earlier commit couldn't save, which the running
    /// controller already shows, would stay unsaved however often it's done again; every swap commit ends here, so the
    /// next one saves it and can be verified (R462 S1).
    static func saveRecordIfUnsaved(of controller: any MenuBarSectionControlling) {
        // Never over a saved record this build couldn't read (#474).
        guard let rebrab = controller as? RebrabSectionController, !rebrab.isLayoutHeld,
              SectionLayoutRecord.load(from: rebrab.defaults) != rebrab.record
        else { return }
        rebrab.record.save(to: rebrab.defaults)
    }

    static func canHide(_ identifier: String, item: MenuBarItem?, backend: any MenuBarBackend) -> Bool {
        if ThawMenuBarIdentity.owns(bundleIdentifier: MenuBarItemTag.persistentIdentifierParts(identifier)?.namespace) { return false }
        if let item { return !item.tag.isThawOwnedNamespace && backend.canAssign(item, to: .hidden, experimentalSystemItemHiding: false) }
        // A closed app keeps the recorded rule unless macOS pins its item.
        return !MoveTargeting.namesPinnedSystemItem(identifier)
    }

    /// The wait for a ⌘-drag's membership reading still scheduled. None in a caller's turn of the lane: the reading's
    /// cache pass can move an item, which takes the lane. Rebuild refuses a reading still scheduled once the trade back is
    /// done (LayoutBackups.rebuild).
    private static func membershipSettled(_ itemManager: MenuBarItemManager, holding held: RepairLane.Hold?) -> @MainActor () async -> Void {
        { [itemManager] in
            if held != nil { return }
            await itemManager.manualMembershipTask?.value
        }
    }

    private static func commitLayout(
        _ layout: SwapLayout,
        itemManager: MenuBarItemManager,
        controller: any MenuBarSectionControlling
    ) -> (@escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let edit = itemManager.commitProfileEdit(itemSectionMap: layout.sectionMap, itemOrder: layout.order, to: controller)
        saveRecordIfUnsaved(of: controller)
        // The order the controller committed is the one a section-order apply puts on the bar.
        itemManager.noteSupersedingLayoutCommitted()
        itemManager.adoptControllerOrder(from: controller)
        return edit.task
    }

    private static func applyOrder(
        _ arriving: Set<String>,
        itemManager: MenuBarItemManager
    ) async -> SwapLanding {
        let landing = await itemManager.applySwapOrder(moving: arriving)
        let refused = landing.refused.isEmpty ? "" : "; refused \(landing.refused.count) item(s)"
        swapLog.info("swap: \(arriving.count) item(s) arriving in Visible; order \(landing.confirmed ? "confirmed" : "not confirmed")\(refused)")
        return landing
    }

    private static func screenedItemName(
        _ identifier: String,
        in itemManager: MenuBarItemManager,
        manager: MenuBarManager?
    ) -> String {
        if manager?.revealGate.isScreened(identifier) == true {
            return SwapController.lockedItemPlaceholder
        }
        return item(identifier, in: itemManager).map(MenuBarItemDisplayName.displayName(for:))
            ?? String(identifier.split(separator: ":", maxSplits: 1).last ?? Substring(identifier))
    }

    private static func screenedAppName(
        bundleID: String,
        fallback: String,
        manager: MenuBarManager?
    ) -> String {
        guard let gate = manager?.revealGate, gate.hasLockedItem(forOwner: bundleID) else { return fallback }
        return SwapController.lockedAppPlaceholder
    }

    /// Whether a profile apply, a backup restore, a reset or a session restore is running: a swap, and a new item's
    /// placement (ArrivalPlacement), wait for it.
    static func layoutApplying(appState: AppState) -> Bool {
        let items = appState.itemManager
        return appState.profileManager.layoutTask != nil || items.isApplyingProfileLayout || items.isResettingLayout
            || LayoutBackups.isApplying || MenuBarControlSession.restoring > 0
    }

    /// The cached item with identifier, compared in canonical form: the record and the cache can name an item differently.
    private static func item(_ identifier: String, in itemManager: MenuBarItemManager) -> MenuBarItem? {
        let canonical = MenuBarItemTag.canonicalPersistentIdentifier(identifier)
        return itemManager.managedItems.first { MenuBarItemTag.canonicalPersistentIdentifier($0.uniqueIdentifier) == canonical }
    }

    /// For each of the identifiers the item cache holds, where the bar draws it now; nil when the bar can't be read.
    private static func drawn(_ identifiers: Set<String>, in itemManager: MenuBarItemManager) -> [String: SwapPlace]? {
        let wanted = Dictionary(identifiers.map { (MenuBarItemTag.canonicalPersistentIdentifier($0), $0) }, uniquingKeysWith: { first, _ in first })
        let items = itemManager.managedItems.filter { wanted[MenuBarItemTag.canonicalPersistentIdentifier($0.uniqueIdentifier)] != nil }
        guard let places = LayoutBackups.barPlaces(of: items) else { return nil }
        var result: [String: SwapPlace] = [:]
        for item in items {
            guard let identifier = wanted[MenuBarItemTag.canonicalPersistentIdentifier(item.uniqueIdentifier)] else { continue }
            let place: SwapPlace = switch places[item.uniqueIdentifier] {
            case .bar: .inline
            case .overflow: .overflow
            case .hidden, nil: .hidden
            }
            // Of an item listed twice, the better place stands.
            if result[identifier] != .inline, place != .hidden || result[identifier] == nil { result[identifier] = place }
        }
        return result
    }

    /// Visible's items the bar draws now, left to right, by canonical identifier; nil when the bar can't be read. Items in
    /// macOS's overflow are left out: it stacks them, so their order is unknown.
    private static func drawnOrder(controller: any MenuBarSectionControlling) async -> [String]? {
        let live = await MenuBarItem.getMenuBarItems(option: .activeSpace)
        let visible = live.filter { controller.section(for: $0.uniqueIdentifier) == .visible }
        guard let places = LayoutBackups.barPlaces(of: visible) else { return nil }
        return visible.filter { places[$0.uniqueIdentifier] == .bar }
            .sorted { $0.bounds.minX < $1.bounds.minX }
            .map { MenuBarItemTag.canonicalPersistentIdentifier($0.uniqueIdentifier) }
    }

    /// The sections as the swap reads them: membership and order from the section record; the profile snapshot (closed
    /// apps kept, transient Control Center widgets left out) adds only what the record doesn't list. Nil, so the swap
    /// refuses, when the bar can't be read (ProfileCaptureError).
    private static func recordLayout(appState: AppState, controller: any MenuBarSectionControlling) -> SwapLayout? {
        let snapshot: MenuBarLayoutSnapshot
        do {
            snapshot = try appState.profileManager.currentLayoutSnapshot(from: appState)
        } catch {
            swapLog.warning("swap: no layout: \(error.localizedDescription)")
            return nil
        }
        let sections = SwapSections.fromRecord(
            OrderRecording.savedOrder(from: controller.sectionItemOrder),
            snapshot: snapshot.itemOrder ?? [:]
        ) { controller.section(for: $0).rawValue }
        return SwapLayout(sectionMap: sections.sectionMap, order: sections.order)
    }
}
