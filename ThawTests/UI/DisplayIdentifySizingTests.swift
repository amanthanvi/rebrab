//
//  DisplayIdentifySizingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

/// The Identify card used to be its panel's content view, so its hosting view could resize the panel flash() had
/// just centred, as the HUD's did on the M1 gate. Inside PanelContent it sizes nothing: each display's panel keeps
/// the frame flash() gives it, on screen.
@MainActor
@Suite("The Identify overlay keeps the frame flash() gives it", .serialized, .windowsOffDesktop)
struct DisplayIdentifySizingTests {
    @Test("Each display's card settles at its own frame, and a second Identify reuses its panel")
    func settles() async throws {
        defer { DisplayIdentifyOverlay.dismissAll() }
        DisplayIdentifyOverlay.flash(duration: .seconds(5))
        let panels = DisplayIdentifyOverlay.panels
        #expect(panels.count == NSScreen.managedScreens.count)
        var shown: [CGDirectDisplayID: CGRect] = [:]
        for screen in NSScreen.managedScreens {
            let panel = try #require(panels[screen.displayID])
            #expect(panel.contentView is PanelContent)
            #expect(panel.frame == DisplayIdentifyOverlay.frame(centeredIn: screen.frame))
            #expect(panel.frame == panel.frame.integral, "flash() sizes the panel in whole points")
            shown[screen.displayID] = panel.frame
        }
        try await Task.sleep(for: .milliseconds(600))
        for (id, frame) in shown {
            #expect(panels[id]?.frame == frame, "nothing but flash() resized the panel")
        }

        DisplayIdentifyOverlay.flash(duration: .seconds(5))
        for (id, panel) in panels {
            #expect(DisplayIdentifyOverlay.panels[id] === panel, "a second Identify reuses the panel rather than stacking one")
            #expect(panel.frame == shown[id])
        }
    }

    @Test("The card is centred in whole points, whatever the display's size", arguments: [
        CGRect(x: 0, y: 0, width: 1512, height: 982),
        CGRect(x: 0, y: 0, width: 1511, height: 981),
        CGRect(x: -1693, y: 211, width: 1693, height: 951),
    ])
    func wholePoints(screenFrame: CGRect) {
        let frame = DisplayIdentifyOverlay.frame(centeredIn: screenFrame)
        #expect(frame == frame.integral)
        #expect(abs(frame.midX - screenFrame.midX) <= 0.5 && abs(frame.midY - screenFrame.midY) <= 0.5)
    }
}
