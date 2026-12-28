//
//  ThawBarShowWiringTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import Testing
@testable import Thaw

/// MB-SB-011: what `ThawBarPanel.show` does for the Visible part's drawing and keyboard, through the real panel: every show, a
/// replacement while the Bar stays open included, is a new presentation (the scroll anchor starts again with it), and a show opened
/// without the keyboard doesn't inherit the session of the one it replaced.
@MainActor
@Suite("Rebrab Bar show wiring", .serialized, .scratchDefaults)
struct ThawBarShowWiringTests {
    /// How often the panel asked to be key.
    private final class KeyAsks {
        var count = 0
        /// What the stubbed `isKey` answers: true once the panel asked to be key.
        var isKey = false
    }

    private func shown(_ body: (ThawBarPanel, AppState, NSScreen, KeyAsks) throws -> Void) throws {
        let keyAsks = KeyAsks()
        let screen = try #require(NSScreen.main)
        let appState = AppState()
        let panel = ThawBarPanel()
        let originalPolicy = NSApp.activationPolicy()
        defer {
            panel.close()
            NSApp.setActivationPolicy(originalPolicy)
        }
        NSApp.setActivationPolicy(.accessory)
        panel.performSetup(
            with: appState,
            displayInvalidations: Empty<Void, Never>(completeImmediately: false),
            displaySettlements: Empty<EnvironmentChange, Never>(completeImmediately: false)
        )
        panel.dismissesOnOutsideClick = false
        // The real placement and show, with the entrance's fade-in and the keys taken out: the panel is treated as it is ordered,
        // and what it would ask the window system for is recorded. A test never makes a nonactivating panel key (WindowTripwire).
        panel.showing.environment.present = { panel, remainsCurrent in
            guard remainsCurrent() else { return }
            OffDesktop.treat(panel)
            panel.orderFrontRegardless()
        }
        panel.showing.environment.makeKey = { _ in
            keyAsks.count += 1
            keyAsks.isKey = true
        }
        panel.showing.environment.isKey = { _ in keyAsks.isKey }
        try body(panel, appState, screen, keyAsks)
    }

    @Test("Every show, a replacement while the Bar stays open and a reopen included, takes a new presentation number")
    func everyShowIsANewPresentation() throws {
        try shown { panel, appState, screen, _ in
            let start = appState.navigationState.thawBarPresentationID
            panel.show(section: .hidden, on: screen)
            #expect(appState.navigationState.thawBarPresentationID == start + 1)
            panel.show(section: .alwaysHidden, on: screen)
            #expect(appState.navigationState.thawBarPresentationID == start + 2, "a replacement while it stays open")
            panel.close()
            panel.show(section: .hidden, on: screen)
            #expect(appState.navigationState.thawBarPresentationID == start + 3, "a reopen of the reused panel")
        }
    }

    @Test("A show opened without the keyboard doesn't inherit the keyboard session of the one it replaced")
    func aPointerShowEndsTheKeyboardSession() throws {
        try shown { panel, _, screen, keyAsks in
            panel.show(section: .hidden, on: screen, triggeredByHotkey: .section)
            #expect(panel.keyboardFocus.isActive)
            // The shortcut show asks to be key (the keys themselves are never taken in a test).
            #expect(keyAsks.count == 1, "the shortcut show asked for the keys")
            #expect(panel.canBecomeKey)
            // The replacement gives up the keys the shortcut show took: it orders the panel out (which hands them back to the
            // app that had them) and in again. The orders are recorded, not made.
            let orders = TripwireContext.OriginalStub()
            let didShow = TripwireWitness.with({ $0.stub = orders }) {
                panel.show(section: .hidden, on: screen, triggeredByHotkey: nil)
            }
            #expect(didShow)
            #expect(orders.calls.contains("orderOut"), "the replacement orders the panel out to give up the keys: \(orders.calls)")
            #expect(!panel.keyboardFocus.isActive)
            #expect(!panel.canBecomeKey, "the replacement can't take the keys")
            #expect(panel.isVisible, "the replacement stays on screen")
            #expect(keyAsks.count == 1, "and doesn't ask for them, so no arrow or Return reaches the bar")
            // Not key: nothing to give up.
            keyAsks.isKey = false
            let quiet = TripwireContext.OriginalStub()
            let didShowAgain = TripwireWitness.with({ $0.stub = quiet }) {
                panel.show(section: .hidden, on: screen, triggeredByHotkey: nil)
            }
            #expect(didShowAgain)
            #expect(!quiet.calls.contains("orderOut"), "a panel that holds no keys isn't ordered out")
            panel.show(section: .hidden, on: screen, triggeredByHotkey: .section)
            #expect(panel.keyboardFocus.isActive, "a shortcut show begins one")
            #expect(keyAsks.count == 2)
        }
    }
}
