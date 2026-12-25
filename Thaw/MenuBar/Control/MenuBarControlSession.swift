//
//  MenuBarControlSession.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import ThawModuleKit

/// The session-level rules around Rebrab's control of the menu bar (ADR 0014,
/// Decision 3): coexistence with other managers, the launch-time check for a
/// journal a previous session left, and Restore and Quit.
@MainActor
final class MenuBarControlSession: NSObject {
    static let shared = MenuBarControlSession()

    let mechanism: MenuBarMechanism
    private(set) weak var controller: RebrabSectionController?
    private(set) weak var appState: AppState?
    private var runningApplications: RunningApplicationsObserver?
    var agentRestarts: MenuBarAgentRestartWatcher?
    var restartTask: Task<Void, Never>?
    var driftCorrector: DriftCorrector?
    var resilienceObservations: [AnyCancellable] = []
    var resilienceTasks: [Task<Void, Never>] = []
    private let ownIconPlacer = OwnIconPlacer()
    /// Exclusive menu bar maintenance operations that must never interleave with one another.
    enum ExclusiveOperation: Equatable, Sendable {
        case restoringOriginalLayout
        case restoringPerAppHides
        case resettingPermissions
        case openingRecovery
    }

    /// The active exclusive maintenance operation, or nil when maintenance may begin.
    private(set) var activeExclusiveOperation: ExclusiveOperation?

    /// Claims the exclusive maintenance slot if idle.
    func beginExclusiveOperation(_ operation: ExclusiveOperation) -> Bool {
        guard activeExclusiveOperation == nil else { return false }
        activeExclusiveOperation = operation
        return true
    }

    /// Releases the exclusive maintenance slot if held by `operation`.
    func endExclusiveOperation(_ operation: ExclusiveOperation) {
        guard activeExclusiveOperation == operation else { return }
        activeExclusiveOperation = nil
    }

    private var isRestoring: Bool {
        activeExclusiveOperation == .restoringOriginalLayout
    }
    /// How many Restore Original Layout and Quit runs are under way: a swap pressed meanwhile is refused (SwapEnvironment.live).
    private(set) static var restoring = 0
    #if DEBUG
        /// Tests: runs as the restore reaches the journal's replay, so a test can press the swap there.
        static var beforeJournalReplay: (@MainActor () async -> Void)?
    #endif
    let diagLog = DiagLog(category: "MenuBarControlSession")

    init(mechanism: MenuBarMechanism = .shared) {
        self.mechanism = mechanism
    }

    /// Builds the section controller for the app and starts the session around it.
    func start(appState: AppState, revealAttribution: RevealAttribution) -> RebrabSectionController {
        let controller = RebrabSectionController(
            context: AppSectionControlContext(appState: appState, revealAttribution: revealAttribution),
            hider: mechanism
        )
        // Who opened each reveal, so Rebrab's own reveals are not counted as the user's.
        revealAttribution.observe(controller.revealedSectionChanges)
        start(controller: controller, appState: appState)
        // The spotlight reads this controller's concealment, so it is given its inputs here, not with the display coordinator.
        appState.installPresentationInputs()
        return controller
    }

    func start(controller: RebrabSectionController, appState: AppState) {
        self.controller = controller
        self.appState = appState
        controller.pruneInputs.savedLayoutIdentifiers = { [weak appState] in
            // The groups in use while their store reads, not readableSnapshot: a Set Aside's none withholds that only to keep
            // profiles' groups, and the prune saves nothing over a profile and keeps every item its groups name (#478 N2).
            appState.flatMap { state in
                let groups = state.itemGroupManager
                return Self.savedLayoutIdentifiers(in: state.profileManager, groups: groups.loadState == .unreadable ? nil : groups.snapshot())
            }
        }
        var previousMode = mechanism.mode
        mechanism.onStateChange = { [weak self] in
            guard let self else { return }
            self.appState?.permissions.fullDiskAccess.refreshStatus()
            self.appState?.permissions.controlCenterAppList.refreshStatus()
            guard let controller = self.controller else { return }
            if previousMode != self.mechanism.mode {
                previousMode = self.mechanism.mode
                controller.endPresentationsForModeChange()
            }
            controller.refreshHidingAvailability()
            controller.scheduleApply()
            self.updateDriftCorrection()
        }
        guard mechanism.isLiveSystemAllowed else { return }
        // The stand-in merge reads the live bar, so only a session that may read it records candidates (#296).
        controller.standInMerge.environment = .live(appState: appState)
        // #309's notice, on the same pass: Layout names the apps whose unnamed items changed.
        controller.untitledDrift.publish = { [weak appState] bundleIDs in appState?.layoutFeedback.noteUntitledDrift(bundleIDs) }
        // Nothing is written while another manager runs, the journal replay included.
        checkCoexistence()
        observeOtherManagers()
        startResilience(controller: controller, appState: appState)
        ownIconPlacer.start(itemManager: appState.itemManager)
        if let scope = TestingWriteScope.locations {
            diagLog.warning("Testing write scope active: only \(scope.sorted()) and Rebrab's own keys may be hidden or written")
        }
        Task { @MainActor [weak self, weak controller] in
            // The replay runs off the main actor; the layout is applied after it.
            if let self, mechanism.standDownReason == nil {
                await recoverLeftoverPerAppHides(controller: controller)
            }
            controller?.start()
        }
    }

    // MARK: Coexistence

    private static let coexistencePrefix = "Another menu bar manager is running"
    static let restoringReason = "Restoring the original layout"

    /// The running apps the coexistence rule may name; tests answer in their place.
    var runningApplicationsForCoexistence: () -> [(bundleIdentifier: String?, name: String?, isTerminated: Bool)] = {
        MenuBarControlSession.otherManagers(among: RunningAppList.shared.apps(), ownBundleIdentifier: Bundle.main.bundleIdentifier)
    }

    /// The other managers among `apps`. Only they are asked their name, which is a round trip to LaunchServices for each app.
    static func otherManagers(
        among apps: [RunningAppList.Entry],
        ownBundleIdentifier: String?
    ) -> [(bundleIdentifier: String?, name: String?, isTerminated: Bool)] {
        apps.compactMap { running in
            guard let bundle = running.bundleIdentifier,
                  ConflictingAppDetector.sharesMechanism(bundle, ownBundleIdentifier: ownBundleIdentifier)
            else { return nil }
            return (bundleIdentifier: bundle, name: running.app.localizedName, isTerminated: false)
        }
    }

    /// Stands down while another manager runs and resumes once none does.
    /// Returns the resume's replay when it started one.
    @discardableResult
    func checkCoexistence() -> Task<Void, Never>? {
        let running = runningApplicationsForCoexistence()
        let others = Self.conflictingManagers(among: running, ownBundleIdentifier: Bundle.main.bundleIdentifier)
        if let first = others.first {
            mechanism.standDown(
                cause: .coexistence,
                reason: "\(Self.coexistencePrefix) (\(first)). \(Constants.displayName) won't hide or move items until it quits."
            )
        } else if mechanism.hasStandDown(.coexistence) {
            mechanism.resume(cause: .coexistence)
            if mechanism.standDownReason == nil {
                return Task { @MainActor [weak self] in await self?.resumeControl() }
            }
        }
        return nil
    }

    /// Through KVO: launch and quit notifications skip LSUIElement apps such as Bartender, Thaw and Rebrab.
    private func observeOtherManagers() {
        guard runningApplications == nil else { return }
        let observer = RunningApplicationsObserver { [weak self] in self?.checkCoexistence() }
        observer.start()
        runningApplications = observer
    }

    /// Recovery is independent of a cancelled reset. Only the owner of a
    /// stand-down may remove it, even if the cause changed while awaiting.
    func resumeControl() async {
        if Task.isCancelled {
            await Task { @MainActor in await self.recoverWhenIdle() }.value
        } else {
            await recoverWhenIdle()
        }
    }

    private func recoverWhenIdle() async {
        guard mechanism.standDownReason == nil, activeExclusiveOperation == nil else { return }
        await restorePendingPlacement(appState)
        guard mechanism.standDownReason == nil, activeExclusiveOperation == nil, mechanism.hasJournaledPerAppHides else { return }
        await recoverLeftoverPerAppHides(controller: controller)
    }

    /// A menu can close while a maintenance operation blocks the position writer.
    /// Use the same checked writer once the operation has released its slot.
    var restorePendingPlacement: @MainActor (AppState?) async -> Void = { appState in
        await appState?.itemManager.restoreTemporaryPlacement()
    }

    // MARK: Leftover journal

    /// A previous session that died with Per-app hides in place (a crash, or a
    /// kill in the middle of a Present) left them journaled: replay them, so
    /// the bar starts from the user's own state and the layout is applied again.
    func recoverLeftoverPerAppHides(controller: RebrabSectionController?) async {
        // Compute kept dynamically whenever the replay runs (Opus S1), so a mode/plan change across regain never clobbers hidden apps.
        let replay = mechanism.reserveLeftoverReplay { [weak controller] in
            controller?.currentPlan(ignoreClockBridge: true).hiddenApps ?? []
        }
        let problem = await replay?.value
        if let problem {
            diagLog.error("Launch: a previous session's Per-app hides were not undone: \(problem)")
        }
    }

    /// Whether the journal holds writes to undo: Restore Original Layout has something to do.
    var hasJournaledChanges: Bool {
        mechanism.hasJournaledChanges
    }

    // MARK: Restore

    /// Called only by the two menu commands. Settings has its own SwiftUI confirmation.
    var confirmRestoreFromMenu: () -> Bool = {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Restore the original layout and quit?")
        alert.informativeText = MenuBarControlSession.restoreExplanation
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Restore and Quit")).hasDestructiveAction = true
        NSApp.activate()
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// Removes Rebrab's hides, puts the original order back, and quits.
    func restoreAndQuit() async {
        // The restore waits off the main actor; overlapping maintenance operations are refused.
        guard beginExclusiveOperation(.restoringOriginalLayout) else { return }
        Self.restoring += 1
        // Nothing may hide or move items behind the restore or after it.
        mechanism.standDown(cause: .restoringOriginalLayout, reason: Self.restoringReason)
        stopResilience()
        checkCoexistence()
        let report = await restoreOriginalLayout()
        // Release both guards synchronously, while our stand-down still
        // prevents writes. Recovery may suspend and admit another operation.
        Self.restoring -= 1
        endExclusiveOperation(.restoringOriginalLayout)
        guard report.completionProblems.isEmpty else {
            // Quitting now would leave the bar half restored with nothing to finish it: stay, and say why.
            diagLog.error("Restore and Quit: \(report.failures.joined(separator: "; "))")
            // Check coexistence before dropping our own cause so a manager that started meanwhile never flickers through nil.
            checkCoexistence()
            mechanism.resume(cause: .restoringOriginalLayout)
            // Start observers before yielding so a new operation may stop them.
            if let controller, let appState, mechanism.isLiveSystemAllowed { startResilience(controller: controller, appState: appState) }
            await resumeControl()
            guard activeExclusiveOperation == nil else { return }
            // Under a Debug write scope the order table is left to the unscoped app, so a retry can't finish it, and a modal
            // would block a scripted session: the log says why.
            guard !TestingWriteScope.isRestricted else {
                diagLog.info("Restore and Quit under a testing write scope: the order table is left to the unscoped app, so this copy stays running and shows no alert")
                return
            }
            presentRestoreFailure(report.completionProblems)
            return
        }
        terminate()
    }

    /// Quits the app; tests answer in its place.
    var terminate: () -> Void = { ApplicationTermination.request() }

    /// Trades a swapped bar back before Restore Original Layout (MenuBarManager.tradeSwapBack); tests answer in its place,
    /// so Restore and Quit runs without an app state, whose item cache would read the bar.
    var tradeSwapBack: @MainActor (AppState?) async -> SwapBackResult = { appState in await appState?.menuBarManager.tradeSwapBack() ?? .done }

    /// Shown, in place of quitting, when the restore could not finish.
    var presentRestoreFailure: ([String]) -> Void = { failures in
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "\(Constants.displayName) couldn't restore the original layout")
        alert.informativeText = String(
            localized: "\(Constants.displayName) is still running so it can try again. \(failures.joined(separator: "\n"))"
        )
        NSApp.activate()
        alert.runModal()
    }

    /// The restore flag's request, answered by the running instance: undo the
    /// Per-app hides only (brew runs the flag on upgrades too), then quit,
    /// which releases the lock and drops any Standard assertion.
    func restorePerAppHidesAndQuit() async {
        guard beginExclusiveOperation(.restoringPerAppHides) else { return }
        defer { endExclusiveOperation(.restoringPerAppHides) }
        mechanism.standDown(cause: .restoringPerAppHides, reason: "Restoring the apps hidden by Per-app hiding")
        stopResilience()
        let report = await mechanism.restorePerAppHides()
        diagLog.info(
            "Restore flag: replayed \(report.tracked?.replayed.count ?? 0) Per-app journal entries; failures: \(report.failures)"
        )
        ApplicationTermination.request()
    }

    /// Removes Rebrab's hides and puts the original order back, through the normal writer.
    @discardableResult
    func restoreOriginalLayout() async -> MenuBarController.RestoreReport {
        guard !mechanism.hasStandDown(.coexistence) else {
            var report = MenuBarController.RestoreReport()
            report.failures = [Self.restoreConflict]
            return report
        }
        // Nothing may be hidden or re-ordered behind the restore.
        controller?.hideRevealedSections()
        let report = await Self.restoreTradingSwapBack(
            tradeBack: { [weak appState, tradeSwapBack] in await tradeSwapBack(appState) },
            restore: { [mechanism] in await mechanism.restoreOriginalLayout() }
        )
        Task { @MainActor [weak appState] in
            await appState?.itemManager.cacheItemsRegardless(skipRecentMoveCheck: true)
        }
        return report
    }

    /// The section record isn't restored: a swapped bar is traded back first, with no order write, so a relaunch isn't
    /// swapped with no memory to swap back from. A swap that can't be traded back keeps its memory and doesn't stop the
    /// journal's restore, which writes no section (wringer 01#3, Opus R11); a refusal is one of the failures, so Restore
    /// and Quit stays open and says why. An inert controller's kept swap is no failure.
    static func restoreTradingSwapBack(
        tradeBack: @MainActor () async -> SwapBackResult,
        restore: @MainActor () async -> MenuBarController.RestoreReport
    ) async -> MenuBarController.RestoreReport {
        let swap = await tradeBack()
        #if DEBUG
            await beforeJournalReplay?()
        #endif
        var report = await restore()
        if case let .refused(reason) = swap {
            report.failures.append(String(localized: "Rebrab kept the swap because the swapped sections couldn’t be traded back: \(reason)."))
        }
        return report
    }
}
