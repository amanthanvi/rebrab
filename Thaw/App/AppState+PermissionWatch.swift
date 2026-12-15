//
//  AppState+PermissionWatch.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

extension AppState {
    /// Starts the permission watch (ONB-016) before any launch path, onboarding's included. Not in the settings process,
    /// which follows the app's state, nor in Reduced Mode, whose menu reads trust live.
    func startPermissionWatch() {
        guard !SettingsProcessApp.isRequested, !Self.runsReducedMode(permissions: permissions) else { return }
        let watch = permissions.watch
        wireAccessibilityWatch(watch)
        watch.start()
        watch.hearCaptureRefusals()
    }

    func wireAccessibilityWatch(
        _ watch: PermissionWatch,
        mechanism: MenuBarMechanism = .shared,
        engineIsRunning: (() -> Bool)? = nil,
        runRegainCheck: Bool = true
    ) {
        watch.accessibilityRead = { [weak self, weak mechanism] trusted, changed in
            guard let self, let mechanism, engineIsRunning?() ?? (itemManager.appState != nil) else { return }
            if !trusted {
                if changed { handleAccessibilityRevoked(mechanism: mechanism) }
                return
            }
            if changed {
                handleAccessibilityRegained(mechanism: mechanism, runRegainCheck: runRegainCheck)
            } else {
                mechanism.reservePendingLeftoverReplay(keeping: currentLeftoverReplayPlan())
            }
        }
    }

    private func currentLeftoverReplayPlan() -> @MainActor () -> Set<String> {
        { [weak self] in
            (self?.menuBarManager.sectionController as? RebrabSectionController)?.currentPlan().hiddenApps ?? []
        }
    }

    /// Whether launch(withPermissions:) will start Reduced Mode rather than the menu bar engine.
    static func runsReducedMode(permissions: AppPermissions) -> Bool {
        ReducedModeController.isChosen
            && (ReducedModeController.isKeptWithAccessibility || !permissions.accessibility.hasPermission)
    }

    /// Accessibility was revoked while the engine ran (wringer 01#6, 04#1.4, 04#1.1):
    /// immediately drop Standard hiding, end active reveal room, stand down active taps, and stop Debug probes.
    /// Per-app switches and journal are left untouched.
    func handleAccessibilityRevoked(mechanism: MenuBarMechanism = .shared) {
        mechanism.stopHiding()
        (menuBarManager.sectionController as? RebrabSectionController)?.refreshHidingAvailability()
        hidEventManager.checkAccessibilityForTaps(cause: "Accessibility revoked")
        #if DEBUG
            OverflowSpacer.shared.handleAccessibilityRevoked()
        #endif
    }

    @discardableResult
    func handleAccessibilityRegained(
        mechanism: MenuBarMechanism = .shared,
        runRegainCheck: Bool = true
    ) -> Task<Void, Never>? {
        let reservation: Task<String?, Never>? = if mechanism.pendingLeftoverPerAppReplay,
                                                      !mechanism.leftoverReplay.yieldedForApply,
                                                      mechanism.isAccessibilityTrusted()
        {
            mechanism.reserveLeftoverReplay(keeping: currentLeftoverReplayPlan())
        } else {
            nil
        }
        hidEventManager.checkAccessibilityForTaps(cause: "Accessibility regained")
        let replayTask: Task<Void, Never>?
        if let replay = reservation {
            replayTask = Task { [weak self] in
                _ = await replay.value
                guard let self, mechanism.isAccessibilityTrusted() else { return }
                (menuBarManager.sectionController as? RebrabSectionController)?.refreshHidingAvailability()
            }
        } else {
            (menuBarManager.sectionController as? RebrabSectionController)?.refreshHidingAvailability()
            replayTask = nil
        }
        guard runRegainCheck else { return replayTask }
        let watch = permissions.watch
        Task {
            await AccessibilityRegain.live(itemManager: itemManager).run(
                stillTrusted: { [weak self] in self?.permissions.accessibility.hasPermission == true },
                needsRelaunch: { watch.regainNeedsRelaunch = true }
            )
        }
        return replayTask
    }
}

/// What the engine redoes when Accessibility comes back while it runs (ONB-016). The filtering taps are
/// HIDEventManager's own (checkAccessibilityForTaps); a held profile save goes through on the first steady read.
@MainActor
struct AccessibilityRegain {
    /// How long apps get to answer the new grant before a refusal counts as lasting.
    static let refusalCheckDelay: Duration = .seconds(20)

    /// Forgets the untrusted helper's backoff and replaces the helper.
    var resetHelperBackoff: () -> Void
    /// Reads the bar again now.
    var recache: () async -> Void
    /// The running apps that still refuse this process's reads.
    var persistentRefusers: () async -> Set<pid_t>
    var sleep: (Duration) async -> Void

    static func live(itemManager: MenuBarItemManager) -> Self {
        Self(
            resetHelperBackoff: { MenuBarAXSubprocess.resetUntrustedBackoff() },
            recache: { [weak itemManager] in await itemManager?.cacheItemsRegardless(skipRecentMoveCheck: true) },
            persistentRefusers: { await AccessRefusalRestart.Probe.live.refusers() },
            sleep: { try? await Task.sleep(for: $0) }
        )
    }

    /// Resets the helper, reads the bar, then, once apps have had their time, asks for a relaunch if they still refuse.
    /// The relaunch is the person's to press: one they didn't cause would move the bar and take the focus.
    func run(stillTrusted: () -> Bool, needsRelaunch: () -> Void) async {
        resetHelperBackoff()
        await recache()
        await sleep(Self.refusalCheckDelay)
        guard stillTrusted(), await !persistentRefusers().isEmpty else { return }
        DiagLog(category: "PermissionWatch").warning("Accessibility is back, but apps still refuse this process's reads: a relaunch asks them again")
        needsRelaunch()
    }
}
