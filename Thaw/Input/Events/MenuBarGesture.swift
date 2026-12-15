//
//  MenuBarGesture.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics

/// Cheap checks for global input. A possible hit still needs the live checks for an empty, visible bar.
nonisolated enum MenuBarGesture {
    enum Scroll {
        case reveal, hide
    }

    /// Both edges count, including the last point of a display above or beside the main one.
    /// Until the height is known, leave the decision to the live hit test.
    static func mayHit(_ point: CGPoint, screen: CGRect, height: CGFloat?) -> Bool {
        guard point.x >= screen.minX, point.x <= screen.maxX, point.y <= screen.maxY, point.y >= screen.minY else { return false }
        guard let height, height > 0 else { return true }
        return point.y >= screen.maxY - height
    }

    /// Small deltas, including the tail of a trackpad gesture, need no pointer or display lookup.
    static func scroll(horizontal: CGFloat, vertical: CGFloat, overBar: @autoclosure () -> Bool) -> Scroll? {
        let delta = (horizontal + vertical) / 2
        guard abs(delta) > 5, overBar() else { return nil }
        return delta > 0 ? .reveal : .hide
    }
}
