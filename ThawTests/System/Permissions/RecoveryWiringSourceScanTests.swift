//
//  RecoveryWiringSourceScanTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing

@Suite("Recovery view and window wiring")
struct RecoveryWiringSourceScanTests {
    @Test("The permissions view refreshes the request and cancels it when removed")
    func recoveryViewOwnsItsRequest() throws {
        let source = try PermissionWatchSourceScanTests.source("Thaw/Onboarding/OnboardingPermissionsView.swift")
        let observe = try #require(source.range(of: "autoFinish.note("))
        let disappear = try #require(source.range(of: ".onDisappear(perform: autoFinish.cancel)"))
        try #require(observe.lowerBound < disappear.lowerBound)
        let request = source[observe.lowerBound ..< disappear.lowerBound]
        #expect(request.contains("permissions.refreshPermissionsState()"))
        #expect(request.contains("send: onGranted"))
    }

    @Test("Both the visibility and detachment paths feed the recovery coordinator")
    func windowVisibilityFeedsRecovery() throws {
        let state = try PermissionWatchSourceScanTests.source("Thaw/App/AppState.swift")
        let launch = try PermissionWatchSourceScanTests.source("Thaw/App/AppState+Launch.swift")
        #expect(state.contains("self?.handleWindowVisibilityChanged(id: id, isVisible: isVisible)"))
        #expect(state.contains("if id == .permissions { updatePermissionsWindowVisibility(isVisible) }"))
        #expect(launch.contains("if wasOpen, id == .permissions { updatePermissionsWindowVisibility(false, detached: true) }"))
    }

    @Test("The permissions surface reaches the host finish and the Settings transport classifier")
    func recoveryFinishUsesItsTransportClassifier() throws {
        let view = try PermissionWatchSourceScanTests.source("Thaw/System/Permissions/PermissionsWindow.swift")
        let link = try PermissionWatchSourceScanTests.source("Thaw/Settings/Process/Features/SettingsLink+Onboarding.swift")
        #expect(view.contains("onGranted: { await appState.requestAccessRecoveryFinishOutcome(automatic: true) }"))
        let entry = try #require(link.range(of: "func requestAccessRecoveryFinishOutcome("))
        let submit = try #require(link.range(of: "private func requestFinishOutcome(", range: entry.upperBound ..< link.endIndex))
        let finish = try #require(link.range(of: "func completeFinish(", range: submit.upperBound ..< link.endIndex))
        #expect(link[entry.lowerBound ..< submit.lowerBound].contains("return await requestFinishOutcome(request)"))
        let request = link[submit.lowerBound ..< finish.lowerBound]
        let classifier = try #require(request.range(of: "let outcome = await OnboardingLink.transportOutcome {"))
        let endOfClosure = try #require(request.range(of: "\n        }", range: classifier.upperBound ..< request.endIndex))
        let body = request[classifier.upperBound ..< endOfClosure.lowerBound]
        #expect(body.contains("try await remote.request(OnboardingLink.finish, request, patience: OnboardingLink.patience)"))
    }
    @Test("The replay's final authorization checks both the mode revision and Per-app departure")
    func replayAuthorizationWiring() throws {
        let path = "Thaw/MenuBar/Control/MenuBarMechanism+LeftoverReplay.swift"
        let source = try PermissionWatchSourceScanTests.source(path)
        let start = try #require(source.range(of: "authorizeBeforeWrite: {"))
        let end = try #require(source.range(of: "planIsCurrent:", range: start.upperBound ..< source.endIndex))
        let authorization = source[start.upperBound ..< end.lowerBound]
        #expect(authorization.contains("currentMode != .perApp || !leavingPerApp.isRaised"))
        #expect(authorization.contains("try authorizeTrust()"))
        #expect(authorization.contains("version.withLock({ $0 == snapshot })"))
        let mechanism = try PermissionWatchSourceScanTests.source("Thaw/MenuBar/Control/MenuBarMechanism.swift")
        #expect(mechanism.contains("updateLeftoverReplayMode(newMode)"))
    }

    @Test("Both confirmation and loss of a Standard assertion invalidate the replay plan")
    func standardAssertionMovesReplayRevision() throws {
        let source = try PermissionWatchSourceScanTests.source("Thaw/MenuBar/Control/StandardAllowListHider.swift")
        #expect(source.contains("assertionChanged?()\n            lastAllow = next.apps"))
        #expect(source.contains("assertionChanged?()\n        assessment.invalidate()"))
        let mechanism = try PermissionWatchSourceScanTests.source("Thaw/MenuBar/Control/MenuBarMechanism+StandardHiding.swift")
        #expect(mechanism.contains("standard.assertionChanged = { [weak self] in"))
        #expect(mechanism.contains("guard let self, mode == .standard else { return }"))
    }

}
