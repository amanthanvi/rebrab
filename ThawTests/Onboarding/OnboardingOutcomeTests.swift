//
//  OnboardingOutcomeTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

@Suite("Onboarding outcome")
struct OnboardingOutcomeTests {
    @Test("A first onboarding starts in Simple Mode, whatever the mode was")
    func firstOnboardingStartsSimple() {
        #expect(OnboardingMode.simpleMode(current: false, hasSeenOnboarding: false))
        #expect(OnboardingMode.simpleMode(current: true, hasSeenOnboarding: false))
    }

    @Test("A replay or an upgrade keeps the mode in use", arguments: [false, true])
    func replayKeepsMode(current: Bool) {
        #expect(OnboardingMode.simpleMode(current: current, hasSeenOnboarding: true) == current)
    }
}

@MainActor
@Suite("Settings after onboarding", .serialized, .scratchDefaults)
struct OnboardingDestinationTests {
    @Test("Organize opens Layout without a profile apply or a layout write",
          arguments: [false, true])
    func organize(reducedMode: Bool) async throws {
        let permissions = OnboardingPreview.permissions(granted: [.accessibility])
        defer { permissions.stopAllChecks() }
        if reducedMode { ReducedModeController.choose(keepingWithAccessibility: true) }
        let launches = AppState.LaunchRecord()
        try await AppPermissions.$forTesting.withValue(permissions) {
            try await AppState.$launchesForTesting.withValue(launches) {
                let appState = AppState()
                appState.profilesFeature.isOn = false
                appState.navigationState.settingsNavigationIdentifier = .privacy
                appState.settings.general.simpleMode = true
                #expect(appState.canOrganizeAfterSetup == !reducedMode)
                let handler = try #require(OnboardingLink.app(appState).requests[OnboardingLink.finish])
                let request = OnboardingLink.Finish(completesWelcome: true, destination: .organize)
                let payload = try #require(SettingsLinkPayload.encode(request))
                let answer = try await handler(payload)
                #expect(SettingsLinkPayload.decode(OnboardingLink.Answer.self, from: answer)?.closesWindow == true)
                #expect(launches.settingsOpenings == 1)
                #expect(appState.settings.general.simpleMode == reducedMode)
                #expect(appState.navigationState.settingsNavigationIdentifier == (reducedMode ? .privacy : .menuBarLayout))
                #expect(!appState.profilesFeature.isOn)
                #expect(appState.profileManager.layoutTask == nil)
                #expect(!appState.layoutUndo.canUndo)
            }
        }
    }

    @Test("The host queues Profiles before it lets the welcome close its last window")
    func reviewBeforeDismissal() async throws {
        let permissions = OnboardingPreview.permissions(granted: [.accessibility])
        defer { permissions.stopAllChecks() }
        let child = FakeSettingsChild()
        let host = SettingsProcessHost(
            app: .init(reloadSettings: {}, openInApp: { _ in }, pageChanged: { _ in }, quit: {}),
            isEnabled: { true },
            launch: { try child.launch(arguments: $0, onEnd: $1) }
        )
        try #require(host.show(pane: SettingsProcessRoute.permissions, simpleMode: true))
        let welcome = try #require(child.launches.first)
        defer { try? welcome.fromChild.fileHandleForWriting.close() }
        try AppPermissions.$forTesting.withValue(permissions) {
            try AppState.$settingsProcessHostForTesting.withValue(host) {
                let appState = AppState()
                // Mark setup as started without touching the real menu bar. Keep the
                // app from changing its activation policy for the fake Settings window.
                AppState.$launchesForTesting.withValue(AppState.LaunchRecord()) {
                    appState.launch(withPermissions: true)
                }
                appState.navigationState.isSettingsPresented = true
                appState.settings.general.simpleMode = true
                try #require(appState.canReviewImportedProfiles && appState.engineLaunchRequested)
                let answer = appState.completeFinish(.init(completesWelcome: true, destination: .profiles))
                #expect(answer.closesWindow)
                // No actor hop between the reply and this assertion.
                #expect(host.unconfirmedGenerations[host.generation]?.targets == [SettingsProcessRoute.permissions, "Profiles"])
            }
        }
        #expect(await settingsLinkWait { child.receivedMessages.contains(.show(pane: "Profiles")) })
        #expect(child.launches.count == 1)
    }

    @Test("The Settings process can request Profiles without applying a profile, or finish normally",
          arguments: [OnboardingDestination.profiles, .settings])
    func finish(destination: OnboardingDestination) async throws {
        let permissions = OnboardingPreview.permissions(granted: [.accessibility])
        defer { permissions.stopAllChecks() }
        let launches = AppState.LaunchRecord()
        try await AppPermissions.$forTesting.withValue(permissions) {
            try await AppState.$launchesForTesting.withValue(launches) {
                let appState = AppState()
                let manager = appState.profileManager
                let entry = ProfileExportEntry(profile: Profile(name: "Desk", content: Bartender7ProfileTemplate.defaultBase))
                let data = try manager.encoder.encode(ProfileExportBundle(entries: [entry]))
                let report = try manager.importProfile(fromContents: data)
                #expect(report.added == 1)
                appState.navigationState.settingsNavigationIdentifier = .privacy
                appState.settings.general.simpleMode = true
                let handler = try #require(OnboardingLink.app(appState).requests[OnboardingLink.finish])
                let request = OnboardingLink.Finish(completesWelcome: true, destination: destination)
                let payload = try #require(SettingsLinkPayload.encode(request))
                let reply = try await handler(payload)
                let answer = try #require(SettingsLinkPayload.decode(OnboardingLink.Answer.self, from: reply))
                #expect(answer.closesWindow)
                #expect(launches.settingsOpenings == 1)
                #expect(appState.navigationState.settingsNavigationIdentifier == (destination == .profiles ? .profiles : .privacy))
                #expect(appState.settings.general.simpleMode == (destination == .settings))
                #expect(manager.profiles.map(\.name) == ["Desk"])
                #expect(manager.activeProfileID == nil)
                #expect(manager.layoutTask == nil)
                #expect(Defaults.bool(forKey: .hasCompletedFirstLaunch))
            }
        }
    }

    @Test("A stale review request cannot enable Profiles or leave Reduced Mode", arguments: [true, false])
    func unavailable(reducedMode: Bool) {
        let permissions = OnboardingPreview.permissions(granted: [.accessibility])
        defer { permissions.stopAllChecks() }
        if reducedMode { ReducedModeController.choose(keepingWithAccessibility: true) }
        AppPermissions.$forTesting.withValue(permissions) {
            AppState.$launchesForTesting.withValue(AppState.LaunchRecord()) {
                let appState = AppState()
                appState.profilesFeature.isOn = reducedMode
                appState.navigationState.settingsNavigationIdentifier = .privacy
                #expect(!appState.canReviewImportedProfiles)
                appState.finishOnboarding(.profiles)
                #expect(appState.settings.general.simpleMode)
                #expect(appState.navigationState.settingsNavigationIdentifier == .privacy)
                #expect(appState.profilesFeature.isOn == reducedMode)
                #expect(ReducedModeController.isKeptWithAccessibility == reducedMode)
            }
        }
    }
}
