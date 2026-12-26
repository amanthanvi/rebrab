//
//  TripwireWitness.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
@testable import Thaw

/// Helpers for the witnesses of the tripwire: windows that are never ordered in, and replaced inputs for one call.
@MainActor
enum TripwireWitness {
    /// A clear 1-pt window of this class that is never ordered in: alpha 1 and a frame on the first screen, so the tripwire
    /// judges it visible, though nothing is shown.
    static func fakeWindow<W: NSWindow>(
        nonactivating: Bool = false, alpha: CGFloat = 1, make: (NSRect, NSWindow.StyleMask) -> W
    ) -> W {
        let origin = NSScreen.screens.first?.frame.origin ?? .zero
        let window = make(
            CGRect(x: origin.x + 10, y: origin.y + 10, width: 1, height: 1),
            nonactivating ? [.borderless, .nonactivatingPanel] : [.borderless]
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        // For the test that does order one in: it is gone once ordered out, with no fade left for the check after the test.
        window.animationBehavior = .none
        window.alphaValue = alpha
        return window
    }

    /// A stand-in panel of a Swift class, never ordered in.
    static func panel<W: NSPanel>(nonactivating: Bool = true, alpha: CGFloat = 1, _ make: (NSRect, NSWindow.StyleMask) -> W) -> W {
        fakeWindow(nonactivating: nonactivating, alpha: alpha, make: make)
    }

    /// Runs `body` with the tripwire's hooks changed.
    static func with<T>(_ change: (inout WindowTripwire.Hooks) -> Void, _ body: () throws -> T) rethrows -> T {
        var hooks = WindowTripwire.hooks
        change(&hooks)
        return try TripwireContext.$hooks.withValue(hooks, operation: body)
    }
}
