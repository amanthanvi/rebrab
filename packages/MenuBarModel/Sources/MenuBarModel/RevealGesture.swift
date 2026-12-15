//
//  RevealGesture.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics

/// The pointer path that makes an auto-hidden menu bar slide down: from where the pointer is up to the top
/// edge of its display, then small movements against that edge. macOS reveals the bar only after movement at
/// the edge, not for a pointer that was merely placed there (observed on 27.2.1). Pure, so the path is tested.
public enum RevealGesture {
    /// How far apart the steps of the approach are.
    public static let approachStep: CGFloat = 12
    /// How far the pointer moves sideways at the edge.
    public static let jitter: CGFloat = 4
    /// How many movements are made against the edge, one every `interval`. Together they last a little over
    /// the second the system takes to start the reveal.
    public static let edgeMoves = 30
    public static let interval: Double = 0.05

    /// Points to move the pointer through, in global display coordinates (origin top left, y down).
    /// `display` is the bounds of the display the pointer is on.
    public static func path(from pointer: CGPoint, in display: CGRect) -> [CGPoint] {
        let x = min(max(pointer.x, display.minX + jitter), display.maxX - jitter)
        let top = display.minY
        var points: [CGPoint] = []
        var y = min(max(pointer.y, top), display.minY + 60)
        while y > top {
            points.append(CGPoint(x: x, y: y))
            y -= approachStep
        }
        for step in 0 ..< edgeMoves {
            points.append(CGPoint(x: x + (step.isMultiple(of: 2) ? jitter : -jitter), y: top))
        }
        return points
    }
}
