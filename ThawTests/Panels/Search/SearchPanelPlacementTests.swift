//
//  SearchPanelPlacementTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import Testing
@testable import Thaw

/// Where Search opens (QS-009): centred, at the pointer, or where it was last dragged, always on screen.
@Suite("Search panel placement")
struct SearchPanelPlacementTests {
    /// A 1920 by 1080 main display with a 30-point menu bar.
    static let main = SearchPanelDisplay(
        uuid: "MAIN",
        frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
        visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1050)
    )
    /// A smaller display to the right of the main one, lower down, with its own menu bar.
    static let right = SearchPanelDisplay(
        uuid: "RIGHT",
        frame: CGRect(x: 1920, y: 100, width: 1440, height: 900),
        visibleFrame: CGRect(x: 1920, y: 100, width: 1440, height: 870)
    )
    /// A display stacked above the main one.
    static let above = SearchPanelDisplay(
        uuid: "ABOVE",
        frame: CGRect(x: 0, y: 1080, width: 1920, height: 1080),
        visibleFrame: CGRect(x: 0, y: 1080, width: 1920, height: 1050)
    )
    static let displays = [main, right, above]
    /// A 1024 by 768 display with a visible frame 700 points tall, about CI's runner: short enough that
    /// Centered's window reaches the top of the visible frame.
    static let short = SearchPanelDisplay(
        uuid: "SHORT",
        frame: CGRect(x: 0, y: 0, width: 1024, height: 768),
        visibleFrame: CGRect(x: 0, y: 43, width: 1024, height: 700)
    )

    static let open = SearchPanelGeometry.contentSize(isCollapsed: false)
    static let field = SearchPanelGeometry.contentSize(isCollapsed: true).height

    /// The glass inside a window frame: the window less the margin the glass draws its shadow in.
    static func glass(_ window: CGRect) -> CGRect {
        window.insetBy(dx: SearchPanelGeometry.margin, dy: SearchPanelGeometry.margin)
    }

    static func frame(
        _ placement: SearchPanelPlacement,
        on display: SearchPanelDisplay,
        pointer: CGPoint = .zero,
        saved: SearchPanelSavedPosition? = nil,
        isCollapsed: Bool = false
    ) -> CGRect {
        SearchPanelGeometry.frame(isCollapsed: isCollapsed, placement: placement, on: display, pointer: pointer, saved: saved)
    }

    /// Within the half point a whole-point frame can round away.
    static func near(_ a: CGFloat, _ b: CGFloat) -> Bool {
        abs(a - b) <= 0.5
    }

    /// Whether the glass, opened to its full height from the frame's top, lies inside the visible frame.
    static func openGlassFits(_ window: CGRect, in visible: CGRect) -> Bool {
        let glass = glass(window)
        let opened = CGRect(x: glass.minX, y: glass.maxY - open.height, width: open.width, height: open.height)
        return visible.contains(opened)
    }

    @Test("Raw values are the stored names; Centered, as before, is the default")
    func rawValues() {
        #expect(SearchPanelPlacement.allCases.map(\.rawValue) == ["centered", "pointer", "saved"])
        #expect(Defaults.DefaultValue.menuBarSearchPlacement == .centered)
    }

    // MARK: The display under the pointer

    @Test("The display under the pointer is the one it opens on", arguments: [
        (CGPoint(x: 960, y: 500), 0),
        (CGPoint(x: 2500, y: 500), 1),
        (CGPoint(x: 1920, y: 500), 1), // a left edge belongs to its display
        (CGPoint(x: 960, y: 1080), 0), // the very top of the main display, not the bottom of the one above
        (CGPoint(x: 960, y: 1080.5), 2),
        (CGPoint(x: 960, y: 2160), 2),
    ])
    func displayUnderPointer(pointer: CGPoint, expected: Int) {
        for placement in SearchPanelPlacement.allCases {
            let index = SearchPanelGeometry.openingDisplayIndex(placement: placement, pointer: pointer, saved: nil, in: Self.displays)
            #expect(index == expected, "\(placement)")
        }
    }

    @Test("A pointer on no display picks none, so the panel falls back to the main display")
    func pointerOffEveryDisplay() {
        #expect(SearchPanelGeometry.openingDisplayIndex(placement: .pointer, pointer: CGPoint(x: -5, y: 500), saved: nil, in: Self.displays) == nil)
        #expect(SearchPanelGeometry.openingDisplayIndex(placement: .centered, pointer: CGPoint(x: 2500, y: 50), saved: nil, in: Self.displays) == nil)
    }

    // MARK: Centered

    @Test("Centered is the panel's old frame on the display under the pointer, wherever the pointer is")
    func centered() {
        for pointer in [CGPoint(x: 10, y: 10), CGPoint(x: 1900, y: 1070)] {
            for isCollapsed in [false, true] {
                #expect(Self.frame(.centered, on: Self.main, pointer: pointer, isCollapsed: isCollapsed)
                    == SearchPanelGeometry.frame(isCollapsed: isCollapsed, in: Self.main.visibleFrame))
            }
        }
    }

    // MARK: At the pointer

    @Test("At the pointer centres the search field on it")
    func atThePointer() {
        let pointer = CGPoint(x: 960, y: 500)
        let glass = Self.glass(Self.frame(.pointer, on: Self.main, pointer: pointer))
        #expect(glass.size == Self.open)
        #expect(glass.midX == pointer.x)
        #expect(Self.near(glass.maxY - Self.field / 2, pointer.y))
    }

    @Test("Collapsing to the field keeps the window's top, so the field stays under the pointer")
    func atThePointerCollapsed() {
        let pointer = CGPoint(x: 2500, y: 600)
        let open = Self.frame(.pointer, on: Self.right, pointer: pointer)
        let collapsed = Self.frame(.pointer, on: Self.right, pointer: pointer, isCollapsed: true)
        #expect(collapsed.maxY == open.maxY)
        #expect(collapsed.minX == open.minX)
        #expect(collapsed.height < open.height)
        #expect(SearchPanelGeometry.resized(open, isCollapsed: true) == collapsed)
        #expect(SearchPanelGeometry.resized(collapsed, isCollapsed: false) == open)
    }

    @Test("Near an edge or over the menu bar, the open glass is moved the least to stay on the display", arguments: [
        CGPoint(x: 1915, y: 1078), // the top-right corner, over the menu bar
        CGPoint(x: 2, y: 3), // the bottom-left corner
        CGPoint(x: 960, y: 1060), // over the menu bar, mid-screen
        CGPoint(x: 1900, y: 400), // the right edge
    ])
    func atThePointerClamped(pointer: CGPoint) {
        let visible = Self.main.visibleFrame
        let window = Self.frame(.pointer, on: Self.main, pointer: pointer)
        let glass = Self.glass(window)
        #expect(Self.openGlassFits(window, in: visible))
        // Moved the least: the glass touches the edge it was pushed off, or is where it was asked to be.
        let wantedX = pointer.x - Self.open.width / 2
        #expect(glass.minX == wantedX || glass.minX == visible.minX || glass.maxX == visible.maxX)
        let wantedTop = pointer.y + Self.field / 2
        #expect(Self.near(glass.maxY, wantedTop) || window.maxY == visible.maxY || glass.maxY - Self.open.height == visible.minY)
        #expect(window.maxY <= visible.maxY, "AppKit would move a window whose top is above the visible frame")
        #expect(window == window.integral)
    }

    @Test("Over the main display's menu bar, the window hangs from the bottom of the menu bar, its glass a margin lower")
    func atThePointerInTheMenuBar() {
        let window = Self.frame(.pointer, on: Self.main, pointer: CGPoint(x: 960, y: 1070))
        #expect(window.maxY == Self.main.visibleFrame.maxY)
        #expect(Self.glass(window).maxY == Self.main.visibleFrame.maxY - SearchPanelGeometry.margin)
        #expect(Self.glass(window).midX == 960)
    }

    @Test("On a short display each placement opens inside the visible frame, so AppKit moves nothing", arguments: SearchPanelPlacement.allCases)
    func shortDisplay(placement: SearchPanelPlacement) {
        let visible = Self.short.visibleFrame
        // Over the menu bar, and saved at the display's very top: the highest each placement is asked for.
        let pointer = CGPoint(x: 512, y: 760)
        let saved = SearchPanelSavedPosition(displayUUID: "SHORT", x: 137, y: 0)
        for isCollapsed in [false, true] {
            let window = Self.frame(placement, on: Self.short, pointer: pointer, saved: saved, isCollapsed: isCollapsed)
            #expect(visible.contains(window), "\(placement), collapsed: \(isCollapsed)")
            #expect(Self.openGlassFits(window, in: visible), "\(placement), collapsed: \(isCollapsed)")
        }
    }

    @Test("A display smaller than the glass centres it across and hangs it from the top")
    func displaySmallerThanTheGlass() {
        let small = SearchPanelDisplay(
            uuid: "SMALL",
            frame: CGRect(x: 0, y: 0, width: 640, height: 400),
            visibleFrame: CGRect(x: 0, y: 0, width: 640, height: 375)
        )
        for placement in [SearchPanelPlacement.pointer, .saved] {
            let saved = SearchPanelSavedPosition(displayUUID: "SMALL", x: 600, y: 300)
            let glass = Self.glass(Self.frame(placement, on: small, pointer: CGPoint(x: 600, y: 20), saved: saved))
            #expect(glass.midX == small.visibleFrame.midX, "\(placement)")
            #expect(glass.maxY == small.visibleFrame.maxY - SearchPanelGeometry.margin, "\(placement)")
        }
    }

    // MARK: Where you left it

    @Test("A dragged frame is saved against its display and opens there again, at the same frame")
    func savedRoundTrip() throws {
        let dragged = CGRect(x: 2000, y: 300, width: SearchPanelGeometry.windowSize(isCollapsed: false).width, height: SearchPanelGeometry.windowSize(isCollapsed: false).height)
        let saved = try #require(SearchPanelGeometry.savedPosition(for: dragged, on: Self.right))
        #expect(saved.displayUUID == "RIGHT")
        #expect(saved.x == 2000 + SearchPanelGeometry.margin - 1920)
        #expect(saved.y == 1000 - (dragged.maxY - SearchPanelGeometry.margin))
        // The pointer is on the main display, but the panel opens where it was left.
        let index = SearchPanelGeometry.openingDisplayIndex(placement: .saved, pointer: CGPoint(x: 960, y: 500), saved: saved, in: Self.displays)
        #expect(index == 1)
        #expect(Self.frame(.saved, on: Self.right, pointer: CGPoint(x: 960, y: 500), saved: saved) == dragged)
        // Collapsed, the field is in the same spot.
        let collapsed = Self.frame(.saved, on: Self.right, saved: saved, isCollapsed: true)
        #expect(collapsed.maxY == dragged.maxY)
        #expect(collapsed.minX == dragged.minX)
    }

    @Test("A saved position follows its display when the displays are rearranged")
    func savedFollowsItsDisplay() {
        let saved = SearchPanelSavedPosition(displayUUID: "RIGHT", x: 120, y: 80)
        var moved = Self.right
        moved.frame = CGRect(x: -1440, y: -300, width: 1440, height: 900)
        moved.visibleFrame = CGRect(x: -1440, y: -300, width: 1440, height: 870)
        let glass = Self.glass(Self.frame(.saved, on: moved, saved: saved))
        #expect(glass.minX == moved.frame.minX + 120)
        #expect(glass.maxY == moved.frame.maxY - 80)
    }

    @Test("A saved position on a display that's gone opens centred on the display under the pointer")
    func savedDisplayGone() {
        let saved = SearchPanelSavedPosition(displayUUID: "UNPLUGGED", x: 300, y: 200)
        let pointer = CGPoint(x: 2500, y: 500)
        let index = SearchPanelGeometry.openingDisplayIndex(placement: .saved, pointer: pointer, saved: saved, in: Self.displays)
        #expect(index == 1)
        for isCollapsed in [false, true] {
            #expect(Self.frame(.saved, on: Self.right, pointer: pointer, saved: saved, isCollapsed: isCollapsed)
                == SearchPanelGeometry.frame(isCollapsed: isCollapsed, in: Self.right.visibleFrame))
        }
    }

    @Test("Where you left it, before any drag, opens centred")
    func savedNeverDragged() {
        let index = SearchPanelGeometry.openingDisplayIndex(placement: .saved, pointer: CGPoint(x: 960, y: 1500), saved: nil, in: Self.displays)
        #expect(index == 2)
        #expect(Self.frame(.saved, on: Self.above) == SearchPanelGeometry.frame(isCollapsed: false, in: Self.above.visibleFrame))
    }

    @Test("Only Where you left it opens on the saved display; the others follow the pointer")
    func savedIgnoredByOtherPlacements() {
        let saved = SearchPanelSavedPosition(displayUUID: "RIGHT", x: 100, y: 100)
        for placement in [SearchPanelPlacement.centered, .pointer] {
            #expect(SearchPanelGeometry.openingDisplayIndex(placement: placement, pointer: CGPoint(x: 960, y: 500), saved: saved, in: Self.displays) == 0)
        }
    }

    @Test("A saved position off a display that has since shrunk is brought back on it")
    func savedClampedToAShrunkDisplay() {
        let saved = SearchPanelSavedPosition(displayUUID: "RIGHT", x: 1300, y: 850)
        var shrunk = Self.right
        shrunk.frame = CGRect(x: 1920, y: 100, width: 1024, height: 640)
        shrunk.visibleFrame = CGRect(x: 1920, y: 100, width: 1024, height: 615)
        let window = Self.frame(.saved, on: shrunk, saved: saved)
        #expect(Self.openGlassFits(window, in: shrunk.visibleFrame))
        let glass = Self.glass(window)
        #expect(glass.maxX == shrunk.visibleFrame.maxX)
        #expect(glass.maxY - Self.open.height == shrunk.visibleFrame.minY)
    }

    @Test("A position saved above the visible frame reads back capped, so the window's top is inside it; a lower one reads back as saved")
    func savedTooHighReadsBackCapped() {
        let tooHigh = SearchPanelSavedPosition(displayUUID: "SHORT", x: 137, y: 0)
        #expect(tooHigh.glassTopLeft(on: Self.short) == CGPoint(x: 137, y: Self.short.visibleFrame.maxY - SearchPanelGeometry.margin))
        let low = SearchPanelSavedPosition(displayUUID: "SHORT", x: 137, y: 300)
        #expect(low.glassTopLeft(on: Self.short) == CGPoint(x: 137, y: 768 - 300))
    }

    @Test("A display without a UUID can't hold a saved position")
    func noUUIDNoSave() {
        var anonymous = Self.main
        anonymous.uuid = nil
        #expect(SearchPanelGeometry.savedPosition(for: CGRect(x: 10, y: 10, width: 830, height: 554), on: anonymous) == nil)
    }

    // MARK: Storage

    @Test("The saved position round-trips through its stored dictionary")
    func storedRoundTrip() {
        let saved = SearchPanelSavedPosition(displayUUID: "RIGHT", x: 12.5, y: -40)
        #expect(SearchPanelSavedPosition(stored: saved.stored) == saved)
    }

    @Test("A stored position missing a part, or not finite, reads as none")
    func storedGarbage() {
        let garbage: [[String: Any]] = [
            [:],
            ["display": "RIGHT", "x": 1.0],
            ["display": "", "x": 1.0, "y": 2.0],
            ["display": "RIGHT", "x": "1", "y": 2.0],
            ["display": "RIGHT", "x": Double.nan, "y": 2.0],
            ["display": "RIGHT", "x": 1.0, "y": Double.infinity],
            ["display": 7, "x": 1.0, "y": 2.0],
        ]
        for stored in garbage {
            #expect(SearchPanelSavedPosition(stored: stored) == nil, "\(stored)")
        }
    }
}
