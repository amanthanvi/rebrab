//
//  IslandEarsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
import SwiftUI
import Testing
@testable import NotchIsland

/// S2: the reserved right ear, the left ear that follows the settled menu frame, and the
/// Floating Capsule. The windows are real but placed far off every display.
@MainActor
@Suite(.serialized, .onScreenPanels, .enabled(if: NSScreen.main != nil))
struct IslandEarsTests {
    private final class Box {
        var menus: CGRect?
        var rects: [CGRect] = []
        var rechecks = 0
        var surfaceChanges = 0
        var pointer = CGPoint(x: 0, y: 0)
        var screens: [IslandScreen] = []
    }

    private static let frame = CGRect(x: -40000, y: -40000, width: 1728, height: 1117)

    private static var metrics: NotchScreenMetrics {
        NotchScreenMetrics(screenFrame: frame, notch: CGRect(x: frame.midX - 90, y: frame.maxY - 32, width: 180, height: 32))
    }

    private static var screen: NSScreen {
        NSScreen.main ?? NSScreen.screens[0]
    }

    private static func notchScreen() -> IslandScreen {
        IslandScreen(displayID: 1, screen: screen, metrics: metrics, barHeight: 38)
    }

    /// Menus that end well left of the left ear, and menus that run under it, as Xcode's do.
    private static let shortMenus = CGRect(x: frame.minX, y: frame.maxY - 38, width: 300, height: 38)
    private static let longMenus = CGRect(x: frame.minX, y: frame.maxY - 38, width: 860, height: 38)

    private func makeController(_ box: Box) -> IslandController {
        let content = IslandContent(
            compactView: { _, _ in AnyView(Color.white) },
            bannerView: { _ in AnyView(Color.white) },
            pages: { [] },
            defaultPage: { nil },
            emptyTrayMessage: "Empty",
            accessibilityLabel: "Tray"
        )
        let controller = IslandController(
            content: content,
            traySettings: TrayMachine.Settings(),
            screens: { box.screens },
            visibility: { _ in .shown }
        )
        controller.applicationMenuFrame = { _ in box.menus }
        controller.onExcludedRectsChange = { box.rects = $0 }
        controller.onMenuFrameRecheck = { _ in box.rechecks += 1 }
        controller.onSurfacesChange = { box.surfaceChanges += 1 }
        controller.pointerLocation = { box.pointer }
        return controller
    }

    /// Lets the backstops' first read run: it runs just after the change that started them.
    private func settleRechecks(_ box: Box, until count: Int) async {
        for _ in 0 ..< 100 where box.rechecks < count {
            await Task.yield()
        }
    }

    private func placed(_ lanes: [(ActivityLane, String)], on surface: String = "notch-1") -> Arbitration {
        Arbitration(placements: lanes.map { Placement(activity: ActivityID(module: "test", key: $0.1), surface: surface, lane: $0.0) })
    }

    @Test("A capsule crowded out of the bar keeps its menu refresh and click backstops")
    func crowdedCapsuleKeepsMenuFrameBackstops() async {
        let box = Box()
        let controller = makeController(box)
        var waiting = [Self.screen]
        controller.waitingCapsuleScreens = { waiting }
        controller.start()
        defer { controller.stop() }
        #expect(controller.units.isEmpty)
        #expect(controller.leftEarRefreshTask != nil)
        #expect(!controller.leftEarClickMonitors.isEmpty)
        await settleRechecks(box, until: 1)
        #expect(box.rechecks == 1)
        controller.recheckLeftEars()
        #expect(box.rechecks == 2)

        waiting = []
        controller.refreshScreens()
        #expect(controller.leftEarRefreshTask == nil)
        #expect(controller.leftEarClickMonitors.isEmpty)
    }

    @Test("A waiting capsule pauses menu reads until its bar is shown again", arguments: [IslandVisibility.hidden, .pointerGated])
    func waitingCapsulePausesWhileBarIsHidden(hidden: IslandVisibility) async {
        let box = Box()
        let controller = makeController(box)
        var visibility = IslandVisibility.shown
        controller.visibility = { _ in visibility }
        controller.waitingCapsuleScreens = { [Self.screen] }
        controller.start()
        defer { controller.stop() }
        await settleRechecks(box, until: 1)
        #expect(box.rechecks == 1)

        visibility = hidden
        controller.recheckWaitingCapsuleMenus()
        #expect(box.rechecks == 1, "a click or an item change may arrive before the visibility update")
        controller.refreshVisibility()
        #expect(controller.leftEarRefreshTask == nil)
        #expect(controller.leftEarClickMonitors.isEmpty)

        visibility = .shown
        controller.refreshVisibility()
        #expect(controller.leftEarRefreshTask != nil)
        #expect(!controller.leftEarClickMonitors.isEmpty)
        await settleRechecks(box, until: 2)
        #expect(box.rechecks == 2)
    }

    @Test("The right ear is reserved, and excluded from reveals, while nothing is live")
    func rightEarReserved() {
        let box = Box()
        box.screens = [Self.notchScreen()]
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        let reserved = IslandGeometry.reservedRightEar(Self.metrics, earWidth: controller.earWidth)
        #expect(box.rects == [Self.metrics.notch, reserved])
        controller.earWidth = 50
        #expect(box.rects == [Self.metrics.notch, IslandGeometry.reservedRightEar(Self.metrics, earWidth: 50)])
    }

    @Test("The left ear is offered and drawn only while the settled menus leave room")
    func leftEarFollowsTheMenus() throws {
        let box = Box()
        box.screens = [Self.notchScreen()]
        box.menus = Self.longMenus
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        #expect(controller.surfaces == [.notch(id: "notch-1", leadingEarAvailable: false)], "Long menus: no left ear")
        let changesBefore = box.surfaceChanges
        box.menus = Self.shortMenus
        controller.earInputsDidChange()
        #expect(controller.surfaces == [.notch(id: "notch-1", leadingEarAvailable: true)])
        #expect(box.surfaceChanges == changesBefore + 1, "The arbiter hears the left ear now fits")
        controller.update(arbitration: placed([(.leading, "left"), (.trailing, "right")]))
        let unit = try #require(controller.unit(for: 1))
        let ears = IslandGeometry.compactFrame(Self.metrics, earWidth: controller.earWidth, showsLeftEar: true)
        #expect(unit.appliedBody == ears)
        #expect(unit.drawsLeftEar)
        #expect(controller.leftEarRefreshTask != nil, "The 60 s backstop runs while the left ear is drawn")
        // The menus grow under the ear: it goes at once, before the arbiter moves the activity.
        box.menus = Self.longMenus
        controller.earInputsDidChange()
        #expect(unit.appliedBody == IslandGeometry.compactFrame(Self.metrics, earWidth: controller.earWidth, showsLeftEar: false))
        #expect(!unit.drawsLeftEar)
        #expect(controller.leftEarRefreshTask == nil)
        #expect(box.surfaceChanges == changesBefore + 2)
    }

    @Test("An unknown menu frame never makes room for the left ear")
    func unknownMenusLeaveNoRoom() {
        let box = Box()
        box.screens = [Self.notchScreen()]
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        #expect(controller.surfaces == [.notch(id: "notch-1", leadingEarAvailable: false)])
    }

    @Test("The hovered ear owns its preview, including the move down into the preview")
    func hoverChoosesPreview() throws {
        let box = Box()
        box.screens = [Self.notchScreen()]
        box.menus = Self.shortMenus
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        controller.update(arbitration: placed([(.leading, "left"), (.trailing, "right")]))
        let unit = try #require(controller.unit(for: 1))
        let ear = try #require(unit.leftEarRect)
        box.pointer = CGPoint(x: ear.midX, y: ear.midY)
        unit.recheckPointer()
        controller.showPreview()
        #expect(controller.states[1] == .preview)
        #expect(unit.model.previewed?.key == "left")
        box.pointer = CGPoint(x: Self.metrics.notch.midX, y: ear.minY - 25)
        unit.recheckPointer()
        #expect(unit.model.previewed?.key == "left")
        box.pointer = CGPoint(x: Self.metrics.notch.maxX + 5, y: ear.midY)
        unit.recheckPointer()
        #expect(unit.model.previewed?.key == "right")
        box.pointer = CGPoint(x: ear.midX, y: ear.midY)
        unit.recheckPointer()
        controller.update(arbitration: placed([(.trailing, "other")]))
        #expect(unit.model.previewed?.key == "other")
    }

    @Test("Entering the drawn left ear asks for a fresh menu frame, once per entry")
    func leftEarEntryRereads() async throws {
        let box = Box()
        box.screens = [Self.notchScreen()]
        box.menus = Self.shortMenus
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        controller.update(arbitration: placed([(.leading, "left")]))
        let unit = try #require(controller.unit(for: 1))
        let ear = try #require(unit.leftEarRect)
        #expect(ear.maxX == Self.metrics.notch.minX)
        #expect(box.rechecks == 0, "The first read never runs inside the change that drew the ear")
        await settleRechecks(box, until: 1)
        #expect(box.rechecks == 1, "An ear that starts drawing re-reads the frame once, just after")
        box.rechecks = 0
        box.pointer = CGPoint(x: ear.midX, y: ear.midY)
        unit.recheckPointer()
        unit.recheckPointer()
        #expect(box.rechecks == 1)
        box.pointer = CGPoint(x: Self.metrics.notch.midX, y: Self.metrics.notch.midY)
        unit.recheckPointer()
        box.pointer = CGPoint(x: ear.midX, y: ear.midY)
        unit.recheckPointer()
        #expect(box.rechecks == 2)
        await unit.pointerTask?.value
    }

    @Test("A left ear that goes while the panel stays open counts its return as a new entry")
    func leftEarEntryResetsWhenTheEarGoes() async throws {
        let box = Box()
        box.screens = [Self.notchScreen()]
        box.menus = Self.shortMenus
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        // The right ear keeps the panel open while the left ear comes and goes.
        controller.update(arbitration: placed([(.leading, "left"), (.trailing, "right")]))
        let unit = try #require(controller.unit(for: 1))
        let ear = try #require(unit.leftEarRect)
        // The first draw's own re-read lands first, so it never counts below.
        await settleRechecks(box, until: 1)
        box.pointer = CGPoint(x: ear.midX, y: ear.midY)
        unit.recheckPointer()
        box.rechecks = 0
        // The menus grow under the ear: it goes, with the pointer still there.
        box.menus = Self.longMenus
        controller.earInputsDidChange()
        #expect(unit.leftEarRect == nil)
        #expect(unit.appliedState == .compact)
        // They shrink again: the ear returns under the resting pointer, a new entry.
        box.menus = Self.shortMenus
        controller.earInputsDidChange()
        await settleRechecks(box, until: 1)
        box.rechecks = 0
        unit.recheckPointer()
        #expect(box.rechecks == 1)
        await unit.pointerTask?.value
    }

    @Test("A drag leaving over the drawn left ear stays over the Island; leaving past it ends")
    func dragOverTheLeftEar() throws {
        let box = Box()
        box.screens = [Self.notchScreen()]
        box.menus = Self.shortMenus
        let controller = makeController(box)
        controller.acceptsDrops = { true }
        controller.start()
        defer { controller.stop() }
        controller.update(arbitration: placed([(.leading, "left")]))
        let unit = try #require(controller.unit(for: 1))
        #expect(unit.drag(.entered))
        let ear = try #require(unit.leftEarRect, "The open tray still draws the left ear beside the neck")
        box.pointer = CGPoint(x: ear.midX, y: ear.midY)
        _ = unit.drag(.exited)
        #expect(unit.machine.isDragging, "Over the left ear is over the Island")
        // Back in, then out past the ear's outer edge, in the bar: the drag ends.
        #expect(unit.drag(.entered))
        box.pointer = CGPoint(x: ear.minX - 4, y: ear.midY)
        _ = unit.drag(.exited)
        #expect(!unit.machine.isDragging)
    }

    @Test("An ordered-out capsule's pill isn't over the Island, for a drag or the pointer")
    func hiddenPillIsNotTheIsland() throws {
        let box = Box()
        let room: ClosedRange<CGFloat> = (Self.frame.minX + 400) ... (Self.frame.minX + 1100)
        let capsule = try #require(IslandScreen.capsule(displayID: 2, screen: Self.screen, room: room, barHeight: 24, screenFrame: Self.frame))
        box.screens = [capsule]
        var visibility = IslandVisibility.shown
        let controller = makeController(box)
        controller.visibility = { _ in visibility }
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 2))
        let pill = CGPoint(x: capsule.metrics.notch.midX, y: capsule.metrics.notch.midY)
        #expect(unit.isOverDrawnIsland(pill))
        #expect(unit.contains(pill))
        visibility = .hidden
        controller.refreshVisibility()
        #expect(!unit.isOverDrawnIsland(pill))
        #expect(!unit.contains(pill))
    }

    @Test("A capsule's pill is its tracking window: drawn, excluded from reveals, with no reserved ear")
    func capsulePill() throws {
        let box = Box()
        let room: ClosedRange<CGFloat> = (Self.frame.minX + 400) ... (Self.frame.minX + 1100)
        let capsule = try #require(IslandScreen.capsule(displayID: 2, screen: Self.screen, room: room, barHeight: 24, screenFrame: Self.frame))
        box.screens = [capsule]
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 2))
        #expect(controller.surfaces == [.capsule(id: "capsule-2")])
        #expect(unit.tracking.frame == capsule.metrics.notch)
        #expect(unit.tracking.drawsPill)
        #expect(box.rects == [capsule.metrics.notch], "The pill alone; a capsule reserves no ear")
        // A live activity grows the pill by an ear each side; still inside the bar.
        controller.update(arbitration: placed([(.center, "pill")], on: "capsule-2"))
        #expect(unit.appliedState == .compact)
        #expect(unit.appliedBody == IslandGeometry.capsuleCompact(pill: capsule.metrics.notch, room: room, earWidth: controller.earWidth))
        #expect(unit.appliedBody.maxY <= Self.frame.maxY)
        #expect(unit.model.shape.isPill)
        #expect(controller.visibleModules() == ["test"])
        #expect(controller.visibleModules(includingCompact: false).isEmpty)
    }

    @Test("The drawn right ear stops short of the first item; the reservation stays whole")
    func rightEarNarrowsBeforeAnItem() throws {
        let box = Box()
        box.screens = [Self.notchScreen()]
        let controller = makeController(box)
        controller.earWidth = 80
        controller.firstItemMinX = { _ in Self.metrics.notch.maxX + 30 }
        controller.start()
        defer { controller.stop() }
        controller.update(arbitration: placed([(.trailing, "right")]))
        let unit = try #require(controller.unit(for: 1))
        #expect(unit.appliedBody.maxX == Self.metrics.notch.maxX + 26)
        #expect(controller.visibleModules() == ["test"])
        #expect(controller.visibleModules(includingCompact: false).isEmpty)
        controller.firstItemMinX = { _ in Self.metrics.notch.maxX }
        controller.earInputsDidChange()
        #expect(unit.appliedBody.maxX == Self.metrics.notch.maxX)
        #expect(controller.visibleModules().isEmpty)
        #expect(controller.reservedRightEar(on: 1) == IslandGeometry.reservedRightEar(Self.metrics, earWidth: 80))
        // The items move into overflow: the ear widens to its reservation.
        controller.firstItemMinX = { _ in Self.metrics.notch.maxX + 200 }
        controller.earInputsDidChange()
        #expect(unit.appliedBody.maxX == Self.metrics.notch.maxX + 80)
        #expect(controller.visibleModules() == ["test"])
    }

    @Test("A capsule's pill is ordered out while the bar isn't shown, so it never sits over an app's content")
    func capsuleHidesWithTheBar() throws {
        let box = Box()
        let room: ClosedRange<CGFloat> = (Self.frame.minX + 400) ... (Self.frame.minX + 1100)
        let capsule = try #require(IslandScreen.capsule(displayID: 2, screen: Self.screen, room: room, barHeight: 24, screenFrame: Self.frame))
        box.screens = [capsule]
        var visibility = IslandVisibility.shown
        let controller = makeController(box)
        controller.visibility = { _ in visibility }
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 2))
        #expect(unit.tracking.isVisible)
        #expect(controller.leftEarRefreshTask != nil, "The capsule's menu-frame backstops run while it is up")
        #expect(box.rects == [capsule.metrics.notch])
        #expect(controller.followsItems)
        visibility = .hidden
        controller.refreshVisibility()
        #expect(!unit.tracking.isVisible)
        #expect(box.rects.isEmpty, "An ordered-out pill keeps nothing from reveals or the descender")
        #expect(!controller.followsItems, "A pill that isn't shown doesn't follow the items")
        visibility = .pointerGated
        controller.refreshVisibility()
        #expect(!unit.tracking.isVisible, "An auto-hidden bar shows no pill either")
        #expect(box.rects.isEmpty)
        visibility = .shown
        controller.refreshVisibility()
        #expect(unit.tracking.isVisible)
        #expect(box.rects == [capsule.metrics.notch])
    }

    @Test("A capsule tray opened on purpose leaves no monitors behind when its screen drops out")
    func droppedCapsuleRemovesMonitors() throws {
        let box = Box()
        let room: ClosedRange<CGFloat> = (Self.frame.minX + 400) ... (Self.frame.minX + 1100)
        let capsule = try #require(IslandScreen.capsule(displayID: 2, screen: Self.screen, room: room, barHeight: 24, screenFrame: Self.frame))
        box.screens = [capsule]
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        controller.openTray()
        #expect(controller.states[2] == .expanded)
        #expect(!controller.clickMonitors.isEmpty)
        #expect(!controller.escapeMonitors.isEmpty)
        // A hidden section shows, or longer menus leave no room: the capsule's screen drops out.
        box.screens = []
        controller.refreshScreens()
        #expect(controller.clickMonitors.isEmpty)
        #expect(controller.escapeMonitors.isEmpty)
        #expect(controller.leftEarRefreshTask == nil)
    }

    @Test("A display that changes between notch and capsule redraws its tracking window to match")
    func displayChangesKind() throws {
        let box = Box()
        box.screens = [Self.notchScreen()]
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        #expect(!unit.tracking.drawsPill)
        let room: ClosedRange<CGFloat> = (Self.frame.minX + 400) ... (Self.frame.minX + 1100)
        var capsule = try #require(IslandScreen.capsule(displayID: 1, screen: Self.screen, room: room, barHeight: 24, screenFrame: Self.frame))
        capsule.displayID = 1
        box.screens = [capsule]
        controller.refreshScreens()
        #expect(unit.tracking.drawsPill)
        #expect(unit.tracking.isVisible)
        box.screens = [Self.notchScreen()]
        controller.refreshScreens()
        #expect(!unit.tracking.drawsPill)
        #expect(unit.tracking.isVisible)
    }

    @Test("A room narrower than the pill gives no capsule, so nothing is drawn")
    func narrowRoomDrawsNothing() {
        let room: ClosedRange<CGFloat> = 400 ... 440
        #expect(IslandScreen.capsule(displayID: 2, screen: Self.screen, room: room, barHeight: 24, screenFrame: Self.frame) == nil)
        #expect(IslandScreen.capsule(displayID: 2, screen: Self.screen, room: nil, barHeight: 24, screenFrame: Self.frame) == nil)
    }

    @Test("Ordering a capsule out, as when a hidden section shows, closes its windows and its exclusion")
    func capsuleOrderedOut() throws {
        let box = Box()
        let room: ClosedRange<CGFloat> = (Self.frame.minX + 400) ... (Self.frame.minX + 1100)
        let capsule = try #require(IslandScreen.capsule(displayID: 2, screen: Self.screen, room: room, barHeight: 24, screenFrame: Self.frame))
        box.screens = [capsule]
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        let tracking = try #require(controller.unit(for: 2)?.tracking)
        box.screens = []
        controller.refreshScreens()
        #expect(controller.unit(for: 2) == nil)
        #expect(!tracking.isVisible)
        #expect(box.rects.isEmpty)
        #expect(controller.surfaces.isEmpty)
    }

    @Test("A refresh asked for while a new Island is set up runs after it, and no removed Island draws")
    func reentrantRefreshLeavesNoPanel() throws {
        let box = Box()
        box.screens = [Self.notchScreen()]
        let controller = makeController(box)
        var created: IslandUnit?
        var reentered = false
        var shows = 0
        controller.onPanelWillShow = { _, _ in shows += 1 }
        controller.visibility = { [unowned controller] _ in
            // A callback during the new unit's setup drops its screen and refreshes, as a menu
            // frame change or a visibility recheck can.
            if !reentered {
                reentered = true
                created = controller.unit(for: 1)
                box.screens = []
                controller.refreshScreens()
            }
            return .shown
        }
        controller.update(arbitration: placed([(.trailing, "right")]))
        controller.start()
        defer { controller.stop() }
        #expect(reentered)
        #expect(controller.unit(for: 1) == nil, "The asked-for pass ran and removed the Island")
        let removed = try #require(created)
        #expect(removed.panel == nil, "A removed Island keeps no panel")
        #expect(shows == 0, "Nor did it show one, so no first-show marker was spent on it")
        #expect(!removed.tracking.isVisible)
        #expect(box.rects.isEmpty)
    }

    @Test("A capsule tray open when the bar starts auto-hiding stops its pill, its backstops and item following")
    func openCapsuleTrayGoesPointerGated() throws {
        let box = Box()
        let room: ClosedRange<CGFloat> = (Self.frame.minX + 400) ... (Self.frame.minX + 1100)
        let capsule = try #require(IslandScreen.capsule(displayID: 2, screen: Self.screen, room: room, barHeight: 24, screenFrame: Self.frame))
        box.screens = [capsule]
        var visibility = IslandVisibility.shown
        let controller = makeController(box)
        controller.visibility = { _ in visibility }
        controller.start()
        defer { controller.stop() }
        controller.openTray()
        let unit = try #require(controller.unit(for: 2))
        #expect(unit.appliedState == .expanded)
        #expect(controller.followsItems)
        #expect(controller.leftEarRefreshTask != nil)
        visibility = .pointerGated
        controller.refreshVisibility()
        #expect(unit.appliedState == .expanded, "The open tray stays while the pointer is in it")
        #expect(!unit.tracking.isVisible)
        #expect(!box.rects.contains(capsule.metrics.notch), "The ordered-out pill leaves the exclusion")
        #expect(!controller.followsItems)
        #expect(controller.leftEarRefreshTask == nil)
    }

    @Test("Stopping during a refresh of two screens leaves no Island, monitor or task behind")
    func stopDuringRefreshLeavesNothing() throws {
        let box = Box()
        let second = IslandScreen(
            displayID: 2,
            screen: Self.screen,
            metrics: NotchScreenMetrics(
                screenFrame: Self.frame.offsetBy(dx: 3000, dy: 0),
                notch: Self.metrics.notch.offsetBy(dx: 3000, dy: 0)
            ),
            barHeight: 38
        )
        box.screens = [Self.notchScreen(), second]
        box.menus = Self.shortMenus
        let controller = makeController(box)
        var stopped = false
        controller.visibility = { [unowned controller] _ in
            if !stopped {
                stopped = true
                controller.stop()
            }
            return .shown
        }
        controller.update(arbitration: placed([(.leading, "left")]))
        controller.start()
        #expect(stopped)
        #expect(!controller.isRunning)
        #expect(controller.unit(for: 1) == nil)
        #expect(controller.unit(for: 2) == nil, "Nothing is made after stop()")
        #expect(controller.leftEarRefreshTask == nil)
        #expect(controller.clickMonitors.isEmpty)
        #expect(controller.escapeMonitors.isEmpty)
        #expect(controller.localMonitor == nil, "start() installs nothing once a refresh stopped it")
        #expect(box.rects.isEmpty)
    }

    @Test("Backstops stopped and started again in one turn read the menu frame once")
    func backstopsRestartedReadOnce() async throws {
        let box = Box()
        box.screens = [Self.notchScreen()]
        box.menus = Self.shortMenus
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        // In one turn the ear starts drawing, goes and comes back: the first backstops are
        // cancelled before their first read could run, so only the second ones read.
        controller.update(arbitration: placed([(.leading, "left"), (.trailing, "right")]))
        box.menus = Self.longMenus
        controller.earInputsDidChange()
        box.menus = Self.shortMenus
        controller.earInputsDidChange()
        await settleRechecks(box, until: 2)
        #expect(box.rechecks == 1)
    }

    @Test("A re-read that takes the left ear away at once leaves no entry behind; its return counts as a new one")
    func earDroppedByItsOwnReread() async throws {
        let box = Box()
        box.screens = [Self.notchScreen()]
        box.menus = Self.shortMenus
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        controller.update(arbitration: placed([(.leading, "left"), (.trailing, "right")]))
        let unit = try #require(controller.unit(for: 1))
        await settleRechecks(box, until: 1)
        let ear = try #require(unit.leftEarRect)
        // The ear's re-read finds the menus grown, synchronously: the ear goes inside the call.
        controller.onMenuFrameRecheck = { [unowned controller] _ in
            box.rechecks += 1
            box.menus = Self.longMenus
            controller.earInputsDidChange()
        }
        box.rechecks = 0
        box.pointer = CGPoint(x: ear.midX, y: ear.midY)
        unit.recheckPointer()
        #expect(box.rechecks == 1)
        #expect(unit.leftEarRect == nil)
        #expect(!unit.pointerInLeftEar, "The entry went with the ear")
        // The menus shrink; the ear comes back under the resting pointer: a new entry re-reads.
        controller.onMenuFrameRecheck = { _ in box.rechecks += 1 }
        box.menus = Self.shortMenus
        controller.earInputsDidChange()
        await settleRechecks(box, until: 2)
        box.rechecks = 0
        unit.recheckPointer()
        #expect(box.rechecks == 1)
        await unit.pointerTask?.value
    }
}
