//
//  PanelWaitingTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

/// Waiting for a panel to close, on a one-point transparent panel placed far off every screen.
@MainActor
@Suite("Waiting for a panel to close", .serialized, .windowsOffDesktop)
struct PanelWaitingTests {
    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: CGRect(x: -20000, y: -20000, width: 1, height: 1),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        // Far off every screen already; clear as well, so nothing could be seen if it were moved back.
        OffDesktop.treat(panel)
        return panel
    }

    /// While the panel is up: nothing of it can be seen, and it didn't take the keys.
    private func expectOffDesktop(_ panel: NSPanel, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(panel.alphaValue == 0, "the panel is treated, not only far away", sourceLocation: sourceLocation)
        #expect(OffDesktop.isInvisible(panel), "the panel is up where nothing can be seen", sourceLocation: sourceLocation)
        #expect(!panel.isKeyWindow, "and it holds no keys", sourceLocation: sourceLocation)
    }

    @Test("A panel that isn't on screen needs no wait")
    func alreadyClosed() async {
        let panel = makePanel()
        let start = ContinuousClock.now
        await panel.waitUntilClosed(timeout: .seconds(30))
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test("The wait ends when the panel is ordered out")
    func endsOnClose() async {
        let panel = makePanel()
        panel.orderFrontRegardless()
        #expect(panel.isVisible)
        expectOffDesktop(panel)

        Task { @MainActor in
            panel.orderOut(nil)
        }
        let start = ContinuousClock.now
        await panel.waitUntilClosed(timeout: .seconds(30))

        #expect(!panel.isVisible)
        #expect(ContinuousClock.now - start < .seconds(25), "it ended on the close, not the timeout")
    }

    @Test("A panel that stays up ends the wait at the timeout")
    func endsOnTimeout() async {
        let panel = makePanel()
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        expectOffDesktop(panel)

        await panel.waitUntilClosed(timeout: .milliseconds(50))
        #expect(panel.isVisible)
        expectOffDesktop(panel)
    }
}
