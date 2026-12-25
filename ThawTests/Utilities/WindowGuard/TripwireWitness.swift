//
//  TripwireWitness.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

/// Helpers for the witnesses of the tripwire: windows that are never ordered in, and replaced inputs for one call.
@MainActor
enum TripwireWitness {
    /// A clear 1-pt stand-in window of this class that is never ordered in: alpha 1 and a frame on the first screen, so the
    /// tripwire judges it visible, though nothing is shown.
    static func panel<W: NSWindow>(
        nonactivating: Bool = true, alpha: CGFloat = 1, _ make: (NSRect, NSWindow.StyleMask) -> W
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
        window.alphaValue = alpha
        return window
    }

    /// A known issue only when it is the tripwire's own, by its text: an unrelated failure in the same call isn't absorbed.
    static func recorded(_ text: String) -> @Sendable (Issue) -> Bool {
        { issue in issue.comments.contains { $0.rawValue.contains(text) } }
    }

    /// Runs `body` with the tripwire's hooks changed.
    static func with<T>(_ change: (inout TripwireContext.Hooks) -> Void, _ body: () throws -> T) rethrows -> T {
        var hooks = TripwireContext.hooks
        change(&hooks)
        return try TripwireContext.$hooks.withValue(hooks, operation: body)
    }
}
