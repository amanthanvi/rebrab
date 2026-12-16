//
//  AccessRecoveryAutoFinishTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// The access screen finishes by itself when Accessibility lands (ONB-019, T4): once, opening nothing and taking no
/// focus, never while a prompt or a dialog is up, and never twice. Launches are recorded (AppState.launchesForTesting)
/// and permissions stubbed (AppPermissions.forTesting): no test starts the engine or reads TCC.
@MainActor
@Suite("Access recovery finishes by itself", .serialized, .scratchDefaults)
struct AccessRecoveryAutoFinishTests {
    typealias Inputs = RecoveryAutoFinish.Inputs

    @Test("Once, on the first grant after the screen saw it missing; a grant already there, or a second one, does nothing")
    func firesOnce() {
        var already = RecoveryAutoFinish()
        #expect(already.note(Inputs(granted: true, held: false)) == false, "granted when the screen appeared")

        var finish = RecoveryAutoFinish()
        #expect(finish.note(Inputs(granted: false, held: false)) == false)
        #expect(finish.note(Inputs(granted: true, held: false)) == true)
        #expect(finish.note(Inputs(granted: false, held: false)) == false)
        #expect(finish.note(Inputs(granted: true, held: false)) == false, "a second grant event finishes nothing more")
    }

    @Test("Held while a prompt or dialog is up, then fires once it's gone if still granted")
    func heldThenFires() {
        var finish = RecoveryAutoFinish()
        _ = finish.note(Inputs(granted: false, held: false))
        #expect(finish.note(Inputs(granted: true, held: true)) == false)
        #expect(finish.note(Inputs(granted: true, held: false)) == true)

        var lostMeanwhile = RecoveryAutoFinish()
        _ = lostMeanwhile.note(Inputs(granted: false, held: true))
        #expect(lostMeanwhile.note(Inputs(granted: true, held: true)) == false)
        #expect(lostMeanwhile.note(Inputs(granted: false, held: false)) == false, "gone again before the dialog closed")
    }

    @Test("What holds it: a permission awaiting its prompt's answer, or a link's approval dialog")
    func holds() {
        let answered = Permissions(granted: false)
        #expect(!ThawPermissionsView.finishIsHeld(permissions: answered.permissions.allPermissions, dialogUp: false))
        #expect(ThawPermissionsView.finishIsHeld(permissions: answered.permissions.allPermissions, dialogUp: true))
        answered.permissions.fullDiskAccess.performRequest()
        #expect(ThawPermissionsView.finishIsHeld(permissions: answered.permissions.allPermissions, dialogUp: false))
        answered.permissions.stopAllChecks()
    }

    @Test("Only the access screen finishes by itself; the welcome waits for Continue")
    func onlyRecovery() {
        #expect(ThawPermissionsView.finishesByItself(.recovery))
        #expect(!ThawPermissionsView.finishesByItself(.onboarding))
    }

    @Test("The automatic finish launches the engine once and opens no Settings window; a later finish starts nothing")
    func automaticFinish() {
        let stubbed = Permissions(granted: true)
        let launches = AppState.LaunchRecord()
        AppPermissions.$forTesting.withValue(stubbed.permissions) {
            AppState.$launchesForTesting.withValue(launches) {
                let appState = AppState()
                #expect(!appState.engineLaunchRequested)
                appState.finishAccessRecovery(automatic: true)
                #expect(launches.asked == [true])
                #expect(appState.engineLaunchRequested)
                #expect(launches.settingsOpenings == 0, "no Settings window, no focus change")

                // Continue pressed too, or the settings process's own finish: nothing more starts.
                #expect(appState.completeFinish(OnboardingLink.Finish()).closesWindow)
                #expect(launches.asked == [true])
                #expect(launches.settingsOpenings == 0)
            }
        }
        stubbed.permissions.stopAllChecks()
    }

    @Test("From the settings process, the app holds the finish while its own approval dialog is up, then finishes once")
    func appSideDialogHold() async throws {
        let stubbed = Permissions(granted: true)
        let launches = AppState.LaunchRecord()
        let gate = SettingsURIApprovalGate(now: { .now }, ownSession: 1, ownBundleIdentifier: "com.amanthanvi.rebrab")
        gate.dialogWillShow()
        try await AppPermissions.$forTesting.withValue(stubbed.permissions) {
            try await AppState.$launchesForTesting.withValue(launches) {
                // Held here: the feature keeps its app state weakly, as the app's own does.
                let appState = AppState()
                let feature = OnboardingLink.app(appState, gate: gate)
                let handler = try #require(feature.requests[OnboardingLink.finish])
                let payload = try #require(SettingsLinkPayload.encode(OnboardingLink.Finish(opensSettings: false)))
                let answer = Task { try await handler(payload) }
                try await Task.sleep(for: .milliseconds(300))
                #expect(launches.asked.isEmpty, "nothing finishes under the app's dialog")
                gate.dialogDidEnd(.allow, sender: SettingsURIApprovalGateTests.sender())
                let decoded = try SettingsLinkPayload.decode(OnboardingLink.Answer.self, from: await answer.value)
                #expect(decoded?.closesWindow == true)
                #expect(launches.asked == [true], "it fires once the dialog closes")
                #expect(launches.settingsOpenings == 0)
                withExtendedLifetime(appState) {}
            }
        }
        stubbed.permissions.stopAllChecks()
    }

    @Test("Held past a grant that went meanwhile, the automatic finish starts nothing and keeps the window")
    func grantGoneWhileHeld() {
        let stubbed = Permissions(granted: false)
        let launches = AppState.LaunchRecord()
        AppPermissions.$forTesting.withValue(stubbed.permissions) {
            AppState.$launchesForTesting.withValue(launches) {
                #expect(!AppState().completeFinish(OnboardingLink.Finish(opensSettings: false)).closesWindow)
            }
        }
        #expect(launches.asked.isEmpty)
        stubbed.permissions.stopAllChecks()
    }

    @Test("Continue still opens Settings, and recovery's automatic finish asks for it not to")
    func continueOpensSettings() {
        let stubbed = Permissions(granted: true)
        let launches = AppState.LaunchRecord()
        AppPermissions.$forTesting.withValue(stubbed.permissions) {
            AppState.$launchesForTesting.withValue(launches) {
                AppState().finishAccessRecovery()
            }
        }
        #expect(launches.settingsOpenings == 1)
        #expect(OnboardingLink.Finish().opensSettings)
        stubbed.permissions.stopAllChecks()
    }

    @Test("Reduced mode kept with Accessibility isn't the engine: the flag stays clear and a second finish is no new start")
    func reducedModeKept() {
        let stubbed = Permissions(granted: true)
        let launches = AppState.LaunchRecord()
        ReducedModeController.isChosen = true
        ReducedModeController.isKeptWithAccessibility = true
        AppPermissions.$forTesting.withValue(stubbed.permissions) {
            AppState.$launchesForTesting.withValue(launches) {
                let appState = AppState()
                _ = appState.completeFinish(OnboardingLink.Finish(opensSettings: false))
                #expect(!appState.engineLaunchRequested)
            }
        }
        #expect(launches.asked == [true])
        stubbed.permissions.stopAllChecks()
    }

    @Test("Continue reads the preflight only: the asynchronous probe is never asked")
    func continueNeverProbes() async throws {
        let stubbed = Permissions(granted: false)
        #expect(!ThawPermissionsView.prepareToContinue(stubbed.permissions))
        try await Task.sleep(for: .milliseconds(100))
        #expect(stubbed.asyncChecks == 0)
        stubbed.permissions.stopAllChecks()
    }

    @Test("Only layout access is offered as optional during the tour, even with Per-app hiding selected")
    func optionalGrants() {
        Defaults.set(true, forKey: .enableNativeAppHiding)
        let permissions = OnboardingPreview.permissions()
        defer { permissions.stopAllChecks() }
        let firstRun = ThawPermissionsView.optionalPermissions(for: .onboarding, in: permissions)
        let recovery = ThawPermissionsView.optionalPermissions(for: .recovery, in: permissions)
        #expect(firstRun.map(\.id) == [permissions.fullDiskAccess.id])
        #expect(recovery.map(\.id) == [permissions.fullDiskAccess.id, permissions.screenRecording.id, permissions.controlCenterAppList.id])
    }

    @Test("Continue stays on access when the preflight no longer agrees with the visible grant")
    func staleGrant() {
        let permissions = OnboardingPreview.permissions()
        defer { permissions.stopAllChecks() }
        permissions.accessibility.adopt(true)
        #expect(permissions.permissionsState == .hasRequired)
        #expect(!ThawPermissionsView.prepareToContinue(permissions))
        #expect(permissions.permissionsState == .missing)

        permissions.accessibility.performRequest()
        #expect(ThawPermissionsView.prepareToContinue(permissions))
        #expect(permissions.permissionsState == .hasRequired, "no layout access or Screen Recording needed")
    }

    @Test("Each VoiceOver control names its permission as it changes from a request to a settings link to a grant")
    func permissionControlLabels() {
        let permissions = OnboardingPreview.permissions(answer: .declines)
        defer { permissions.stopAllChecks() }
        for permission in [permissions.accessibility, permissions.fullDiskAccess, permissions.screenRecording] as [Permission] {
            let request = String(localized: permission.statusLabel)
            permission.performRequest()
            permission.handlePollTick()
            let settings = String(localized: permission.statusLabel)
            permission.adopt(true)
            let granted = String(localized: permission.statusLabel)
            #expect(Set([request, settings, granted]).count == 3)
            #expect([request, settings, granted].allSatisfy { $0.contains(permission.title) })
        }
    }

    @Test("Only a replay can be closed partway through onboarding with Accessibility granted")
    func unfinishedSetup() {
        for skipsAccess in [true, false] {
            let stage = OnboardingSequencer.Stage.onboarding(skipsAccessStep: skipsAccess)
            #expect(stage.requiresSetupFinish(replayRequested: false))
            #expect(!stage.requiresSetupFinish(replayRequested: true))
        }
        #expect(!OnboardingSequencer.Stage.recovery.requiresSetupFinish(replayRequested: false))
        #expect(!OnboardingSequencer.Stage.none.requiresSetupFinish(replayRequested: false))
    }

    @Test("Access lost before the host receives Finish leaves onboarding open and uncommitted until a retry",
          arguments: [OnboardingDestination.profiles, .settings, .organize])
    func onboardingFinishRequiresCurrentAccess(destination: OnboardingDestination) {
        let permissions = OnboardingPreview.permissions()
        defer { permissions.stopAllChecks() }
        let launches = AppState.LaunchRecord()
        let request = OnboardingLink.Finish(completesWelcome: true, destination: destination)
        AppPermissions.$forTesting.withValue(permissions) {
            AppState.$launchesForTesting.withValue(launches) {
                let appState = AppState()
                appState.navigationState.settingsNavigationIdentifier = .privacy
                permissions.accessibility.adopt(true)
                #expect(!appState.completeFinish(request).closesWindow)
                #expect(appState.navigationState.settingsNavigationIdentifier == .privacy)
                #expect(!Defaults.bool(forKey: .hasSeenOnboarding))
                #expect(!Defaults.bool(forKey: .hasCompletedFirstLaunch))
                #expect(Defaults.integer(forKey: .onboardingVersion) == 0)
                #expect(launches.asked.isEmpty)
                #expect(launches.settingsOpenings == 0)

                permissions.accessibility.performRequest()
                #expect(appState.completeFinish(request).closesWindow)
                let expected: SettingsNavigationIdentifier = switch destination {
                case .settings: .privacy
                case .profiles: .profiles
                case .organize: .menuBarLayout
                }
                #expect(appState.navigationState.settingsNavigationIdentifier == expected)
                #expect(Defaults.bool(forKey: .hasSeenOnboarding))
                #expect(Defaults.bool(forKey: .hasCompletedFirstLaunch))
                #expect(launches.asked == [true])
                #expect(launches.settingsOpenings == 1)
            }
        }
    }
}

/// Permissions whose checks answer `granted` and whose asynchronous probe is counted.
@MainActor
private final class Permissions {
    var asyncChecks = 0
    private(set) var permissions: AppPermissions!

    init(granted: Bool) {
        let stub = PermissionStub(
            check: { granted },
            // A prompt went up and isn't answered yet: the permission awaits its answer.
            request: { completion in completion(false, true) },
            asyncCheck: { [weak self] in
                self?.asyncChecks += 1
                return granted
            },
            openURL: { _ in }
        )
        permissions = AppPermissions(
            accessibility: AccessibilityPermission(stub: stub),
            screenRecording: ScreenRecordingPermission(stub: stub),
            fullDiskAccess: FullDiskAccessPermission(stub: stub),
            controlCenterAppList: ControlCenterAppListPermission(stub: stub)
        )
    }
}
