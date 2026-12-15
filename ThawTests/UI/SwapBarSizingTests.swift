//
//  SwapBarSizingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import Testing
@testable import Thaw

/// The Swap Bar used to be its panel's content view, so its hosting view could resize the panel its manager had
/// just placed, as the HUD's did on the M1 gate. Inside PanelContent it sizes nothing: the panel keeps the frame the
/// manager gives it, on screen, and when the bar's content changes the manager alone fits the panel to it.
///
/// Part of the view suite, which runs one test at a time, because its tests look for a Swap Bar panel on screen.
extension SwapBarViewTests {
    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test("On screen the bar settles at its own frame, and is fitted again, by its manager, when its content narrows", .requiresDrawing)
    func settlesOnScreen() async throws {
        let profiles = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: profiles) }
        let suites = ScratchSuites(prefix: "SwapBarSizing")
        let appState = ProfileManager.$directoryOverride.withValue(profiles) { AppState(defaultsStore: suites.store()) }
        appState.profilesFeature.isOn = true
        appState.settings.visibility.enableSwapBar = false
        let manager = SwapBarManager()
        manager.orderFront = OffDesktop.treatingPresenter
        manager.startPointerMonitor = { _ in
            EventMonitor.passive(for: [.mouseMoved], scope: .local) { _ in
                // Never started, so it never fires.
            }
        }
        manager.performSetup(with: appState, displaySettlements: PassthroughSubject<EnvironmentChange, Never>())
        defer {
            appState.settings.visibility.enableSwapBar = false
            manager.panel?.orderOut(nil)
        }

        appState.settings.visibility.enableSwapBar = true
        await waitUntil { manager.panel?.isVisible == true }
        let panel = try #require(manager.panel)
        try #require(panel.isVisible && OffDesktop.isInvisible(panel))
        #expect(!panel.isKeyWindow)
        #expect(panel.contentView is PanelContent)
        let shown = panel.frame
        #expect(shown == shown.integral, "the manager sizes the panel in whole points")
        #expect(shown.size == panel.fittingContentSize)
        try await Task.sleep(for: .milliseconds(600))
        #expect(panel.frame == shown, "nothing but the manager resized the panel")

        // Without profiles the bar drops its profile menu, so it is narrower.
        appState.profilesFeature.isOn = false
        await waitUntil { panel.frame.width < shown.width }
        let fitted = panel.frame
        #expect(fitted.width < shown.width, "the manager fitted the panel to the narrower bar")
        #expect(fitted == fitted.integral)
        #expect(fitted.size == panel.fittingContentSize)
        #expect(fitted.maxY == shown.maxY, "still just under the menu bar")
        try await Task.sleep(for: .milliseconds(600))
        #expect(panel.frame == fitted, "nothing but the manager resized the panel")
    }

    @Test("The bar's frame is in whole points on every display")
    func frameInWholePoints() {
        for screen in NSScreen.screens {
            let frame = SwapBarManager.frame(fitting: SwapBarPanel.wholePoints(CGSize(width: 331.3, height: 55.2)), on: screen)
            #expect(frame == frame.integral)
            #expect(frame.size == CGSize(width: 332, height: 56))
            #expect(screen.frame.contains(frame))
        }
    }
}
