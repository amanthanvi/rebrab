//
//  AppState+Launch.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Host-owned startup recovery coordination state (wringer 04#1.5, Sol 5).
struct AccessRecoveryState: Equatable, Sendable {
    var pending = false
    var windowRequested = false
    var windowVisible = false

    mutating func clear() {
        pending = false
        windowRequested = false
    }
}

extension AppState {
    var pendingAccessRecovery: Bool {
        get { accessRecovery.pending }
        set { accessRecovery.pending = newValue }
    }

    var accessRecoveryWindowOpened: Bool { accessRecovery.windowVisible }

    /// Marks startup recovery pending only for a returning user without Reduced Mode (RC6).
    @discardableResult
    func notePendingAccessRecoveryIfNeeded() -> Bool {
        guard !ReducedModeController.isChosen else {
            accessRecovery.clear()
            return false
        }
        let owesTour = OnboardingSequencer.owesTour(
            hasSeenOnboarding: Defaults.bool(forKey: .hasSeenOnboarding),
            seenOnboardingVersion: Defaults.integer(forKey: .onboardingVersion),
            currentOnboardingVersion: Constants.currentOnboardingVersion
        )
        if !owesTour {
            accessRecovery.pending = true
        }
        return owesTour
    }

    func openPermissionsWindowOnce() {
        guard !accessRecovery.windowRequested, !accessRecovery.windowVisible else { return }
        accessRecovery.windowRequested = true
        openWindow(.permissions, allowSettingsProcess: !pendingAccessRecovery)
    }

    func recordTestPermissionsOpen(_ id: ThawWindowIdentifier, allowSettingsProcess: Bool) -> Bool {
        guard id == .permissions, let launches = Self.launchesForTesting else { return false }
        launches.permissionsWindowRequests.append(allowSettingsProcess)
        return true
    }

    func handleClosedWindow(_ id: ThawWindowIdentifier) {
        let wasOpen = openWindows.remove(id) != nil
        if wasOpen, id == .permissions { updatePermissionsWindowVisibility(false, detached: true) }
        if id == .settings {
            navigationState.cancelSettingsPresentation()
            navigationState.isSettingsPresented = false
        }
        MemoryReclaimer.scheduleRelief(reason: "\(id) closed")
    }

    /// A request alone does not mean a permissions window is visible.
    func updatePermissionsWindowVisibility(_ visible: Bool, detached: Bool = false) {
        let wasVisible = accessRecovery.windowVisible
        accessRecovery.windowVisible = visible
        guard !visible, wasVisible || detached else { return }
        accessRecovery.windowRequested = false
        guard pendingAccessRecovery, !engineLaunchRequested, !ReducedModeController.isChosen else { return }
        openPermissionsWindowOnce()
    }

    func onboardingStage(replayRequested: Bool = false) -> OnboardingSequencer.Stage {
        OnboardingSequencer.stage(
            hasCompletedFirstLaunch: Defaults.bool(forKey: .hasCompletedFirstLaunch),
            hasSeenOnboarding: Defaults.bool(forKey: .hasSeenOnboarding),
            accessibilityGranted: permissions.permissionsState != .missing,
            seenOnboardingVersion: Defaults.integer(forKey: .onboardingVersion),
            currentOnboardingVersion: Constants.currentOnboardingVersion,
            replayRequested: replayRequested,
            pendingAccessRecovery: accessRecovery.pending,
            owesPlacementQuestion: !ReducedModeController.isChosen && settings.displaySettings.owesPlacementQuestion
        )
    }

    /// Opens what the launch still owes the user. The placement question asks for no access, so it leaves the
    /// recovery window's state alone and the menu bar runs behind it.
    func openLaunchWindow(for stage: OnboardingSequencer.Stage) {
        switch stage {
        // Set up and owed nothing: turning the Bar off later is an answer, not a reason to ask.
        case .none: settings.displaySettings.noteAskedForPlacement()
        case .placement: openWindow(.permissions)
        case .onboarding, .recovery: openPermissionsWindowOnce()
        }
    }

    func launchWithoutPermissions() {
        if ReducedModeController.isChosen {
            accessRecovery.clear()
            dismissWindow(.permissions)
            ReducedModeController.shared.start(with: self)
            return
        }
        let owesTour = notePendingAccessRecoveryIfNeeded()
        Task {
            // The delegate is still inside its launch callback here;
            // changing the activation policy out from under it races.
            try? await Task.sleep(for: .milliseconds(100))
            guard !engineLaunchRequested, !ReducedModeController.isChosen else { return }
            if !owesTour, !accessRecovery.pending { return }
            guard !accessRecovery.windowRequested, !accessRecovery.windowVisible else { return }
            activate(withPolicy: userWindowActivationPolicy)
            dismissWindow(.settings)
            openPermissionsWindowOnce()
        }
    }

    func wireDragMembershipHandoff() {
        hidEventManager.dragOriginBridge.onStarted = { [weak self] origin in
            self?.itemManager.noteDragStarted(origin: origin)
        }
        hidEventManager.dragOriginBridge.onEnded = { [weak self] in
            self?.itemManager.noteUserMenuBarDragEnded()
        }
    }

    /// The launches a test asked for, in place of the launch itself (#217). Finishing the welcome launches the app's
    /// menu bar setup, or Reduced mode's controller and status item, with this AppState; in a test that AppState then
    /// outlives it, answering later bar settles and writing into later tests' stores. With a record set for the task,
    /// launch(withPermissions:) notes whether access was granted and does nothing else. Never set outside tests.
    @TaskLocal static var launchesForTesting: LaunchRecord?

    /// What launch(withPermissions:) was asked, in order. Main actor, so it is Sendable for the task local.
    final class LaunchRecord {
        var asked: [Bool] = []
        /// How many times first-launch setup went on to open Settings, which a test never does.
        var settingsOpenings = 0
        var permissionsWindowRequests: [Bool] = []
    }

    /// Overrides stored "seen" state to replay onboarding; opening the permissions window brings Thaw forward.
    func replayOnboarding() {
        replayRequested = true
        openWindow(.permissions)
    }

    /// Completes first-launch setup based on the permissions currently granted, then, unless opensSettings is false,
    /// brings the app to regular activation and opens Settings. Access recovery finishing by itself passes false: it
    /// opens no window and takes no focus (ONB-019).
    func completeFirstLaunchSetup(opensSettings: Bool = true) {
        accessRecovery.windowRequested = false
        dismissWindow(.permissions)

        let hasPermissions = permissions.permissionsState != .missing
        if !hasPermissions || !engineLaunchRequested {
            launch(withPermissions: hasPermissions)
        }
        Defaults.set(true, forKey: .hasCompletedFirstLaunch)

        guard hasPermissions, opensSettings else { return }
        if let launches = Self.launchesForTesting { return launches.settingsOpenings += 1 }

        // Send .show before the onboarding reply lets the settings process close
        // its last window. Only the local SwiftUI presentation needs a new turn.
        guard !showsInSettingsProcess(.settings, isOpenHere: openWindows.contains(.settings)) else { return }
        Task {
            activate(withPolicy: userWindowActivationPolicy)
            openWindow(.settings, allowSettingsProcess: false)
        }
    }
}
