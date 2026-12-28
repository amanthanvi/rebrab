//
//  MenuBarVisibilityTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3
//

import AppKit
import CoreGraphics
import MenuBarModel
import Testing
@testable import Thaw

/// A fullscreen app hides only its own display's bar, so a click there must
/// not count as a menu bar click because another display's bar is showing.
struct MenuBarVisibilityTests {
    private let left = CGRect(x: 0, y: 0, width: 2048, height: 1152)
    private let right = CGRect(x: 2048, y: 0, width: 2048, height: 1152)

    private func bar(on display: CGRect) -> CGRect {
        CGRect(x: display.minX, y: display.minY, width: display.width, height: 30)
    }

    @Test("Another display's bar does not make this display's bar visible")
    func otherDisplaysBarDoesNotCount() {
        #expect(!NSScreen.hasMenuBar(among: [bar(on: right)], on: left))
    }

    @Test("A slid bar cannot supply an empty-space gesture on either display")
    func stackedGesture() {
        let lower = left.offsetBy(dx: 0, dy: left.height)
        let point = CGPoint(x: 600, y: lower.minY)
        let slid = bar(on: lower).offsetBy(dx: 0, dy: -30)
        #expect(!NSScreen.hasMenuBar(among: [slid], on: left))
        #expect(!NSScreen.hasMenuBar(among: [slid], on: lower))
        for display in [left, lower] {
            let local = CGPoint(x: point.x, y: display.minY)
            #expect(!HIDEventManager.acceptsBarGesture(at: local, display: display, bars: [slid, nil], mayAutoHide: false, hit: .bar))
        }
        let shown = [bar(on: left), bar(on: lower)]
        #expect(HIDEventManager.acceptsBarGesture(at: point, display: lower, bars: shown, mayAutoHide: false, hit: nil))
        #expect(!HIDEventManager.acceptsBarGesture(at: point, display: left, bars: shown, mayAutoHide: false, hit: nil))
    }

    @Test("An auto-hidden bar needs a menu bar hit even when its window still sits at the top")
    func fullScreenGesture() {
        let point = CGPoint(x: 740, y: left.minY)
        let shown = bar(on: left)
        for hit: MenuBarAXQueries.PointerHit? in [nil, .unknown, .foreign] {
            #expect(!HIDEventManager.acceptsBarGesture(at: point, display: left, bars: [shown], mayAutoHide: true, hit: hit))
        }
        #expect(!HIDEventManager.acceptsBarGesture(at: point, display: left, bars: [], mayAutoHide: true, hit: .bar))
        #expect(HIDEventManager.acceptsBarGesture(at: point, display: left, bars: [shown], mayAutoHide: true, hit: .bar))
    }

    @Test("Gesture checks read only the bounds needed to find this display's bar")
    func gestureBoundsReads() {
        let point = CGPoint(x: 600, y: left.minY)
        let frames: [CGRect?] = [nil, bar(on: right), bar(on: left), bar(on: right)]
        var reads = [Int]()
        let bars = frames.indices.lazy.map { index in
            reads.append(index)
            return frames[index]
        }
        var hits = 0
        func hit() -> MenuBarAXQueries.PointerHit {
            hits += 1
            return .foreign
        }

        // Call outside #expect so the macro cannot evaluate the hit test eagerly.
        let outside = HIDEventManager.acceptsBarGesture(at: point, display: right, bars: bars, mayAutoHide: true, hit: hit())
        #expect(!outside)
        #expect(reads.isEmpty)
        #expect(hits == 0)

        let visible = HIDEventManager.acceptsBarGesture(at: point, display: left, bars: bars, mayAutoHide: false, hit: hit())
        #expect(visible)
        #expect(reads == [0, 1, 2])
        #expect(hits == 0)

        reads.removeAll()
        let foreign = HIDEventManager.acceptsBarGesture(at: point, display: left, bars: bars, mayAutoHide: true, hit: hit())
        #expect(!foreign)
        #expect(reads == [0, 1, 2])
        #expect(hits == 1)
    }

    @Test("This display's bar counts")
    func ownBarCounts() {
        #expect(NSScreen.hasMenuBar(among: [bar(on: right), bar(on: left)], on: left))
    }

    @Test("No bar on screen means none is visible")
    func noBar() {
        #expect(!NSScreen.hasMenuBar(among: [], on: left))
    }

    @Test("A bar that won't report its frame still counts")
    func unknownFrameCounts() {
        #expect(NSScreen.hasMenuBar(among: [nil], on: left))
    }

    @Test("A bar window on the display and none on screen is positive evidence the bar is hidden")
    func hiddenOnlyOnEvidence() {
        #expect(NSScreen.barDrawn(allBarFrames: [bar(on: left)], onScreenBarFrames: [], on: left) == false)
        #expect(NSScreen.barDrawn(allBarFrames: [bar(on: left)], onScreenBarFrames: [bar(on: left)], on: left) == true)
        #expect(NSScreen.barDrawn(allBarFrames: [bar(on: left), bar(on: right)], onScreenBarFrames: [bar(on: right)], on: left) == false)
    }

    @Test("A display with no bar window, or an unreadable list, is unknown, never hidden")
    func unknownWithoutABarWindow() {
        // Displays have separate Spaces off: one bar, on the other display.
        #expect(NSScreen.barDrawn(allBarFrames: [bar(on: right)], onScreenBarFrames: [bar(on: right)], on: left) == nil)
        // The window list couldn't be read.
        #expect(NSScreen.barDrawn(allBarFrames: [], onScreenBarFrames: [], on: left) == nil)
    }

    @Test("An auto-hidden bar that has slid above the display is hidden, not unknown, whether or not the window list calls it on screen")
    func slidAboveTheDisplay() {
        let slid = CGRect(x: left.minX, y: left.minY - 33, width: left.width, height: 33)
        #expect(NSScreen.barDrawn(allBarFrames: [slid], onScreenBarFrames: [], on: left) == false)
        #expect(NSScreen.barDrawn(allBarFrames: [slid], onScreenBarFrames: [slid], on: left) == false, "on screen but off the display")
        // A display below another: its bar slides up into the other's bottom edge, and still belongs to it by horizontal overlap.
        let lower = CGRect(x: 0, y: 1152, width: 2048, height: 1152)
        let slidLower = CGRect(x: 0, y: 1152 - 33, width: 2048, height: 33)
        #expect(NSScreen.barDrawn(allBarFrames: [slidLower], onScreenBarFrames: [], on: lower) == false)
        // A window far above, or beside the display, is not its own.
        let farAbove = CGRect(x: 0, y: -400, width: 2048, height: 33)
        #expect(NSScreen.barDrawn(allBarFrames: [farAbove], onScreenBarFrames: [], on: left) == nil)
        #expect(NSScreen.barDrawn(allBarFrames: [slid], onScreenBarFrames: [], on: right) == nil)
    }

    @Test("Two displays stacked, both bars hidden: each display's own slid bar is its own, and the upper display isn't given the lower one's")
    func stackedBothHidden() {
        let upper = CGRect(x: 0, y: 0, width: 2048, height: 1152)
        let lower = CGRect(x: 0, y: 1152, width: 2048, height: 1152)
        let slidUpper = CGRect(x: 0, y: -33, width: 2048, height: 33)
        let slidLower = CGRect(x: 0, y: 1152 - 33, width: 2048, height: 33)
        // The lower bar's midpoint is inside the upper display, which must not make the upper bar look drawn.
        #expect(upper.contains(CGPoint(x: slidLower.midX, y: slidLower.midY)))
        for onScreen in [[CGRect?](), [slidUpper, slidLower]] {
            #expect(NSScreen.barDrawn(allBarFrames: [slidUpper, slidLower], onScreenBarFrames: onScreen, on: upper) == false)
            #expect(NSScreen.barDrawn(allBarFrames: [slidUpper, slidLower], onScreenBarFrames: onScreen, on: lower) == false)
        }
        // Only the lower bar slid, the upper shown: the upper is drawn, the lower is hidden.
        let shownUpper = CGRect(x: 0, y: 0, width: 2048, height: 33)
        #expect(NSScreen.barDrawn(allBarFrames: [shownUpper, slidLower], onScreenBarFrames: [shownUpper, slidLower], on: upper) == true)
        #expect(NSScreen.barDrawn(allBarFrames: [shownUpper, slidLower], onScreenBarFrames: [shownUpper, slidLower], on: lower) == false)
    }

    @Test("Two displays stacked with Displays have separate Spaces off: the one bar is on the lower display, hidden, and the upper has none")
    func stackedOneBar() {
        let upper = CGRect(x: 0, y: 0, width: 2048, height: 1152)
        let lower = CGRect(x: 0, y: 1152, width: 2048, height: 1152)
        let slidLower = CGRect(x: 0, y: 1152 - 33, width: 2048, height: 33)
        #expect(NSScreen.barDrawn(allBarFrames: [slidLower], onScreenBarFrames: [], on: lower) == false)
        #expect(NSScreen.barDrawn(allBarFrames: [slidLower], onScreenBarFrames: [], on: upper) == nil, "no bar of its own: unknown, never hidden")
        #expect(NSScreen.barDrawn(allBarFrames: [slidLower], onScreenBarFrames: [slidLower], on: upper) == nil)
        // The same bar shown.
        let shownLower = CGRect(x: 0, y: 1152, width: 2048, height: 33)
        #expect(NSScreen.barDrawn(allBarFrames: [shownLower], onScreenBarFrames: [shownLower], on: lower) == true)
        #expect(NSScreen.barDrawn(allBarFrames: [shownLower], onScreenBarFrames: [shownLower], on: upper) == nil)
    }

    @Test("An on-screen list that couldn't be read says nothing: unknown, never hidden")
    func unreadableOnScreenList() {
        let shown = CGRect(x: 0, y: 0, width: 2048, height: 33)
        #expect(NSScreen.barDrawn(allBarFrames: [shown], onScreenBarFrames: [], onScreenListIsReadable: false, on: left) == nil)
        #expect(NSScreen.barDrawn(allBarFrames: [shown], onScreenBarFrames: [], onScreenListIsReadable: true, on: left) == false)
        #expect(NSScreen.barDrawn(allBarFrames: [shown], onScreenBarFrames: [shown], onScreenListIsReadable: true, on: left) == true)
    }

    @Test("A bar window that won't report its frame is no evidence of a bar here, but an on-screen one still counts")
    func unreadableFrames() {
        #expect(NSScreen.barDrawn(allBarFrames: [nil], onScreenBarFrames: [], on: left) == nil)
        #expect(NSScreen.barDrawn(allBarFrames: [nil], onScreenBarFrames: [nil], on: left) == nil)
        #expect(NSScreen.barDrawn(allBarFrames: [bar(on: left)], onScreenBarFrames: [nil], on: left) == true)
    }

    @Test("The top band is as tall as the bar, from the top edge")
    func topBand() {
        #expect(SystemMenuBarVisibility.isInTopBand(pointerY: 1152, displayMaxY: 1152, barHeight: 37))
        #expect(SystemMenuBarVisibility.isInTopBand(pointerY: 1115, displayMaxY: 1152, barHeight: 37))
        #expect(!SystemMenuBarVisibility.isInTopBand(pointerY: 1100, displayMaxY: 1152, barHeight: 37))
    }

    @Test("Every bar on screen belongs to some live display")
    @MainActor
    func liveBarsBelongToADisplay() {
        let anyBarOnScreen = !Bridging.getMenuBarWindowList(option: [.onScreen]).isEmpty
        #expect(!anyBarOnScreen || NSScreen.screens.contains { $0.isSystemMenuBarVisible() })
    }
}
