//
//  NotchCoverage.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// Where the camera housing covers the menu bar, for the items it hides.
@MainActor
enum NotchCoverage {
    /// Each notched display's notch, in the top-left global coordinates
    /// item bounds use.
    static var rects: [CGRect] {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return [] }
        return NSScreen.screens.compactMap { screen in
            screen.frameOfNotch.map { notch in
                CGRect(
                    x: notch.minX,
                    y: primaryHeight - notch.maxY,
                    width: notch.width,
                    height: notch.height
                )
            }
        }
    }

    /// Whether any of notchRects overlaps item horizontally on its bar.
    nonisolated static func covers(_ item: MenuBarItem, notchRects: [CGRect]) -> Bool {
        notchRects.contains { notch in
            let overlap = notch.intersection(item.bounds)
            return !overlap.isNull && overlap.width > 0
        }
    }
}
