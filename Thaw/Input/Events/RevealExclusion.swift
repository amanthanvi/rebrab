//
//  RevealExclusion.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics

/// The hit test for rects that hover, click and scroll reveals ignore, so a reveal never fires on
/// top of a surface drawn in the menu bar's band, such as the notch Island's ears or the Floating
/// Capsule. The surface's owner gives HIDEventManager the rects (`revealExclusion`); this decides.
nonisolated enum RevealExclusion {
    /// Whether a point is in one of the rects, with the screen's top row counted too.
    static func contains(_ point: CGPoint, in rects: [CGRect]) -> Bool {
        rects.contains { $0.insetBy(dx: 0, dy: -1).contains(point) }
    }
}
