//
//  IslandControllerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
@testable import NotchIsland
import SwiftUI
import Testing

/// Holds every transition step until the test lets it go; a cancelled step returns at once,
/// as Task.sleep does.
@MainActor
private final class TransitionGate {
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Never>)] = []
    private var arrivals: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    /// Returns once `count` steps are waiting.
    func waiting(_ count: Int) async {
        guard waiters.count < count else { return }
        await withCheckedContinuation { arrivals.append((count, $0)) }
    }

    func wait() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume()
                } else {
                    waiters.append((id, continuation))
                    let ready = arrivals.filter { $0.count <= waiters.count }
                    arrivals.removeAll { $0.count <= waiters.count }
                    ready.forEach { $0.continuation.resume() }
                }
            }
        } onCancel: {
            Task { @MainActor in self.resume(id) }
        }
    }

    /// Lets every pending step go.
    func step() {
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.continuation.resume() }
    }

    private func resume(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume()
    }
}

/// A nonactivating panel that may become key, to ask the host whether it lets one.
private final class KeyProbePanel: NSPanel {
    override var canBecomeKey: Bool {
        true
    }
}

/// Whether this test host makes a nonactivating panel key on request. A CI host without a
/// window session may not; the tests that need a key panel skip there instead of failing.
@MainActor
private func hostMakesPanelsKey() -> Bool {
    let panel = KeyProbePanel(
        contentRect: CGRect(x: -40000, y: -40000, width: 10, height: 10),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
    )
    panel.isReleasedWhenClosed = false
    defer {
        panel.orderOut(nil)
        panel.close()
    }
    panel.orderFrontRegardless()
    panel.makeKey()
    return panel.canBecomeKey && panel.isKeyWindow
}

/// Drives the controller with a made-up notch placed off screen; the windows it makes are real
/// but never draw where anyone can see them. Skipped where there is no screen.
@MainActor
@Suite(.serialized, .onScreenPanels, .enabled(if: NSScreen.main != nil))
struct IslandControllerTests {
    private final class Box {
        var visibility = IslandVisibility.shown
        var rects: [CGRect] = []
        /// Where the tests put the pointer: far from the Island unless a test moves it.
        var pointer = CGPoint(x: 0, y: 0)
    }

    /// The notch's middle, where a resting pointer is inside the Island.
    private static var onNotch: CGPoint {
        CGPoint(x: metrics().notch.midX, y: metrics().notch.midY)
    }

    /// Moves the test pointer and lets the unit settle on it, as an entry or exit would.
    private func move(_ box: Box, to point: CGPoint, _ unit: IslandUnit) async {
        box.pointer = point
        unit.recheckPointer()
        await unit.pointerTask?.value
    }

    /// Far off every display, so the windows the tests make never draw over the real notch.
    private static func metrics() -> NotchScreenMetrics {
        let frame = CGRect(x: -40000, y: -40000, width: 1728, height: 1117)
        return NotchScreenMetrics(
            screenFrame: frame,
            notch: CGRect(x: frame.midX - 90, y: frame.maxY - 32, width: 180, height: 32)
        )
    }

    private func makeController(_ box: Box) -> IslandController {
        let screen = NSScreen.main ?? NSScreen.screens[0]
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
            screens: { [IslandScreen(displayID: 1, screen: screen, metrics: Self.metrics(), barHeight: 38)] },
            visibility: { _ in box.visibility }
        )
        controller.onExcludedRectsChange = { box.rects = $0 }
        controller.pointerLocation = { box.pointer }
        return controller
    }

    /// Waits for the unit's running transition, instead of a wall-clock guess at its length.
    private func settle(_ unit: IslandUnit) async {
        while let task = unit.transitionTask {
            await task.value
            if unit.transitionTask == task { break }
        }
    }

    /// The open neck's piece of the reveal exclusion: the neck through the whole 38 pt bar.
    private static func neckPiece(_ neck: CGRect) -> CGRect {
        CGRect(x: neck.minX, y: metrics().screenFrame.maxY - 38, width: neck.width, height: 38)
    }

    /// The right ear's reserved rect at the default ear width, excluded whether or not it draws.
    private static var reserved: CGRect {
        IslandGeometry.reservedRightEar(metrics(), earWidth: IslandMetrics.defaultEarWidth)
    }

    private static func below(_ body: CGRect) -> CGRect {
        CGRect(x: body.minX, y: body.minY, width: body.width, height: body.height - 38)
    }

    private func demo(_ lane: ActivityLane) -> Arbitration {
        Arbitration(placements: [Placement(activity: ActivityID(module: "test", key: "demo"), surface: "notch-1", lane: lane)])
    }

    @MainActor private final class Count {
        var closes = 0
    }

    @Test("Stopping closes each unit's tracking window, as it does its panel (#326)")
    func stopClosesTracking() throws {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        let tracking = try #require(controller.unit(for: 1)?.tracking)
        #expect(tracking.isVisible)
        let count = Count()
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: tracking, queue: nil) { _ in
            MainActor.assumeIsolated { count.closes += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        controller.stop()
        #expect(count.closes == 1, "closed, not only ordered out")
        #expect(!tracking.isVisible)
    }

    @Test("Idle, only the notch rect is tracked and excluded from reveals")
    func idleIsCollapsed() {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        #expect(controller.states[1] == .collapsed)
        #expect(box.rects == [Self.metrics().notch, Self.reserved])
        #expect(controller.surfaces.map(\.id) == ["notch-1"])
    }

    @Test("A preview shows below the notch for a live activity, and nothing shows with none")
    func previewState() throws {
        let box = Box()
        let controller = makeController(box)
        controller.traySettings = TrayMachine.Settings(previewsOnHover: true)
        controller.start()
        defer { controller.stop() }
        controller.showPreview()
        #expect(controller.states[1] == .collapsed, "nothing live to preview")

        controller.update(arbitration: demo(.trailing))
        controller.showPreview()
        #expect(controller.states[1] == .preview)
        let unit = try #require(controller.unit(for: 1))
        #expect(unit.model.previewed == ActivityID(module: "test", key: "demo"))
        #expect(unit.drawnModules(for: .preview) == ["test"], "a crash drawing it strikes its module")
        #expect(!unit.wantsKeyboard, "a preview never takes the keyboard")

        controller.update(arbitration: .empty)
        #expect(controller.states[1] != .preview, "its activity ended")
    }

    @Test("A preview leaves the menu bar beside the live ear clickable", arguments: [false, true])
    func previewAvoidsMenuBar(capsule: Bool) async throws {
        let box = Box()
        let controller = makeController(box)
        controller.traySettings = TrayMachine.Settings(opensOnHover: false, previewsOnHover: true)
        if capsule {
            let frame = Self.metrics().screenFrame
            let screen = try #require(IslandScreen.capsule(
                displayID: 1, screen: NSScreen.main ?? NSScreen.screens[0],
                room: (frame.midX - 180) ... (frame.midX + 180), barHeight: 38, screenFrame: frame
            ))
            controller.screens = { [screen] }
        }
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        let placement = Placement(
            activity: ActivityID(module: "test", key: "demo"),
            surface: unit.screen.surfaceID, lane: capsule ? .center : .trailing
        )
        controller.update(arbitration: Arbitration(placements: [placement]))
        controller.showPreview()
        await settle(unit)
        try #require(unit.appliedState == .preview)
        let panel = try #require(unit.panel)
        let body = unit.model.bodyFrame
        let point = CGPoint(x: body.minX + 22, y: unit.screen.metrics.screenFrame.maxY - 12)
        #expect(!unit.earsFrame.contains(point))
        #expect(!unit.contains(point))
        #expect(!panel.hostingView.bodyContains(panel.convertPoint(fromScreen: point), slack: 0))
        #expect(!box.rects.contains { $0.contains(point) })
        #expect(unit.contains(CGPoint(x: body.midX, y: body.minY + 22)))
    }

    @Test("An activity the content says can't be previewed, such as the tour's ear, never shows a preview")
    func unpreviewableActivityShowsNoPreview() {
        let box = Box()
        let controller = makeController(box)
        controller.content.previewable = { $0.module != "test" }
        controller.traySettings = TrayMachine.Settings(previewsOnHover: true)
        controller.start()
        defer { controller.stop() }
        controller.update(arbitration: demo(.trailing))
        controller.showPreview()
        #expect(controller.states[1] == .compact, "drawn in its ear, but not previewed")
    }

    @Test("A live activity draws the compact Island; its body leaves the reveal zone at once and returns only after the retract")
    func compactExcludesTheEar() async throws {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        controller.update(arbitration: demo(.trailing))
        #expect(controller.states[1] == .compact)
        let ear = IslandGeometry.compactFrame(Self.metrics(), earWidth: controller.earWidth, showsLeftEar: false)
        #expect(box.rects == [Self.metrics().notch, Self.reserved, ear])
        controller.update(arbitration: .empty)
        #expect(controller.states[1] == .collapsed)
        #expect(box.rects == [Self.metrics().notch, Self.reserved, ear], "The shrinking body still keeps reveals away")
        let unit = try #require(controller.unit(for: 1))
        await settle(unit)
        #expect(box.rects == [Self.metrics().notch, Self.reserved])
        #expect(unit.panel == nil, "Once the retract settles, the panel is closed and released")
    }

    @Test("While Quick Search or the Bar shows, nothing opens; a shown tray still closes")
    func openingBlocked() {
        let box = Box()
        let controller = makeController(box)
        controller.traySettings = TrayMachine.Settings(autoHideDelay: 5)
        controller.start()
        defer { controller.stop() }
        controller.isOpeningBlocked = { true }
        controller.openTray()
        #expect(controller.states[1] == .collapsed)
        controller.isOpeningBlocked = { false }
        controller.openTray()
        #expect(controller.states[1] == .expanded)
        controller.isOpeningBlocked = { true }
        controller.toggleTray()
        #expect(controller.states[1] == .collapsed)
    }

    @Test("A shortcut's toggle with a hold opens briefly; without one, until closed")
    func toggleWithAHold() {
        let box = Box()
        let controller = makeController(box)
        controller.traySettings = TrayMachine.Settings(autoHideDelay: 5)
        controller.start()
        defer { controller.stop() }
        controller.toggleTray(holdFor: 5)
        #expect(controller.states[1] == .expanded)
        #expect(controller.units[1]?.machine.deadline != nil, "it closes after the hold")
        controller.toggleTray(holdFor: 5)
        #expect(controller.states[1] == .collapsed)
        controller.toggleTray()
        #expect(controller.states[1] == .expanded)
        #expect(controller.units[1]?.machine.deadline == nil)
    }

    @Test("Closing on another screen leaves this screen's tray open")
    func closeIsPerScreen() {
        let box = Box()
        let controller = makeController(box)
        controller.traySettings = TrayMachine.Settings(autoHideDelay: 5)
        controller.start()
        defer { controller.stop() }
        controller.openTray()
        let elsewhere = NSScreen.screens.first { $0 != NSScreen.main }
        if let elsewhere {
            controller.closeTray(on: elsewhere)
            #expect(controller.states[1] == .expanded)
        }
        controller.closeTray(on: NSScreen.main)
        #expect(controller.states[1] == .collapsed)
    }

    @Test("Open with nothing live, the neck is the notch alone; reveals and hover skip the bar beside it")
    func openBodyHasANeck() async throws {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        controller.openTray()
        let unit = try #require(controller.unit(for: 1))
        await settle(unit)
        let notch = Self.metrics().notch
        let body = unit.model.bodyFrame
        let path = unit.model.shape.path(in: CGRect(origin: .zero, size: body.size))
        // Points in the bar's band: beside the notch they belong to the menu bar, inside to the Island.
        #expect(!path.contains(CGPoint(x: notch.maxX - body.minX + 20, y: 10)))
        #expect(!path.contains(CGPoint(x: notch.minX - body.minX - 20, y: 10)))
        #expect(path.contains(CGPoint(x: notch.midX - body.minX, y: 10)))
        #expect(path.contains(CGPoint(x: 30, y: body.height - 30)))
        let below = Self.below(body)
        let neck = Self.neckPiece(notch)
        #expect(box.rects == [notch, Self.reserved, neck, below], "The tracking window, the reserved ear, the neck through the bar and the body below it")
        let panel = try #require(unit.panel)
        let hover = panel.hostingView.islandAreas.map { panel.hostingView.convert($0.rect, to: nil) }
        let origin = panel.frame.origin
        #expect(hover == [neck, below].map { $0.offsetBy(dx: -origin.x, dy: -origin.y) })
    }

    @Test("Open with the trailing lane live, the neck takes the right ear too")
    func neckWithTrailingEar() async throws {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        controller.update(arbitration: demo(.trailing))
        controller.openTray()
        let unit = try #require(controller.unit(for: 1))
        await settle(unit)
        let ears = IslandGeometry.compactFrame(Self.metrics(), earWidth: controller.earWidth, showsLeftEar: false)
        #expect(unit.appliedNeck == ears)
        #expect(box.rects.dropFirst(2).first == Self.neckPiece(ears))
    }

    @Test("A lane ending while the tray is open narrows the neck back to the notch")
    func neckFollowsTheLanes() async throws {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        controller.update(arbitration: demo(.trailing))
        controller.openTray()
        let unit = try #require(controller.unit(for: 1))
        await settle(unit)
        controller.update(arbitration: .empty)
        await settle(unit)
        let notch = Self.metrics().notch
        #expect(unit.appliedNeck == notch)
        #expect(controller.states[1] == .expanded)
        #expect(box.rects == [notch, Self.reserved, Self.neckPiece(notch), Self.below(unit.model.bodyFrame)])
    }

    @Test("Crossing from the neck to the body below reports inside in either event order, and leaving reports outside")
    func hoverFromGeometry() async throws {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        controller.openTray()
        let unit = try #require(controller.unit(for: 1))
        await settle(unit)
        let panel = try #require(unit.panel)
        let host = panel.hostingView
        var reports: [Bool] = []
        host.onPointer = { reports.append($0) }
        let origin = panel.frame.origin
        let notch = Self.metrics().notch
        let body = unit.model.bodyFrame
        func window(_ point: CGPoint) -> CGPoint {
            CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        }
        let inNeck = window(CGPoint(x: notch.midX, y: notch.midY))
        let inBelow = window(CGPoint(x: notch.midX, y: body.minY + 40))
        let outside = window(CGPoint(x: notch.maxX + 30, y: notch.midY))
        // Neck to below: the neck's exit first, then the body's entry, both where the pointer now is.
        host.reportPointer(at: inBelow)
        host.reportPointer(at: inBelow)
        #expect(reports == [true, true])
        // Below to neck: the neck's entry first, then the body's exit.
        reports.removeAll()
        host.reportPointer(at: inNeck)
        host.reportPointer(at: inNeck)
        #expect(reports == [true, true])
        reports.removeAll()
        host.reportPointer(at: outside)
        #expect(reports == [false], "Beside the neck, in the bar, is outside")
        #expect(host.hoverContains(window(CGPoint(x: notch.midX, y: notch.maxY))), "The screen's top row counts")
    }

    @Test("Hit testing takes the tray's lower left and gives the bar beside the neck to what's below")
    func hitTestUsesTheBody() async throws {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        controller.openTray()
        let unit = try #require(controller.unit(for: 1))
        await settle(unit)
        let panel = try #require(unit.panel)
        let host = panel.hostingView
        let superview = try #require(host.superview)
        // In window coordinates, origin bottom left; hitTest takes the superview's.
        let size = panel.frame.size
        let lowerLeft = superview.convert(CGPoint(x: 30, y: 30), from: nil)
        let notch = Self.metrics().notch
        let besideNeck = superview.convert(CGPoint(x: notch.maxX - panel.frame.minX + 20, y: size.height - 10), from: nil)
        let inNeck = superview.convert(CGPoint(x: notch.midX - panel.frame.minX, y: size.height - 10), from: nil)
        #expect(host.hitTest(lowerLeft) != nil)
        #expect(host.hitTest(besideNeck) == nil)
        #expect(host.hitTest(inNeck) != nil)
    }

    @Test("Refreshing hover replaces only the Island's own tracking areas")
    func keepsHostingTrackingAreas() async throws {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        controller.openTray()
        let unit = try #require(controller.unit(for: 1))
        await settle(unit)
        let host = try #require(unit.panel?.hostingView)
        let foreign = NSTrackingArea(rect: host.bounds, options: [.mouseMoved, .activeAlways], owner: host)
        host.addTrackingArea(foreign)
        unit.panel?.refreshHover()
        unit.panel?.refreshHover()
        #expect(host.trackingAreas.contains { $0 === foreign })
        #expect(host.islandAreas.count == 2)
        #expect(host.trackingAreas.filter { area in host.islandAreas.contains { $0 === area } }.count == 2)
    }

    @Test("A tray opened by a click under a still pointer stays open when the panel's arrival reads as an exit")
    func panelArrivalIsNotAnExit() async throws {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        // The pointer rests on the notch and clicks it; the tracking window reports the entry.
        await move(box, to: Self.onNotch, unit)
        controller.unit(for: 1)?.handle(.clicked)
        await settle(unit)
        #expect(controller.states[1] == .expanded)
        // The panel orders in over the still pointer: the tracking window reports an exit and the
        // panel's areas report no entry. The pointer is still on the Island, so nothing leaves.
        unit.tracking.onPointer?(false)
        await unit.pointerTask?.value
        #expect(unit.pointerInside)
        #expect(unit.machine.deadline == nil, "No auto-hide was started")
        #expect(controller.states[1] == .expanded)
        // A real exit leaves a tray a click opened (#64); once the pointer has come back, its
        // leaving closes it.
        await move(box, to: .zero, unit)
        #expect(unit.machine.deadline == nil)
        #expect(controller.states[1] == .expanded)
        await move(box, to: Self.onNotch, unit)
        await move(box, to: .zero, unit)
        #expect(unit.machine.deadline != nil)
    }

    @Test("A pointer move that changes nothing schedules nothing")
    func pointerMovesCoalesce() throws {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        unit.recheckPointer()
        #expect(unit.pointerTask == nil)
    }

    @Test("A gone bar hides the Island; an auto-hidden one hides it until the pointer comes")
    func visibilityHides() {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        controller.update(arbitration: demo(.trailing))
        box.visibility = .hidden
        controller.refreshVisibility()
        #expect(controller.states[1] == .hidden)
        box.visibility = .pointerGated
        controller.refreshVisibility()
        #expect(controller.states[1] == .hidden)
        box.visibility = .shown
        controller.refreshVisibility()
        #expect(controller.states[1] == .compact)
    }

    @Test("A requested open stays open with no pointer, until a click elsewhere or a close")
    func openAndClose() async throws {
        let box = Box()
        let controller = makeController(box)
        controller.traySettings = TrayMachine.Settings(autoHideDelay: 0)
        controller.start()
        defer { controller.stop() }
        controller.openTray()
        let unit = try #require(controller.unit(for: 1))
        await settle(unit)
        #expect(controller.states[1] == .expanded, "No pointer came, so none left")
        #expect(unit.isDeliberatelyOpen)
        controller.closeDeliberateTrays(awayFrom: CGPoint(x: Self.metrics().notch.midX, y: Self.metrics().notch.midY))
        #expect(controller.states[1] == .expanded, "A click on the notch is the Island's own")
        let body = unit.model.bodyFrame
        controller.closeDeliberateTrays(awayFrom: CGPoint(x: body.minX + 30, y: body.minY + 30))
        #expect(controller.states[1] == .expanded, "A click on the tray is the tray's own")
        controller.closeDeliberateTrays(awayFrom: CGPoint(x: body.maxX + 200, y: body.minY))
        #expect(controller.states[1] == .collapsed)
        controller.openTray()
        #expect(controller.states[1] == .expanded)
        controller.closeTray()
        #expect(controller.states[1] == .collapsed)
    }

    @Test("The accessibility press opens and closes even with click-to-open off, and says whether it acted")
    func accessibilityPress() throws {
        let box = Box()
        let controller = makeController(box)
        controller.traySettings = TrayMachine.Settings(opensOnHover: false, opensOnClick: false)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        #expect(unit.tracking.contentView?.accessibilityPerformPress() == true)
        #expect(controller.states[1] == .expanded)
        #expect(unit.tracking.contentView?.accessibilityPerformPress() == true)
        #expect(controller.states[1] == .collapsed)
        box.visibility = .hidden
        #expect(unit.tracking.contentView?.accessibilityPerformPress() == false, "A hidden Island does nothing")
        box.visibility = .shown
        controller.isOpeningBlocked = { true }
        #expect(unit.press() == false)
    }

    @Test("Under an auto-hiding bar, the pointer leaving the Island schedules no rechecks")
    func leavingDoesNotRecheck() async throws {
        let box = Box()
        box.visibility = .pointerGated
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        await move(box, to: Self.onNotch, unit)
        #expect(unit.pointerInside)
        await move(box, to: .zero, unit)
        #expect(!unit.pointerInside)
        #expect(controller.recheckTask == nil)
    }

    @Test("The glue hears each panel's show, before and after")
    func panelShowHooks() async throws {
        let box = Box()
        let controller = makeController(box)
        var events: [String] = []
        controller.onPanelWillShow = { _, _ in events.append("will") }
        controller.onPanelDidShow = { _ in events.append("did") }
        controller.start()
        defer { controller.stop() }
        controller.openTray()
        #expect(events == ["will"])
        let unit = try #require(controller.unit(for: 1))
        await settle(unit)
        #expect(events == ["will", "did"])
        // A show cut short by a close still ends, so the glue's marker never outlives it.
        controller.closeTray()
        await settle(unit)
        events.removeAll()
        controller.openTray()
        controller.closeTray()
        await settle(unit)
        #expect(events == ["will", "did"])
        #expect(unit.panel == nil)
    }

    @Test("A drag leaving a tray opened on purpose arms no timer and leaves it open")
    func deliberateOpenDragExit() throws {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        controller.openTray()
        unit.handle(.dragEntered)
        unit.handle(.dragExited)
        for _ in 0 ..< 3 {
            unit.handle(.timerFired)
        }
        #expect(controller.states[1] == .expanded)
        #expect(unit.machine.deadline == nil)
        #expect(unit.timerTask == nil)
    }

    @Test("A timer that fires early arms again for what remains; an unchanged deadline keeps its timer")
    func earlyFireReArms() async throws {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        controller.openTray()
        await move(box, to: Self.onNotch, unit)
        await move(box, to: .zero, unit)
        let deadline = try #require(unit.machine.deadline)
        let armed = try #require(unit.timerTask)
        #expect(unit.armedDeadline == deadline)
        // Another exit leaves the deadline as it was, so the armed timer stays.
        unit.handle(.pointerExited)
        #expect(unit.timerTask == armed)
        // The timer's own fire, before the deadline: the tray stays closing and a new timer is
        // armed for the same deadline, instead of nothing left to close it.
        unit.timerFired()
        #expect(unit.machine.deadline == deadline)
        #expect(controller.states[1] == .expanded)
        let rearmed = try #require(unit.timerTask)
        #expect(rearmed != armed)
        #expect(unit.armedDeadline == deadline)
        // And that timer closes the tray when the deadline comes.
        await rearmed.value
        #expect(controller.states[1] == .collapsed)
    }

    @Test("A first show cut short by a newer show ends only when the newer one has grown")
    func firstShowEndsOnce() async throws {
        let box = Box()
        let controller = makeController(box)
        var events: [String] = []
        var orderIns: [UUID] = []
        controller.onPanelWillShow = { orderIn, modules in
            orderIns.append(orderIn)
            events.append(contentsOf: modules.map(\.rawValue))
        }
        controller.onPanelDidShow = { orderIn in
            orderIns.append(orderIn)
            events.append("did")
        }
        let gate = TransitionGate()
        controller.transitionSleep = { _ in await gate.wait() }
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        controller.update(arbitration: demo(.trailing))
        let compactShow = try #require(unit.transitionTask)
        // Same geometry, different module. This replaces the content without starting a transition.
        controller.update(arbitration: Arbitration(placements: [
            Placement(activity: ActivityID(module: "replacement", key: "demo"), surface: "notch-1", lane: .trailing),
        ]))
        #expect(unit.transitionTask == compactShow)
        #expect(events == ["test", "replacement"])
        // A banner replaces the compact show before it has settled.
        controller.update(arbitration: Arbitration(placements: [
            Placement(activity: ActivityID(module: "test", key: "demo"), surface: "notch-1", lane: .trailing),
            Placement(activity: ActivityID(module: "banner-module", key: "banner"), surface: "notch-1", lane: .overlay),
        ]))
        let bannerShow = try #require(unit.transitionTask)
        #expect(bannerShow != compactShow)
        await compactShow.value
        #expect(events == ["test", "replacement", "banner-module"], "The cut-short compact show ends nothing")
        #expect(unit.firstShowOrderIn != nil)
        // Only the banner's show is waiting now, on its animation; letting it finish ends the show.
        await gate.waiting(1)
        gate.step()
        await bannerShow.value
        #expect(controller.states[1] == .banner)
        #expect(events == ["test", "replacement", "banner-module", "did"])
        #expect(orderIns.count == 4)
        #expect(Set(orderIns).count == 1, "the replacements and completion refer to the original order-in")
        #expect(unit.firstShowOrderIn == nil)
    }

    @Test(
        "A key tray closed with nothing live gives the keyboard back and retracts, as a hovered one does",
        .enabled("The host must let a nonactivating panel become key") { await hostMakesPanelsKey() }
    )
    func deliberateCloseRetracts() async throws {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        controller.openTray()
        await settle(unit)
        let panel = try #require(unit.panel)
        #expect(panel.isKeyWindow)
        controller.closeTray()
        // The keyboard is back at once; the body still retracts in the shown panel.
        #expect(!panel.isKeyWindow)
        #expect(!panel.takesKeyboard)
        #expect(panel.isVisible, "Ordered straight back in, so the retract is seen")
        #expect(unit.panel === panel)
        await settle(unit)
        #expect(unit.panel == nil)
        #expect(!panel.isVisible)
        #expect(box.rects == [Self.metrics().notch, Self.reserved])
        #expect(controller.states[1] == .collapsed)
    }

    @Test("When the bar goes, the Island goes at once, with no retract")
    func hiddenClosesAtOnce() async throws {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        controller.openTray()
        await settle(unit)
        let panel = try #require(unit.panel)
        box.visibility = .hidden
        controller.refreshVisibility()
        #expect(unit.panel == nil)
        #expect(!panel.isVisible)
        #expect(box.rects == [Self.metrics().notch, Self.reserved])
        #expect(controller.states[1] == .hidden)
    }

    @Test("A show reports the modules it draws: the ears' activities, the banner, or the selected page")
    func showReportsDrawnModules() async throws {
        let box = Box()
        let controller = makeController(box)
        var drawn: [[ModuleID]] = []
        controller.onPanelWillShow = { _, modules in drawn.append(modules) }
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        controller.update(arbitration: demo(.trailing))
        #expect(drawn == [["test"]])
        #expect(unit.drawnModules(for: .banner).isEmpty, "No banner is live")
        unit.model.pages = [
            NotchTrayPage(id: "weather", title: "Weather", systemImage: "cloud") { AnyView(Color.clear) },
            NotchTrayPage(id: "music", title: "Music", systemImage: "music.note") { AnyView(Color.clear) },
        ]
        unit.model.selectedPage = "music"
        #expect(unit.drawnModules(for: .expanded) == ["music"])
        unit.model.selectedPage = nil
        #expect(unit.drawnModules(for: .expanded) == ["weather"], "With none selected, the first page")
        #expect(unit.drawnModules(for: .collapsed).isEmpty)
    }

    @Test("A tab picked during the first tray show is marked before that page draws")
    func pageChangeDuringFirstShowIsReported() async throws {
        let box = Box()
        let controller = makeController(box)
        controller.content.pages = {
            [
                NotchTrayPage(id: "weather", title: "Weather", systemImage: "cloud") { AnyView(Color.clear) },
                NotchTrayPage(id: "music", title: "Music", systemImage: "music.note") { AnyView(Color.clear) },
            ]
        }
        var drawn: [[ModuleID]] = []
        var orderIns: [UUID] = []
        controller.onPanelWillShow = { orderIn, modules in
            orderIns.append(orderIn)
            drawn.append(modules)
        }
        let gate = TransitionGate()
        controller.transitionSleep = { _ in await gate.wait() }
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        controller.openTray()
        let show = try #require(unit.transitionTask)
        await gate.waiting(1)
        gate.step()
        await gate.waiting(1)
        #expect(unit.model.state == .expanded)
        #expect(drawn == [["weather"]])
        unit.model.selectedPage = "music"
        #expect(drawn == [["weather"], ["music"]])
        unit.apply()
        #expect(drawn == [["weather"], ["music"]], "An unchanged page is only reported once")
        #expect(orderIns.count == 2)
        #expect(Set(orderIns).count == 1, "a tab switch refers to the original order-in")
        gate.step()
        await show.value
    }

    @Test("A display removed during the first show ends that show")
    func teardownEndsTheShow() async throws {
        let box = Box()
        let controller = makeController(box)
        var events: [String] = []
        controller.onPanelWillShow = { _, _ in events.append("will") }
        controller.onPanelDidShow = { _ in events.append("did") }
        controller.start()
        defer { controller.stop() }
        controller.update(arbitration: demo(.trailing))
        #expect(events == ["will"])
        controller.screens = { [] }
        controller.refreshScreens()
        #expect(events == ["will", "did"])
        #expect(controller.unit(for: 1) == nil)
    }

    @Test("The panel keeps the frame place() set through layout passes; its hosting view never sizes it")
    func panelKeepsItsFrame() async throws {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        controller.openTray()
        await settle(unit)
        let panel = try #require(unit.panel)
        #expect(panel.hostingView.sizingOptions.isEmpty)
        // The hosting view isn't the content view, so it can't resize the window at all.
        let content = try #require(panel.contentView)
        #expect(content is IslandPanelContent)
        #expect(panel.hostingView.superview === content)
        #expect(content.hitTest(CGPoint(x: 1, y: 1)) == nil, "A click off the body finds no view")
        // A frame off whole points, and content that would rather be another size.
        let requested = CGRect(x: -40000.5, y: -39000.25, width: 377.5, height: 211.75)
        panel.place(requested)
        #expect(panel.frame == requested.integral)
        for _ in 0 ..< 3 {
            panel.hostingView.needsLayout = true
            panel.hostingView.needsUpdateConstraints = true
            panel.layoutIfNeeded()
            panel.updateConstraintsIfNeeded()
            panel.displayIfNeeded()
        }
        #expect(panel.frame == requested.integral)
        #expect(panel.hostingView.frame.size == requested.integral.size)
        #expect(unit.model.panelFrame == unit.model.panelFrame.integral, "The model's panel frame is integral too")
    }

    @Test("The Island takes drags only while a running module accepts drops")
    func dragsOnlyWithDrops() throws {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        #expect(unit.tracking.contentView?.registeredDraggedTypes.isEmpty == true)
        controller.openTray()
        #expect(unit.panel?.hostingView.registeredDraggedTypes.isEmpty == true)
        controller.acceptsDrops = { true }
        controller.refreshDrops()
        let strip = try #require(unit.tracking.contentView)
        let host = try #require(unit.panel?.hostingView)
        for view in [strip, host] {
            #expect(view.registeredDraggedTypes.contains(.fileURL))
            #expect(!view.registeredDraggedTypes.contains(.URL))
            for type in NSFilePromiseReceiver.readableDraggedTypes {
                #expect(view.registeredDraggedTypes.contains(NSPasteboard.PasteboardType(type)))
            }
        }
    }

    @Test(
        "Closing a tray opened on purpose gives the keyboard back while a compact activity stays shown",
        .enabled("The host must let a nonactivating panel become key") { await hostMakesPanelsKey() }
    )
    func closeGivesTheKeyboardBack() async throws {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        controller.update(arbitration: demo(.trailing))
        let unit = try #require(controller.unit(for: 1))
        controller.openTray()
        await settle(unit)
        let panel = try #require(unit.panel)
        #expect(panel.takesKeyboard)
        #expect(panel.canBecomeKey)
        #expect(panel.isKeyWindow)
        controller.closeTray()
        await settle(unit)
        #expect(controller.states[1] == .compact)
        #expect(!panel.takesKeyboard)
        #expect(!panel.canBecomeKey)
        #expect(!panel.isKeyWindow)
        #expect(panel.isVisible, "The compact activity still shows")
    }

    @Test("Every way a tray opened on purpose closes gives the keyboard back: the pointer leaving, or the bar going")
    func everyCloseReleasesTheKeyboard() async throws {
        let box = Box()
        let controller = makeController(box)
        controller.traySettings = TrayMachine.Settings(autoHideDelay: 0)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        controller.openTray()
        await move(box, to: Self.onNotch, unit)
        await move(box, to: .zero, unit)
        #expect(controller.states[1] == .collapsed)
        #expect(!unit.wantsKeyboard)
        #expect(unit.panel?.takesKeyboard != true)
        await settle(unit)
        controller.openTray()
        let panel = try #require(unit.panel)
        #expect(panel.takesKeyboard)
        box.visibility = .hidden
        controller.refreshVisibility()
        #expect(controller.states[1] == .hidden)
        #expect(!panel.takesKeyboard)
    }

    @Test("Escape on the panel collapses the tray")
    func cancelOperationCollapses() throws {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        controller.openTray()
        try #require(unit.panel).cancelOperation(nil)
        #expect(controller.states[1] == .collapsed)
    }

    @Test("A tray the pointer opened can't become key")
    func hoverOpenNeverKey() async throws {
        let box = Box()
        let controller = makeController(box)
        controller.traySettings = TrayMachine.Settings(hoverDelay: 0)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        await move(box, to: Self.onNotch, unit)
        #expect(controller.states[1] == .expanded)
        let panel = try #require(unit.panel)
        #expect(!panel.canBecomeKey)
        #expect(!unit.isDeliberatelyOpen)
    }

    @Test(
        "Hover stays passive until the visible page asks for typing on a button press",
        .enabled("The host must let a nonactivating panel become key") { await hostMakesPanelsKey() }
    )
    func hoverToKeyboard() async throws {
        let box = Box()
        let controller = makeController(box)
        controller.content.pages = {
            [NotchTrayPage(id: "editor", title: "Editor", systemImage: "circle") { AnyView(EmptyView()) }]
        }
        controller.traySettings = TrayMachine.Settings(hoverDelay: 0)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        await move(box, to: Self.onNotch, unit)
        await settle(unit)
        let panel = try #require(unit.panel)
        let action = unit.model.trayInteraction
        #expect(!action.consumePageRequest())
        #expect(!panel.canBecomeKey)
        #expect(action.claimKeyboard())
        #expect(panel.isKeyWindow)
        #expect(unit.isDeliberatelyOpen)
        controller.closeTray()
        #expect(!panel.canBecomeKey)
        #expect(!action.claimKeyboard())
        controller.toggleTray(page: "editor")
        #expect(!action.claimKeyboard())
        #expect(unit.model.trayInteraction.consumePageRequest())
        #expect(!unit.model.trayInteraction.consumePageRequest())
    }

    @Test("Stopping forgets every Island and every excluded rect")
    func stopClears() {
        let box = Box()
        let controller = makeController(box)
        controller.start()
        controller.stop()
        #expect(controller.states.isEmpty)
        #expect(box.rects.isEmpty)
    }

    @Test("A tray opened on purpose takes the keyboard so Escape can close it, and gives it back on close")
    func deliberateOpenTakesTheKeyboard() throws {
        let box = Box()
        let controller = makeController(box)
        controller.traySettings = TrayMachine.Settings(autoHideDelay: 5)
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        controller.openTray()
        #expect(unit.wantsKeyboard)
        controller.closeTray()
        #expect(!unit.wantsKeyboard)
    }
}
