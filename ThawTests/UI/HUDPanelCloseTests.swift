//
//  HUDPanelCloseTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

/// #326: a dismissed HUD's panel is closed, not only ordered out. Closing doesn't free a panel that has been on screen in
/// the test host (AppKit's drag-destination registry still holds it, #338), so this checks the close, not the release.
@MainActor
@Suite("A dismissed HUD's panel is closed (#326)", .windowsOffDesktop)
struct HUDPanelCloseTests {
    @MainActor private final class Count {
        var closes = 0
    }

    @Test("Dismissing closes the panel and empties the slot, and the next HUD makes a panel of its own")
    func dismissCloses() throws {
        let announce = RebrabHUD.announce
        RebrabHUD.announce = { _ in }
        defer { RebrabHUD.announce = announce }
        let own = RebrabHUD.Slot()
        RebrabHUD.$slotForTesting.withValue(own) {
            RebrabHUD.show(symbol: "checkmark", text: "Moved RebrabGate to Visible", displayDuration: .seconds(2))
        }
        let panel = try #require(own.panel)
        #expect(panel.isVisible)
        #expect(OffDesktop.isInvisible(panel), "where nothing can be seen")
        let count = Count()
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: nil) { _ in
            MainActor.assumeIsolated { count.closes += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        RebrabHUD.$slotForTesting.withValue(own) { RebrabHUD.dismiss() }
        #expect(count.closes == 1, "closed, not only ordered out")
        #expect(!panel.isVisible)
        #expect(own.panel == nil)
        // Nothing reuses the closed panel: the next HUD in the slot makes a new one.
        RebrabHUD.$slotForTesting.withValue(own) {
            RebrabHUD.show(symbol: "checkmark", text: "Moved RebrabGate to Hidden", displayDuration: .seconds(2))
        }
        let next = try #require(own.panel)
        #expect(next !== panel && next.isVisible)
        RebrabHUD.$slotForTesting.withValue(own) { RebrabHUD.dismiss() }
        #expect(count.closes == 1, "the second dismissal closed its own panel, not the first again")
    }
}
