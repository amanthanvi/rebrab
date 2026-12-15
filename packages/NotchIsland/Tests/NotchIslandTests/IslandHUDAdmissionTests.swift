//
//  IslandHUDAdmissionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
import SwiftUI
import Testing
@testable import NotchIsland

/// The Island's half of a HUD's admission (S10 plan §4), read from each source each time, with
/// its windows placed far off every display.
@MainActor
@Suite(.serialized, .onScreenPanels, .enabled(if: NSScreen.main != nil))
struct IslandHUDAdmissionTests {
    private final class Box {
        var screens: [IslandScreen] = []
        var visibility = IslandVisibility.shown
        var blocked = false
    }

    private static let frame = CGRect(x: -40000, y: -40000, width: 1728, height: 1117)

    private static var screen: NSScreen {
        NSScreen.main ?? NSScreen.screens[0]
    }

    private static func notched(_ id: CGDirectDisplayID) -> IslandScreen {
        let frame = Self.frame.offsetBy(dx: CGFloat(id) * 2000, dy: 0)
        let metrics = NotchScreenMetrics(screenFrame: frame, notch: CGRect(x: frame.midX - 90, y: frame.maxY - 32, width: 180, height: 32))
        return IslandScreen(displayID: id, screen: Self.screen, metrics: metrics, barHeight: 38)
    }

    private func makeController(_ box: Box, hoverDelay: TimeInterval = 0.3) -> IslandController {
        let content = IslandContent(
            compactView: { _, _ in nil },
            bannerView: { _ in nil },
            pages: { [] },
            defaultPage: { nil },
            emptyTrayMessage: "Empty",
            accessibilityLabel: "Tray"
        )
        let controller = IslandController(
            content: content,
            traySettings: TrayMachine.Settings(hoverDelay: hoverDelay),
            screens: { box.screens },
            visibility: { _ in box.visibility }
        )
        controller.pointerLocation = { CGPoint(x: -1, y: -1) }
        controller.isOpeningBlocked = { box.blocked }
        return controller
    }

    @Test("No target, or a display with no Island, has no target; the target's Island admits on its own Surface")
    func targetAndSurface() {
        let box = Box()
        box.screens = [Self.notched(1), Self.notched(2)]
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        #expect(controller.hudAdmission(on: nil) == .refused(.noTarget))
        #expect(controller.hudAdmission(on: 9) == .refused(.noTarget))
        #expect(controller.hudAdmission(on: 2) == .admitted(surface: "notch-2", generation: controller.hudGeneration))
        #expect(controller.hudAdmission(on: 2).surface == "notch-2", "Not the Surface whose ID sorts first")
    }

    @Test("The bar's visibility is read at the question, not from what the Island last drew")
    func visibilityReadFresh() {
        let box = Box()
        box.screens = [Self.notched(1)]
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        // Full screen, then an auto-hidden bar, with no signal to the Island in between.
        box.visibility = .hidden
        #expect(controller.hudAdmission(on: 1) == .refused(.notShown))
        box.visibility = .pointerGated
        #expect(controller.hudAdmission(on: 1) == .refused(.notShown))
        box.visibility = .shown
        #expect(controller.hudAdmission(on: 1).surface == "notch-1")
    }

    @Test("Visibility is unknown until the last recheck has read the bar")
    func unknownDuringRechecks() async {
        let box = Box()
        box.screens = [Self.notched(1)]
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        controller.scheduleVisibilityRechecks()
        #expect(controller.hudAdmission(on: 1) == .unknown)
        await controller.recheckTask?.value
        #expect(controller.hudAdmission(on: 1).surface == "notch-1")
    }

    @Test("An open tray, a tray still opening, and anything holding the tray shut refuse")
    func trayAndBlocks() throws {
        let box = Box()
        box.screens = [Self.notched(1)]
        let controller = makeController(box, hoverDelay: 5)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        unit.handle(.pointerEntered)
        #expect(unit.machine.phase != .closed && !unit.machine.isOpen, "Opening, after the hover delay")
        #expect(controller.hudAdmission(on: 1) == .refused(.trayOpen))
        unit.handle(.forceClose)
        controller.openTray()
        #expect(controller.hudAdmission(on: 1) == .refused(.trayOpen))
        controller.closeTray()
        #expect(controller.hudAdmission(on: 1).surface == "notch-1")
        box.blocked = true
        #expect(controller.hudAdmission(on: 1) == .refused(.blocked))
    }

    @Test("The generation moves whenever the Surfaces do, so an admission from before is told apart")
    func generationFollowsSurfaces() {
        let box = Box()
        box.screens = [Self.notched(1)]
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        let before = controller.hudAdmission(on: 1)
        box.screens = [Self.notched(1), Self.notched(2)]
        controller.refreshScreens()
        let after = controller.hudAdmission(on: 1)
        #expect(before.surface == after.surface)
        #expect(before != after, "Same Surface, newer generation")
    }

    @Test("A Floating Capsule admits on its own Surface")
    func capsule() throws {
        let box = Box()
        let room: ClosedRange<CGFloat> = (Self.frame.minX + 400) ... (Self.frame.minX + 1100)
        box.screens = [try #require(IslandScreen.capsule(displayID: 3, screen: Self.screen, room: room, barHeight: 24, screenFrame: Self.frame))]
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        #expect(controller.hudAdmission(on: 3).surface == "capsule-3")
        box.visibility = .pointerGated
        #expect(controller.hudAdmission(on: 3) == .refused(.notShown))
    }
}
