//
//  LayoutBackups+Preimage.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Combine
import Foundation
import MenuBarModel

/// Restore's and Rebuild's preimage (wringer 03#6). Neither changes the swap, the pins, the undo history or the section
/// record until a verified backup of the layout it replaces is saved with its lease, or that layout is genuinely empty;
/// and once it holds the lane, only while the layout is still the one backed up.
@MainActor
extension LayoutBackups {
    /// What changed between a Restore's or Rebuild's backup and its turn of the lane.
    enum PreimageChange: Equatable {
        case controllerReplaced
        case committed
        case pins
        case display
    }

    #if DEBUG
        /// Tests: counts the watches started in the task that set it (PreimageWatch.registry), and in its child tasks,
        /// that are still subscribed, so a test sees each of its Restores and Rebuilds end its watch whatever other suites
        /// run.
        @MainActor
        final class PreimageWatchRegistry {
            fileprivate(set) var subscribed = 0
        }
    #endif

    /// What Restore and Rebuild compare, once they hold the lane, with the layout their backup was taken of: the section
    /// controller, any commit it announced since (layoutChanges), the pinned apps and the display. One watch per Restore
    /// or Rebuild, cancelled on every way out.
    @MainActor
    final class PreimageWatch {
        #if DEBUG
            /// Tests: where the watches a test's Restores and Rebuilds start are counted.
            @TaskLocal static var registry: PreimageWatchRegistry?

            private let registry = PreimageWatch.registry
        #endif

        /// The controller's installation (`MenuBarManager.sectionControllerGeneration`), never its address (#488).
        private let controllerGeneration: UInt64
        private let pins: [Set<String>]
        private let spacers: [MenuBarSpacer]
        private let display: String?
        private var committed = false
        private var subscription: AnyCancellable?

        init(appState: AppState) {
            let controller = appState.menuBarManager.sectionController
            controllerGeneration = appState.menuBarManager.sectionControllerGeneration
            pins = Self.pins(in: appState)
            spacers = appState.spacerManager.spacers
            display = appState.profileManager.place().displayUUID
            subscription = controller.layoutChanges.sink { [weak self] _ in
                MainActor.assumeIsolated { self?.committed = true }
            }
            #if DEBUG
                registry?.subscribed += 1
            #endif
        }

        /// False once cancelled.
        var isWatching: Bool {
            subscription != nil
        }

        /// The first change since the watch began, in this order; nil while the layout is the one backed up.
        func change(in appState: AppState) -> PreimageChange? {
            if appState.menuBarManager.sectionControllerGeneration != controllerGeneration { return .controllerReplaced }
            if committed || spacers != appState.spacerManager.spacers { return .committed }
            if Self.pins(in: appState) != pins { return .pins }
            if appState.profileManager.place().displayUUID != display { return .display }
            return nil
        }

        func cancel() {
            guard let subscription else { return }
            subscription.cancel()
            self.subscription = nil
            #if DEBUG
                registry?.subscribed -= 1
            #endif
        }

        private static func pins(in appState: AppState) -> [Set<String>] {
            [appState.itemManager.pinnedHiddenBundleIDs, appState.itemManager.pinnedAlwaysHiddenBundleIDs]
        }
    }

    /// The backup Restore and Rebuild need before they change anything: a verified one whose lease the same save took,
    /// or none for a layout that is genuinely empty. Every other outcome refuses, having changed nothing, saying why
    /// when the cause is known and a retry can't help: a layout larger than a backup may be, or a backups folder that
    /// can't be written.
    static func admitPreimage(_ outcome: CaptureAndSaveOutcome, genuinelyEmpty: Bool) throws {
        switch outcome {
        case let .saved(url, lease), let .unchanged(url, lease):
            guard let lease, canonical(url) == lease.url else { throw RestoreError.backupFailed }
        case .emptyLayout:
            guard genuinelyEmpty else { throw RestoreError.backupFailed }
        case .barUnreadable, .accessUnavailable:
            throw barUnreadable()
        case .invalidLayout:
            throw RestoreError.backupInvalid
        case .failed(.tooLarge):
            throw RestoreError.backupTooLarge
        case .failed(.writeFailed):
            throw RestoreError.backupFolderUnwritable
        case .skippedForTestHost, .failed:
            throw RestoreError.backupFailed
        }
    }

    /// Whether there is no layout to lose: no section assignment, no order, no pinned app and no saved swap (whose
    /// memory holds the layout from before it). A capture that found nothing on a layout that has any of them isn't
    /// proof that it's empty.
    static func isGenuinelyEmpty(appState: AppState) -> Bool {
        let controller = appState.menuBarManager.sectionController
        let manager = appState.itemManager
        return controller.sectionAssignment.isEmpty && controller.sectionItemOrder.values.allSatisfy(\.isEmpty)
            && manager.pinnedHiddenBundleIDs.isEmpty && manager.pinnedAlwaysHiddenBundleIDs.isEmpty
            && appState.spacerManager.spacers.isEmpty && !appState.menuBarManager.swap.hasSavedSwap
    }

    /// Waits for a settle and its end work, then a ⌘-drag's membership reading still scheduled, before Restore or Rebuild
    /// watches the layout and backs it up. Each can enter the lane (a settle's end applies the active profile again; the
    /// reading's cache pass can move an item), so they're waited for here, before it, and never while it's held. Each is
    /// waited for once: one that starts after its wait is refused in the lane (#473). Restore and Rebuild are never run from
    /// a settle's end work, so this wait can't wait for itself (BarSettling.settledThroughEndWork).
    static func settleBeforeBackup(_ manager: MenuBarItemManager) async {
        await manager.barSettling.settledThroughEndWork()
        await manager.manualMembershipTask?.value
    }

    /// Restore's and Rebuild's one turn of the lane, taken once its backup is secured, and passed to the apply, so nothing
    /// commits between its checks and its apply. A swap in flight and a profile apply still running stop before the wait,
    /// as at any layout apply's start, so neither commits once it asked; the swap's memory and flag stay. It refuses if the
    /// bar is settling, a settle's end work runs or a ⌘-drag's membership reading is still scheduled (each can enter the
    /// lane, so none is waited for while it's held, nor here after the backup: a retry waits for them before its own), once
    /// before the stops, so a refusal never cancels the reapply end work just started, and again in the lane. Before body
    /// runs it also refuses if the layout changed since the backup (watch), the change can't be written now (check) or the
    /// bar can't be read (places). It returns body's value with what the stops stopped, which a refusal after them names.
    static func inPreimageLane<T>(
        appState: AppState,
        watch: PreimageWatch,
        check: () throws -> Void,
        places: Places,
        _ body: (RepairLane.Hold) async throws -> T
    ) async throws -> (value: T, stopped: StoppedWork?) {
        let manager = appState.itemManager
        try refuseWhileSettling(manager)
        // What these stopped is named in any refusal after them: the person's request was dropped (#473).
        let stopped = StoppedWork(
            swap: appState.menuBarManager.stopSwap(),
            profileChange: appState.profileManager.applyCoordinator.cancel()
        )
        do {
            manager.repairs.request(.profileLayoutApply, cause: .profileApplied)
            guard let hold = await manager.repairs.enter(.profileLayoutApply, priority: .user) else { throw RestoreError.cancelled }
            defer { manager.repairs.leave(hold) }
            try refuseWhileSettling(manager)
            if watch.change(in: appState) != nil { throw RestoreError.layoutChangedBeforeApply }
            try check()
            guard places(manager.managedItems) != nil else { throw barUnreadable() }
            return try await (body(hold), stopped)
        } catch let error as RestoreError {
            throw RestoreError.afterStopping(stopped, error)
        }
    }

    /// Restore and Rebuild refuse while the bar settles, a settle's end work runs or a ⌘-drag's membership reading is still
    /// scheduled: each can enter the lane (#473).
    static func refuseWhileSettling(_ manager: MenuBarItemManager) throws {
        if manager.barSettling.isSettlingOrEnding || manager.manualMembershipTask != nil { throw RestoreError.layoutChangedBeforeApply }
    }
}
