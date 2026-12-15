//
//  TestBar.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics

/// A fixed display for reads that keep only items whose centre is on a display (`isParkedOffMenuBarBand`), so a fixture
/// doesn't depend on the Mac's main display. CI's runner has one 1024-point screen (#276).
enum TestBar {
    /// One 1000-point display with its bar at the top, from x 0.
    static let displays = [CGRect(x: 0, y: 0, width: 1000, height: 800)]
    /// A display none of the fixtures' items is on.
    static let elsewhere = [CGRect(x: 5000, y: 0, width: 1000, height: 800)]
}
