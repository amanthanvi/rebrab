//
//  OffDesktop.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
@testable import Thaw

/// What a test window must look like to the person at the Mac the tests run on: nothing. A window is invisible when its
/// alpha is 0 or its frame meets no screen's, so a test that has to order a panel in (to check its sizing, or a wait on its
/// close) treats it first, and the tripwire (WindowTripwire) refuses any other.
@MainActor
enum OffDesktop {
    /// Whether the window can't be seen on any screen as it stands.
    static func isInvisible(_ window: NSWindow) -> Bool {
        isInvisible(alpha: window.alphaValue, frame: window.frame, screens: NSScreen.screens.map(\.frame))
    }

    nonisolated static func isInvisible(alpha: CGFloat, frame: CGRect, screens: [CGRect]) -> Bool {
        alpha == 0 || !screens.contains { $0.intersects(frame) }
    }

    /// What a production presenter seam is given in a test: the panel is treated, then ordered in where nothing shows it.
    static let treatingPresenter: @MainActor @Sendable (NSPanel) -> Void = { panel in
        treat(panel)
        panel.orderFrontRegardless()
    }

    /// Gives a Rebrab Bar panel its real placement and ordering, with the entrance's fade-in and the keys taken out: the panel
    /// is treated as it is ordered in, and nothing asks for the keys (WindowTripwire).
    static func installPresenter(on panel: ThawBarPanel) {
        panel.showing.environment.present = { panel, remainsCurrent in
            guard remainsCurrent() else { return }
            treat(panel)
            panel.orderFrontRegardless()
        }
        panel.showing.environment.makeKey = { _ in }
    }

    /// Treats the window, and moves it off every screen: for a window AppKit orders in the middle of a session, which no test
    /// asserts the frame of.
    static func treatOffEveryScreen(_ window: NSWindow) {
        treat(window)
        let screens = NSScreen.screens.reduce(NSRect.null) { $0.union($1.frame) }
        if NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) {
            window.setFrameOrigin(screens.isNull ? NSPoint(x: 100_000, y: 100_000) : NSPoint(x: screens.maxX + 4000, y: screens.maxY + 4000))
        }
    }

    /// Makes the window invisible, and deaf to the pointer, without moving it: a test that asserts its frame keeps the frame. The
    /// window is marked as hidden by the test, so a later refused fade-up of it is not a finding (WindowTripwire.permitsAlpha).
    static func treat(_ window: NSWindow) {
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        markHiddenByTest(window)
    }

    private nonisolated(unsafe) static var hiddenByTestKey: UInt8 = 0

    /// Marks a window a test hid itself, for the life of the window.
    static func markHiddenByTest(_ window: NSWindow) {
        objc_setAssociatedObject(window, &hiddenByTestKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// Whether a test hid this window itself (`treat`), as opposed to a window that came up at alpha 0 on its own.
    static func isHiddenByTest(_ window: NSWindow) -> Bool {
        (objc_getAssociatedObject(window, &hiddenByTestKey) as? Bool) == true
    }
}
