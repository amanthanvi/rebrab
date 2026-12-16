//
//  SettingsLink+Onboarding.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// The welcome and access window in the settings process. Finishing it launches Rebrab, which only the
/// app may do, so the process hands the outcome to the app and closes the window when the app says so.
enum OnboardingLink {
    /// Asks the app to finish the welcome or the access screen.
    static let finish = "onboarding.finish"

    struct Finish: Codable, Equatable {
        /// True when the user finished the welcome screens. False for access recovery alone.
        var completesWelcome = false
        /// False when the access screen finished by itself on the grant (ONB-019): no Settings window, no focus change.
        var opensSettings = true
        /// True when the user chose Reduced Mode from the permissions screen (wringer 04#1.5, RC6):
        /// the host records the choice synchronously without waiting on defaults/pipe debounce.
        var choseReducedMode = false
        /// Only the welcome can ask to open Layout or Profiles.
        var destination = OnboardingDestination.settings
    }

    struct Answer: Codable, Equatable {
        /// False when the app still lacks the access it needs and keeps asking for it.
        var closesWindow: Bool
    }

    /// How long the settings process waits for the app's answer: the app holds it while a link's approval dialog is up,
    /// which waits on a person.
    static let patience: Duration = .seconds(600)

    /// The app answers once its own approval dialog, if one is up, has closed: the dialog is the app's, so a window in the
    /// settings process can't see it, and nothing finishes under it (ONB-019).
    static func app(_ appState: AppState, gate: SettingsURIApprovalGate = .shared) -> SettingsAppFeature {
        SettingsAppFeature(requests: [
            finish: { [weak appState] payload in
                guard let request = SettingsLinkPayload.decode(Finish.self, from: payload) else { throw SettingsRequestError.unreadable }
                await gate.dialogClosed()
                guard let appState, let answer = SettingsLinkPayload.encode(appState.completeFinish(request)) else {
                    throw SettingsRequestError.unreadable
                }
                return answer
            },
        ])
    }

    static func transportOutcome(
        send: () async throws -> Answer
    ) async -> RecoveryAutoFinish.AttemptOutcome {
        guard !Task.isCancelled else { return .cancelled }
        do {
            let answer = try await send()
            guard !Task.isCancelled else { return .cancelled }
            return answer.closesWindow ? .acknowledged : .rejected
        } catch is CancellationError {
            return .cancelled
        } catch {
            return Task.isCancelled ? .cancelled : .transportFailed
        }
    }
}

extension AppState {
    /// The host checks again after a request held for an approval dialog.
    var canReviewImportedProfiles: Bool {
        permissions.permissionsState != .missing && profilesFeature.isOn && !Self.runsReducedMode(permissions: permissions)
    }

    var canOrganizeAfterSetup: Bool {
        permissions.permissionsState != .missing && !Self.runsReducedMode(permissions: permissions)
    }

    /// Finishes the welcome, through the app when called in the settings process.
    func finishOnboarding(_ destination: OnboardingDestination = .settings) {
        finish(OnboardingLink.Finish(completesWelcome: true, destination: destination))
    }

    /// Finishes the access screen, with access granted or Reduced mode chosen. Automatic when the screen saw the grant
    /// land (ONB-019): then nothing opens and nothing takes the focus.
    func finishAccessRecovery(automatic: Bool = false, choseReducedMode: Bool = false) {
        let request = OnboardingLink.Finish(
            opensSettings: !automatic && !choseReducedMode,
            choseReducedMode: choseReducedMode
        )
        finish(request)
    }

    /// Awaits host acknowledgement for access recovery completion (wringer 04#1.5), returning whether
    /// the host admitted engine launch or Reduced Mode and closed the window.
    func requestAccessRecoveryFinish(automatic: Bool = false, choseReducedMode: Bool = false) async -> Bool {
        await requestAccessRecoveryFinishOutcome(automatic: automatic, choseReducedMode: choseReducedMode) == .acknowledged
    }

    /// Awaits host acknowledgement distinguishing host rejection from IPC transport failure (Sol 4).
    func requestAccessRecoveryFinishOutcome(
        automatic: Bool = false,
        choseReducedMode: Bool = false
    ) async -> RecoveryAutoFinish.AttemptOutcome {
        let request = OnboardingLink.Finish(
            opensSettings: !automatic && !choseReducedMode,
            choseReducedMode: choseReducedMode
        )
        return await requestFinishOutcome(request)
    }

    private func finish(_ request: OnboardingLink.Finish) {
        guard SettingsProcessApp.isRequested else {
            _ = completeFinish(request)
            return
        }
        Task { [weak self] in
            _ = await self?.requestFinishOutcome(request)
        }
    }

    private func requestFinishOutcome(_ request: OnboardingLink.Finish) async -> RecoveryAutoFinish.AttemptOutcome {
        guard SettingsProcessApp.isRequested else {
            return completeFinish(request).closesWindow ? .acknowledged : .rejected
        }
        guard let remote = SettingsRemote.current else { return .transportFailed }
        // Settings, when finishing opens it, arrives before this answer, so the process always keeps a window.
        let outcome = await OnboardingLink.transportOutcome {
            try await remote.request(OnboardingLink.finish, request, patience: OnboardingLink.patience)
        }
        guard !Task.isCancelled else { return .cancelled }
        guard outcome == .acknowledged else { return outcome }
        pendingAccessRecovery = false
        dismissWindow(.permissions)
        return .acknowledged
    }

    /// The app's side: reads the access granted meanwhile, finishes, and says whether the window closes. The access
    /// screen finishes once: after the engine was asked for, a second finish (the automatic one and a Continue, or the
    /// app's and the settings process's) starts nothing and closes the window.
    func completeFinish(_ request: OnboardingLink.Finish) -> OnboardingLink.Answer {
        if !request.completesWelcome, engineLaunchRequested {
            pendingAccessRecovery = false
            dismissWindow(.permissions)
            return OnboardingLink.Answer(closesWindow: true)
        }
        if request.choseReducedMode {
            ReducedModeController.isChosen = true
        }
        permissions.refreshPermissionsState()
        // Held while a dialog was up, the grant may have gone meanwhile: an automatic finish then waits for the next one.
        if !request.opensSettings, !request.choseReducedMode, permissions.permissionsState == .missing {
            return OnboardingLink.Answer(closesWindow: false)
        }
        if request.completesWelcome {
            // The settings window can still show the previous grant while the app has already lost it.
            guard permissions.permissionsState != .missing else { return OnboardingLink.Answer(closesWindow: false) }
            let reviewsProfiles = request.destination == .profiles && canReviewImportedProfiles
            let organizes = request.destination == .organize && canOrganizeAfterSetup
            if reviewsProfiles {
                SettingsSearchNavigation.selectSidebarPane(.profiles, navigationState: navigationState)
            } else if organizes {
                SettingsSearchNavigation.selectSidebarPane(.menuBarLayout, navigationState: navigationState)
            }
            completeOnboarding(showsAllSettings: reviewsProfiles || organizes)
            return OnboardingLink.Answer(closesWindow: true)
        }
        let admitsFinish = permissions.permissionsState != .missing || ReducedModeController.isChosen
        guard admitsFinish else {
            return OnboardingLink.Answer(closesWindow: false)
        }
        pendingAccessRecovery = false
        completeFirstLaunchSetup(opensSettings: request.opensSettings)
        return OnboardingLink.Answer(closesWindow: true)
    }
}
