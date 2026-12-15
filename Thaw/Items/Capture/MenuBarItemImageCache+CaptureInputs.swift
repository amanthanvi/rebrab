//
//  MenuBarItemImageCache+CaptureInputs.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarModel

extension MenuBarItemImageCache {
    /// The display a grouped reveal captures from, the one its item cache
    /// was on when the reveal was chosen, and the Layout or preview host
    /// Capture was pressed in, if any (#499).
    nonisolated struct RevealCaptureTarget {
        let displayID: CGDirectDisplayID
        let admittedDisplayID: CGDirectDisplayID?
        let scale: CGFloat
        var host: RevealGate.CaptureHost?
    }
}
