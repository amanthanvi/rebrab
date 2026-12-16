//
//  OnboardingViewRenderTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import Testing
@testable import Thaw
import ThawUI

/// The onboarding screens drawn off screen at the onboarding window's size.
@MainActor
@Suite("Onboarding screens render", .serialized, .scratchDefaults)
struct OnboardingViewRenderTests {
    private static let windowSize = CGSize(
        width: ThawOnboardingWindowMetrics.width,
        height: 640
    )

    private func render(_ view: some View, size: CGSize = windowSize) throws -> (OffscreenRender<AnyView>, Data) {
        let render = OffscreenRender(AnyView(view.frame(width: size.width, height: size.height)), size: size)
        return try (render, render.pixels())
    }

    @Test("The welcome screen draws something at the window's size", .requiresDrawing)
    func welcomeDraws() throws {
        var continued = false
        let (render, pixels) = try render(OnboardingWelcomeView { continued = true })
        #expect(pixels.hasInk)
        #expect(render.host.fittingSize.height <= 700)
        #expect(!continued)
    }

    @Test("The onboarding flow opens on the welcome screen", .requiresDrawing)
    func flowOpensOnWelcome() throws {
        var finished = false
        let flow = ThawOnboardingView(skipsAccessStep: false, detectImportSources: { [] }) { _ in finished = true }
        let (render, pixels) = try render(flow)
        #expect(pixels.hasInk)
        #expect(render.host.fittingSize.height <= 700)
        #expect(!finished)
    }

    @Test("The access step draws exactly the permissions screen without finishing the flow", .requiresDrawing)
    func accessStepDraws() throws {
        let appState = AppState()
        let permissions = appState.permissions
        defer { permissions.stopAllChecks() }
        var finished = false
        let flow = ThawOnboardingView(skipsAccessStep: false, startingStep: .access, detectImportSources: { [] }) { _ in finished = true }
        let alone = try render(
            ThawPermissionsView(mode: .onboarding) {}.environment(permissions).environment(appState)
        ).1
        let (access, pixels) = try render(flow.environment(permissions).environment(appState))
        #expect(pixels.hasInk)
        #expect(pixels == alone)
        #expect(access.host.fittingSize.height <= 700)
        #expect(!finished)
    }

    @Test("The last page draws without finishing the flow", .requiresDrawing)
    func donePageDraws() throws {
        let permissions = OnboardingPreview.permissions(granted: [.accessibility])
        defer { permissions.stopAllChecks() }
        let appState = AppPermissions.$forTesting.withValue(permissions) { AppState() }
        var finished = false
        let flow = ThawOnboardingView(skipsAccessStep: true, startingStep: .done, detectImportSources: { [] }) { _ in finished = true }
        let (done, pixels) = try render(flow.environment(appState).environment(permissions))
        #expect(pixels.hasInk)
        #expect(done.host.fittingSize.height <= 700)
        #expect(!finished)
    }

    @Test("Not Now leaves setup and layout available without profile review", .requiresDrawing)
    func skipsImport() async throws {
        let permissions = OnboardingPreview.permissions(granted: [.accessibility])
        defer { permissions.stopAllChecks() }
        let appState = AppPermissions.$forTesting.withValue(permissions) { AppState() }
        var destination: OnboardingDestination?
        let flow = ThawOnboardingView(skipsAccessStep: true, startingStep: .importOffer, detectImportSources: { [.bartender7] }) {
            destination = $0
        }
        let (host, _) = try render(flow.environment(appState).environment(permissions))
        await host.settle { host.texts().contains("Not Now") }
        try host.press("Not Now")
        await host.settle { host.texts().contains("Open Settings") }
        #expect(host.elements(role: .button, label: "Review Profiles").isEmpty)
        #expect(host.elements(role: .button, label: "Organize Menu Bar…").count == 1)
        #expect(destination == nil)
        try host.press("Open Settings")
        await host.settle { destination != nil }
        #expect(destination == .settings)
    }

    @Test("Imported profiles can be reviewed or left for later by pressing the named button", .requiresDrawing,
          arguments: [OnboardingDestination.profiles, .settings, .organize])
    func importedProfiles(destination: OnboardingDestination) async throws {
        let permissions = OnboardingPreview.permissions(granted: [.accessibility])
        defer { permissions.stopAllChecks() }
        let appState = AppPermissions.$forTesting.withValue(permissions) { AppState() }
        var finished: OnboardingDestination?
        let done = OnboardingDoneView(
            launchAtLogin: OnboardingPreview.launchAtLogin(),
            importOutcome: .profilesAdded,
            onAccessLost: { Issue.record("Accessibility is granted") },
            onFinish: { finished = $0 }
        )
        let (host, _) = try render(done.environment(appState))
        await host.settle { host.texts().contains("Review Profiles") }
        #expect(host.elements(role: .button, label: "Open Settings").count == 1)
        #expect(host.elements(role: .button, label: "Review Profiles").count == 1)
        #expect(finished == nil)
        switch destination {
        case .settings: try host.press("Open Settings")
        case .profiles: try host.press("Review Profiles")
        case .organize: try host.press("Organize Menu Bar…")
        }
        await host.settle { finished != nil }
        #expect(finished == destination)
    }

    @Test("The last page returns to access if a skipped grant has since disappeared", .requiresDrawing)
    func accessLostBeforeDone() async throws {
        let permissions = OnboardingPreview.permissions()
        defer { permissions.stopAllChecks() }
        let appState = AppPermissions.$forTesting.withValue(permissions) { AppState() }
        var returnedToAccess = false
        var finished = false
        let done = OnboardingDoneView(launchAtLogin: OnboardingPreview.launchAtLogin(), onAccessLost: {
            returnedToAccess = true
        }, onFinish: { _ in finished = true })
        let (host, _) = try render(done.environment(appState))
        let returned = await host.settle { returnedToAccess }
        #expect(returned)
        #expect(!finished)
    }

    @Test("The permissions step draws in both modes", .requiresDrawing, arguments: [true, false])
    func permissionsViewDraws(onboarding: Bool) throws {
        let appState = AppState()
        let permissions = appState.permissions
        defer { permissions.stopAllChecks() }
        var continued = false
        let view = ThawPermissionsView(mode: onboarding ? .onboarding : .recovery) {
            continued = true
        }
        let size = Self.windowSize
        let render = OffscreenRender(
            AnyView(view.frame(width: size.width, height: size.height).environment(permissions).environment(appState)),
            size: size
        )
        let pixels = try render.pixels()
        #expect(pixels.hasInk)
        #expect(render.host.fittingSize.width > 0)
        #expect(!continued)
    }

    @Test("The permissions window offers no Reduced mode while Accessibility is missing")
    func noReducedModeOffer() {
        let missing = OnboardingPreview.permissions()
        let granted = OnboardingPreview.permissions(granted: [.accessibility])
        defer {
            missing.stopAllChecks()
            granted.stopAllChecks()
        }
        #expect(fittingHeight(missing) == fittingHeight(granted), "no extra line above the footer")
    }

    private func fittingHeight(_ permissions: AppPermissions) -> CGFloat {
        let host = NSHostingView(rootView: ThawPermissionsView(mode: .onboarding, onContinue: {})
            .frame(width: ThawOnboardingWindowMetrics.width)
            .environment(permissions))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }
}
