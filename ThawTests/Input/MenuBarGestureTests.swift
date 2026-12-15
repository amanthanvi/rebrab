//
//  MenuBarGestureTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

@Suite("Menu bar gesture admission")
struct MenuBarGestureTests {
    @Test("Both edges count on a display offset from the main one")
    func edges() {
        let screen = CGRect(x: -1920, y: -300, width: 1920, height: 1080)
        for point in [CGPoint(x: -1920, y: 780), CGPoint(x: 0, y: 756), CGPoint(x: -960, y: 765)] {
            #expect(MenuBarGesture.mayHit(point, screen: screen, height: 24))
        }
        for point in [CGPoint(x: -1921, y: 780), CGPoint(x: 1, y: 760), CGPoint(x: -15, y: 781), CGPoint(x: -15, y: 755)] {
            #expect(!MenuBarGesture.mayHit(point, screen: screen, height: 24))
        }
    }

    @Test("A missing height permits the live lookup on the right display")
    func unknownHeight() {
        let frame = CGRect(x: 0, y: 900, width: 1440, height: 900)
        let point = CGPoint(x: 700, y: 1764)
        #expect(MenuBarGesture.mayHit(point, screen: frame, height: nil))
        #expect(MenuBarGesture.mayHit(point, screen: frame, height: 0))
        #expect(MenuBarGesture.mayHit(point, screen: frame, height: 37))
        #expect(!MenuBarGesture.mayHit(point, screen: frame, height: 24))
        #expect(!MenuBarGesture.mayHit(CGPoint(x: 700, y: 500), screen: frame, height: nil))
    }

    @Test("Trackpad momentum and scrolling through a document skip live menu bar checks")
    func scrollWork() {
        var pointerChecks = 0
        var liveChecks = 0
        func overBar() -> Bool {
            pointerChecks += 1
            return false
        }
        for step in -10 ... 10 {
            if MenuBarGesture.scroll(horizontal: 0, vertical: CGFloat(step), overBar: overBar()) != nil {
                liveChecks += 1
            }
        }
        #expect(pointerChecks == 0)
        for _ in 0 ..< 1200 {
            if MenuBarGesture.scroll(horizontal: 0, vertical: 20, overBar: overBar()) != nil {
                liveChecks += 1
            }
        }
        #expect(pointerChecks == 1200)
        #expect(liveChecks == 0)
    }

    @Test("A deliberate scroll over the bar uses the average of both axes")
    func direction() {
        #expect(MenuBarGesture.scroll(horizontal: 4, vertical: 7, overBar: true) == .reveal)
        #expect(MenuBarGesture.scroll(horizontal: -7, vertical: -4, overBar: true) == .hide)
        #expect(MenuBarGesture.scroll(horizontal: 30, vertical: -30, overBar: true) == nil)
        #expect(MenuBarGesture.scroll(horizontal: -10, vertical: 0, overBar: true) == nil)
        #expect(MenuBarGesture.scroll(horizontal: 11, vertical: 0, overBar: true) == .reveal)
    }

    @MainActor
    @Test("Out-of-display presses and a small local scroll leave no pending menu bar action", .scratchDefaults)
    func ignoredInput() throws {
        let world = LayoutEditorWorld()
        let app = world.appState
        app.settings.visibility.showOnClick = true
        app.settings.visibility.showOnScroll = true
        app.settings.general.enableSecondaryContextMenu = true
        let manager = HIDEventManager(configuration: app.settings, factory: { _, _ in NullEventMonitor() })
        let screen = try #require(NSScreen.main)
        let point = CGPoint(x: screen.frame.minX - 1, y: screen.frame.maxY)
        #expect(!screen.mayContainMenuBarPoint(point))
        manager.handleShowOnClick(appState: app, screen: screen, clickLocation: point, modifierFlags: [])
        manager.handleSecondaryContextMenu(appState: app, screen: screen, clickLocation: point, modifierFlags: [])
        let scroll = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 1, wheel2: 0, wheel3: 0))
        let event = try #require(NSEvent(cgEvent: scroll))
        try #require(abs(event.scrollingDeltaY + event.scrollingDeltaX) <= 10)
        manager.handleShowOnScroll(with: event, appState: app)
        #expect(manager.pendingMenuBarClick == nil)
        #expect(manager.pendingSecondaryContextMenuTask == nil)
        #expect(!manager.isEnabled)
    }
}
