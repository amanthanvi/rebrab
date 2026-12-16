//
//  IslandFeelTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
import SwiftUI
import Testing
@testable import NotchIsland

/// The hover haptic's gate (NS-SURF-024), alone with an injected clock.
struct HoverHapticGateTests {
    private let start = ContinuousClock.now

    @Test("A real entry taps; a second within the cooldown doesn't; one after it does")
    func cooldown() {
        var gate = HoverHapticGate()
        let first = gate.shouldTap(enabled: true, pointerMoved: true, mouseButtonHeld: false, dragging: false, now: start)
        let soon = gate.shouldTap(enabled: true, pointerMoved: true, mouseButtonHeld: false, dragging: false, now: start + .seconds(1))
        let later = gate.shouldTap(enabled: true, pointerMoved: true, mouseButtonHeld: false, dragging: false, now: start + .seconds(1.6))
        #expect(first)
        #expect(!soon)
        #expect(later)
    }

    @Test(
        "Off, an entry with no pointer motion, a held button or a drag never taps",
        arguments: [
            (false, true, false, false), (true, false, false, false), (true, true, true, false), (true, true, false, true),
        ]
    )
    func silent(enabled: Bool, moved: Bool, held: Bool, dragging: Bool) {
        var gate = HoverHapticGate()
        let tapped = gate.shouldTap(enabled: enabled, pointerMoved: moved, mouseButtonHeld: held, dragging: dragging, now: start)
        #expect(!tapped)
    }

    @Test("A silent entry doesn't start the cooldown")
    func silentDoesntCount() {
        var gate = HoverHapticGate()
        _ = gate.shouldTap(enabled: true, pointerMoved: true, mouseButtonHeld: true, dragging: false, now: start)
        let tapped = gate.shouldTap(enabled: true, pointerMoved: true, mouseButtonHeld: false, dragging: false, now: start + .milliseconds(100))
        #expect(tapped)
    }
}

/// The haptic and the appearance through a real Island unit, with its windows placed far off
/// every display.
@MainActor
@Suite(.serialized, .onScreenPanels, .enabled(if: NSScreen.main != nil))
struct IslandFeelTests {
    private final class Box {
        var pointer = CGPoint(x: -1, y: -1)
        var taps = 0
        var held = false
        var now = ContinuousClock.now
    }

    private static let frame = CGRect(x: -40000, y: -40000, width: 1728, height: 1117)
    private static let notch = CGRect(x: frame.midX - 90, y: frame.maxY - 32, width: 180, height: 32)

    private func makeController(_ box: Box) -> IslandController {
        let metrics = NotchScreenMetrics(screenFrame: Self.frame, notch: Self.notch)
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let content = IslandContent(
            compactView: { _, _ in AnyView(Color.white) },
            bannerView: { _ in nil },
            pages: { [] },
            defaultPage: { nil },
            emptyTrayMessage: "Empty",
            accessibilityLabel: "Tray"
        )
        let controller = IslandController(
            content: content,
            traySettings: TrayMachine.Settings(opensOnHover: false),
            screens: { [IslandScreen(displayID: 1, screen: screen, metrics: metrics, barHeight: 38)] },
            visibility: { _ in .shown }
        )
        controller.pointerLocation = { box.pointer }
        controller.feel.performHaptic = { box.taps += 1 }
        controller.feel.mouseButtonHeld = { box.held }
        controller.feel.now = { box.now }
        controller.feel.hoverHaptics = true
        return controller
    }

    private var onNotch: CGPoint {
        CGPoint(x: Self.notch.midX, y: Self.notch.midY)
    }

    @Test("A pointer that moves onto the notch taps once; leaving and coming back within the cooldown doesn't")
    func realEntryTaps() async throws {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        box.pointer = onNotch
        unit.tracking.onPointerEvent?()
        unit.recheckPointer()
        await unit.pointerTask?.value
        #expect(box.taps == 1)
        box.pointer = CGPoint(x: -1, y: -1)
        unit.tracking.onPointerEvent?()
        unit.recheckPointer()
        await unit.pointerTask?.value
        box.now += .milliseconds(500)
        box.pointer = onNotch
        unit.tracking.onPointerEvent?()
        unit.recheckPointer()
        await unit.pointerTask?.value
        #expect(box.taps == 1, "Within the cooldown")
    }

    @Test("The Island coming to a resting pointer, with no pointer motion, never taps")
    func noMotionNoTap() async throws {
        let box = Box()
        let controller = makeController(box)
        box.pointer = CGPoint(x: Self.notch.midX, y: Self.notch.midY)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        // A recheck after the areas changed (an ear, a banner, a child window closing) carries
        // no pointer event.
        unit.recheckPointer()
        await unit.pointerTask?.value
        #expect(unit.pointerInside)
        #expect(box.taps == 0)
    }

    @Test("A programmatic open, and an entry with a mouse button held (a drag to the Shelf), never tap")
    func openAndHeldButtonNoTap() async throws {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        controller.openTray()
        #expect(box.taps == 0)
        controller.closeTray()
        box.held = true
        box.pointer = onNotch
        unit.tracking.onPointerEvent?()
        unit.recheckPointer()
        await unit.pointerTask?.value
        #expect(box.taps == 0)
    }

    @Test("Glass can cover the whole Island or just an open tray and respects the display options")
    func appearanceFollowsTheOptions() throws {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        #expect(unit.model.glassInset == nil, "Black is the default")
        controller.feel.appearance = .blackToGlass
        unit.model.state = .compact
        #expect(unit.model.glassInset == nil)
        unit.model.state = .expanded
        #expect(unit.model.glassInset == unit.model.barHeight)
        controller.feel.appearance = .glass
        for state in [IslandState.compact, .preview, .banner, .expanded] {
            unit.model.state = state
            #expect(unit.model.glassInset == 0)
        }
        controller.feel.displayOptions = IslandDisplayOptions(reduceTransparency: true, increaseContrast: false)
        #expect(unit.model.glassInset == nil)
        controller.feel.displayOptions = IslandDisplayOptions(reduceTransparency: false, increaseContrast: true)
        #expect(unit.model.glassInset == nil)
        controller.feel.displayOptions = IslandDisplayOptions(reduceTransparency: false, increaseContrast: false)
        #expect(unit.model.glassInset == 0)
        controller.feel.appearance = .black
        #expect(unit.model.glassInset == nil)
    }
}
