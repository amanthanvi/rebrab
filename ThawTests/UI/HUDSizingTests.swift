//
//  HUDSizingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
import ThawUI
@testable import Thaw

/// The move HUD crashed Rebrab on the M1 gate: the panel's hosting view resized the panel that show() had
/// just sized, and AppKit gave up the constraint pass ("Moved <C> to Visible", a 228 pt capsule). Offscreen
/// it never crashed, but on CI's runner the hosting view still resized the panel after show() even with its
/// sizing options cleared. So the panel must keep the frame show() gave it, whatever that frame is on the
/// screen at hand, and a recurrence of the crash takes the test host down.
///
/// Each HUD here shows in a panel slot of its own (RebrabHUD.slotForTesting). Every other HUD shares one panel,
/// and on CI, where tests run in parallel, MissingItemHotkeyTests.missingItemSaysSo showed its real HUD ("Status
/// isn't running, so its menu bar item can't open") during this test's wait, resizing the shared panel to 386 points.
@MainActor
@Suite("The HUD capsule keeps the frame show() gives it", .serialized, .windowsOffDesktop)
struct HUDSizingTests {
    @Test(
        "A move HUD settles at its own frame, for widths around the gate's crash",
        arguments: [
            "Moved RebrabGateC to Visible", "Moved RebrabGateC to Hidden", "Moved RebrabGate to Visible",
            "Moved RebrabGateCC to Visible", "Moved RebrabGateCCC to Visible", "Moved C1 to Visible",
            "Moved RebrabGateA to Hidden", "RebrabGateC didn’t stay in Hidden",
        ]
    )
    func settles(text: String) async throws {
        let announce = RebrabHUD.announce
        RebrabHUD.announce = { _ in }
        defer { RebrabHUD.announce = announce }
        try await RebrabHUD.$slotForTesting.withValue(RebrabHUD.Slot()) {
            RebrabHUD.show(symbol: "checkmark", text: "\(text)", displayDuration: .seconds(2))
            let panel = try #require(RebrabHUD.currentPanel)
            let shown = panel.frame
            #expect(shown == shown.integral, "show() sizes the panel in whole points")
            try await Task.sleep(for: .milliseconds(600))
            #expect(panel.frame == shown, "nothing but show() resized the panel")
            #expect(panel.contentView is PanelContent)
            RebrabHUD.dismiss()
        }
    }

    @Test("The capsule's frame is in whole points")
    func wholePoints() throws {
        let screen = try #require(NSScreen.screens.first)
        let frame = RebrabHUD.frame(fitting: CGSize(width: 227.4, height: 33.6), placement: .center, on: screen)
        #expect(frame == frame.integral)
        #expect(frame.width >= 227.4 && frame.height >= 34)
    }
}
