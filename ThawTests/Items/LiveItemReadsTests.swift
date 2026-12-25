//
//  LiveItemReadsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// Reads of this Mac's own displays and preferences that placement and repairs start from.
@MainActor
@Suite("Live display and preference reads")
struct LiveItemReadsTests {
    @Test("The display bounds are one rectangle per active display, with AppKit's first screen at the origin")
    func displayBounds() {
        let bounds = BarAxis.liveDisplayBounds()
        #expect(bounds == Bridging.activeDisplayIDs().map { CGDisplayBounds($0) })
        // The line above asks CoreGraphics the way the app does, so AppKit is asked as well. CoreGraphics reports no active
        // displays while a display is asleep, so AppKit is only checked when it reports some.
        if !bounds.isEmpty, let primary = NSScreen.screens.first {
            #expect(bounds.contains(CGRect(origin: .zero, size: primary.frame.size)))
        }
    }

    @Test("An item whose process is gone doesn't count as hidden in System Settings")
    func goneProcessIsNotHidden() {
        let item = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.gone"), title: "Gone", instanceIndex: 0),
            windowID: 1,
            ownerPID: 999_999,
            sourcePID: 999_999,
            bounds: CGRect(x: 200, y: 0, width: 24, height: 24),
            title: "Gone",
            isOnScreen: true
        )
        #expect(!MenuBarItemManager.isHiddenBySystemPreferences(item))
    }
}
