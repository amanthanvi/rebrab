//
//  IslandDropPageTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
@testable import NotchIsland
import SwiftUI
import Testing

/// A drag that reaches the notch opens the tray on the page that takes its drop (NS-SHELF-002);
/// any other opening shows the default page.
@MainActor
@Suite(.serialized, .onScreenPanels, .enabled(if: NSScreen.main != nil))
struct IslandDropPageTests {
    private static func page(_ id: ModuleID) -> NotchTrayPage {
        NotchTrayPage(id: id, title: id.rawValue, systemImage: "circle") { AnyView(EmptyView()) }
    }

    func makeController(drawsEars: Bool = false, autoHideDelay: Double = 5) -> IslandController {
        let frame = CGRect(x: -40000, y: -40000, width: 1728, height: 1117)
        let metrics = NotchScreenMetrics(screenFrame: frame, notch: CGRect(x: frame.midX - 90, y: frame.maxY - 32, width: 180, height: 32))
        let screen = NSScreen.main ?? NSScreen.screens[0]
        let content = IslandContent(
            // An ear's view takes the pointer, as a module's does.
            compactView: { _, _ in drawsEars ? AnyView(Color.white) : nil },
            bannerView: { _ in nil },
            pages: { [Self.page("nowPlaying"), Self.page("shelf")] },
            defaultPage: { "nowPlaying" },
            dropPage: { "shelf" },
            emptyTrayMessage: "Empty",
            accessibilityLabel: "Tray"
        )
        let controller = IslandController(
            content: content,
            traySettings: TrayMachine.Settings(autoHideDelay: autoHideDelay),
            screens: { [IslandScreen(displayID: 1, screen: screen, metrics: metrics, barHeight: 38)] },
            visibility: { _ in .shown }
        )
        controller.acceptsDrops = { true }
        controller.pointerLocation = { .zero }
        return controller
    }

    @Test("A module's own shortcut opens the tray on its page; a second press closes it (NS-SHELF-010)")
    func ownPageOpensAndCloses() throws {
        let controller = makeController()
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        controller.toggleTray(page: "shelf")
        #expect(unit.appliedState == .expanded)
        #expect(controller.openPage(on: 1) == "shelf", "Not the default page")
        controller.toggleTray(page: "shelf")
        #expect(unit.appliedState != .expanded)
        #expect(controller.openPage(on: 1) == nil)
        // Without a page, the tray shortcut still opens on the default page.
        controller.toggleTray()
        #expect(controller.openPage(on: 1) == "nowPlaying")
    }

    @Test("A page shortcut switches directly, renews the hold and never steals a drag")
    func switchOpenPage() throws {
        let controller = makeController()
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        controller.toggleTray(holdFor: 2)
        let first = try #require(unit.machine.deadline)
        let interaction = unit.model.trayInteraction
        controller.toggleTray(holdFor: 5, page: "shelf")
        try #require(controller.openPage(on: 1) == "shelf")
        #expect(!interaction.claimKeyboard())
        #expect(try #require(unit.machine.deadline) > first)
        #expect(unit.wantsKeyboard)
        controller.isOpeningBlocked = { true }
        controller.toggleTray(page: "nowPlaying")
        #expect(controller.openPage(on: 1) == "shelf")
        controller.isOpeningBlocked = { false }
        _ = unit.drag(.entered)
        controller.toggleTray(page: "nowPlaying")
        #expect(controller.openPage(on: 1) == "shelf")
        #expect(unit.machine.isDragging)
    }

    @Test("Stopping a module removes its open page, closure and one-shot keyboard request")
    func refreshStoppedPage() throws {
        let controller = makeController()
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        controller.toggleTray(page: "shelf")
        let old = unit.model.trayInteraction
        controller.content.pages = { [Self.page("nowPlaying")] }
        controller.refreshPages()
        #expect(controller.openPage(on: 1) == "nowPlaying")
        #expect(unit.model.pages.map(\.id) == ["nowPlaying"])
        #expect(!old.claimKeyboard())
        #expect(!old.consumePageRequest())
        #expect(!unit.model.trayInteraction.consumePageRequest())
        controller.content.pages = { [] }
        controller.refreshPages()
        #expect(unit.model.pages.isEmpty)
        #expect(unit.model.selectedPage == nil)
    }

    @Test("Typing keeps the targeted tray open and never cancels a hold from another window")
    func keyboardKeepsOpen() throws {
        let controller = makeController()
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        controller.toggleTray(holdFor: 4, page: "shelf")
        let deadline = try #require(unit.machine.deadline)
        controller.noteKeyboardInput(in: nil)
        #expect(unit.machine.deadline == deadline)
        controller.noteKeyboardInput(in: try #require(unit.panel))
        #expect(unit.machine.deadline == nil)
        #expect(controller.openPage(on: 1) == "shelf")
        controller.toggleTray(page: "shelf")
        #expect(!unit.machine.isOpen)
    }

    @Test("Where the tray shortcut can't open, a module's shortcut can't either, and leaves no page behind")
    func ownPageRefusedLeavesNothing() throws {
        var visibility = IslandVisibility.hidden
        let controller = makeController()
        controller.visibility = { _ in visibility }
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        controller.toggleTray(page: "shelf")
        #expect(unit.appliedState != .expanded, "Full screen: nothing opens")
        #expect(unit.requestedPage == nil)
        visibility = .shown
        controller.openTray()
        #expect(controller.openPage(on: 1) == "nowPlaying", "A later open isn't steered by the refused one")
    }

    @Test("A shortcut cannot show data on another page or survive switching away, closing or refusal")
    func shortcutCannotLeak() throws {
        let controller = makeController()
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        controller.toggleTray(page: "shelf")
        let old = unit.model.trayInteraction
        unit.model.selectedPage = "nowPlaying"
        #expect(!old.consumePageRequest())
        #expect(!old.claimKeyboard())
        unit.model.selectedPage = "shelf"
        #expect(!unit.model.trayInteraction.consumePageRequest())
        controller.toggleTray(page: "shelf")
        controller.isOpeningBlocked = { true }
        controller.toggleTray(page: "shelf")
        controller.isOpeningBlocked = { false }
        controller.toggleTray(page: "absent")
        #expect(unit.model.selectedPage == "nowPlaying")
        #expect(!unit.model.trayInteraction.consumePageRequest())
        controller.closeTray()
        controller.openTray()
        #expect(!unit.model.trayInteraction.consumePageRequest())
    }

    @Test func dragOpensOnTheDropPage() throws {
        let controller = makeController()
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        _ = unit.drag(.entered)
        #expect(controller.states[1] == .expanded)
        #expect(unit.model.selectedPage == "shelf")
    }

    @Test func otherOpeningsShowTheDefaultPage() throws {
        let controller = makeController()
        controller.start()
        defer { controller.stop() }
        controller.openTray()
        #expect(controller.states[1] == .expanded)
        #expect(controller.unit(for: 1)?.model.selectedPage == "nowPlaying")
    }

    @Test func anOpenTraySwitchesToTheDropPage() throws {
        let controller = makeController()
        controller.start()
        defer { controller.stop() }
        controller.openTray()
        let unit = try #require(controller.unit(for: 1))
        #expect(unit.model.selectedPage == "nowPlaying")
        _ = unit.drag(.entered)
        #expect(unit.model.selectedPage == "shelf")
    }

    @Test("Moving on to a module's drop view inside the panel keeps the drag; leaving the panel or ending it doesn't")
    func dragStateFollowsThePanel() throws {
        #expect(!IslandDragRules.endsDrag(.entered, pointerInsidePanel: false))
        #expect(!IslandDragRules.endsDrag(.exited, pointerInsidePanel: true))
        #expect(IslandDragRules.endsDrag(.exited, pointerInsidePanel: false))
        #expect(IslandDragRules.endsDrag(.ended, pointerInsidePanel: true))
        var pointer = CGPoint.zero
        let controller = makeController()
        controller.pointerLocation = { pointer }
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        _ = unit.drag(.entered)
        #expect(unit.machine.isDragging)
        let panel = try #require(unit.panel)
        pointer = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        _ = unit.drag(.exited)
        #expect(unit.machine.isDragging, "Still over the panel: a module's drop view took the drag")
        _ = unit.drag(.ended)
        #expect(!unit.machine.isDragging, "Dropped or cancelled")
        _ = unit.drag(.entered)
        pointer = .zero
        _ = unit.drag(.exited)
        #expect(!unit.machine.isDragging, "Left the panel")
    }

    @Test("The Island takes file URLs and promises, as Photos and Mail offer")
    func takesPromiseTypes() {
        #expect(islandDraggedTypes.contains(.fileURL))
        #expect(!islandDraggedTypes.contains(.URL))
        for type in NSFilePromiseReceiver.readableDraggedTypes {
            #expect(islandDraggedTypes.contains(NSPasteboard.PasteboardType(type)))
        }
    }

    @Test("A click on the compact Island, a live activity's ear, opens the tray")
    func clickOnCompactOpensTheTray() async throws {
        let controller = makeController(drawsEars: true)
        controller.start()
        defer { controller.stop() }
        controller.update(arbitration: Arbitration(placements: [
            Placement(activity: ActivityID(module: "nowPlaying", key: "demo"), surface: "notch-1", lane: .trailing),
        ]))
        let unit = try #require(controller.unit(for: 1))
        #expect(unit.appliedState == .compact)
        // Let the compact body grow and lay out, then click its right ear.
        for _ in 0 ..< 200 where unit.transitionTask != nil && unit.model.bodyFrame != unit.appliedBody {
            try? await Task.sleep(for: .milliseconds(10))
        }
        await unit.transitionTask?.value
        let panel = try #require(unit.panel)
        panel.layoutIfNeeded()
        let ear = unit.appliedBody
        let point = panel.convertPoint(fromScreen: CGPoint(x: ear.maxX - 10, y: ear.midY))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
            panel.sendEvent(event)
        }
        for _ in 0 ..< 30 where unit.appliedState != .expanded {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(unit.appliedState == .expanded)
    }

    @Test("A visible child window holds the tray open with the pointer outside both, and lets go once it closes")
    func childWindowHoldsTheTray() async throws {
        var pointer = CGPoint.zero
        let controller = makeController(autoHideDelay: 0)
        controller.traySettings = TrayMachine.Settings(hoverDelay: 0, autoHideDelay: 0)
        controller.pointerLocation = { pointer }
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        // Opened by the pointer resting on it, so its leaving closes it.
        let notch = unit.appliedBody
        pointer = CGPoint(x: notch.midX, y: notch.midY)
        unit.recheckPointer()
        await unit.pointerTask?.value
        #expect(unit.appliedState == .expanded)
        let panel = try #require(unit.panel)
        let child = NSPanel(contentRect: CGRect(x: -36000, y: -36000, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        child.isReleasedWhenClosed = false
        child.orderFrontRegardless()
        panel.addChildWindow(child, ordered: .above)
        // The pointer leaves both the tray and the child.
        pointer = CGPoint(x: -1, y: -1)
        unit.recheckPointer()
        await unit.pointerTask?.value
        #expect(unit.appliedState == .expanded, "Quick Look or a share popover is up: the tray stays")
        // Escape on the panel closes the child's tray never while the child is up.
        panel.cancelOperation(nil)
        #expect(unit.appliedState == .expanded)
        // The child closes: the tray looks again and, the pointer being elsewhere, closes.
        panel.removeChildWindow(child)
        child.orderOut(nil)
        await unit.pointerTask?.value
        for _ in 0 ..< 100 where unit.appliedState == .expanded {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(unit.appliedState != .expanded)
    }

    @Test("Any visible child window keeps a tray opened on purpose through a click in it, a click beside it and Escape")
    func childWindowTakesClicksAndEscape() async throws {
        let controller = makeController()
        controller.traySettings = TrayMachine.Settings(hoverDelay: 0, autoHideDelay: 0)
        controller.pointerLocation = { CGPoint(x: -1, y: -1) }
        controller.start()
        defer { controller.stop() }
        controller.openTray()
        let unit = try #require(controller.unit(for: 1))
        await unit.pointerTask?.value
        #expect(unit.isDeliberatelyOpen)
        let panel = try #require(unit.panel)
        // Any window a module attaches, not only Quick Look or a share popover.
        let childFrame = CGRect(x: -36000, y: -36000, width: 200, height: 200)
        let child = KeyRecordingWindow(contentRect: childFrame, styleMask: [.titled], backing: .buffered, defer: false)
        child.isReleasedWhenClosed = false
        child.orderFrontRegardless()
        panel.addChildWindow(child, ordered: .above)
        defer { child.orderOut(nil) }
        controller.closeDeliberateTrays(awayFrom: CGPoint(x: child.frame.midX, y: child.frame.midY))
        #expect(unit.appliedState == .expanded, "A click in the child is the child's")
        controller.closeDeliberateTrays(awayFrom: CGPoint(x: -1, y: -1))
        #expect(unit.appliedState == .expanded, "A click beside the child closes the child first")
        #expect(controller.escapePressed(Self.escape) == nil, "Escape goes to the child, never on to the tray")
        #expect(child.keyDowns == 1)
        #expect(unit.appliedState == .expanded)
        panel.cancelOperation(nil)
        #expect(unit.appliedState == .expanded, "Escape through the panel goes to the child too")
        // With the child gone, Escape closes the tray again.
        panel.removeChildWindow(child)
        child.orderOut(nil)
        #expect(controller.escapePressed(Self.escape) != nil)
        #expect(child.keyDowns == 1)
        #expect(unit.appliedState != .expanded)
    }

    /// A child window that records the key events sent to it.
    private final class KeyRecordingWindow: NSWindow {
        var keyDowns = 0

        override func sendEvent(_ event: NSEvent) {
            if event.type == .keyDown {
                keyDowns += 1
            } else {
                super.sendEvent(event)
            }
        }
    }

    private static let escape = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
        characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
    )!

    @Test("The Island answers every message a module sends it up the responder chain")
    func islandAnswersEveryMessage() throws {
        let controller = makeController()
        controller.start()
        defer { controller.stop() }
        controller.openTray()
        let panel = try #require(controller.unit(for: 1)?.panel)
        for message in IslandMessage.all {
            #expect(panel.hostingView.responds(to: message), "\(message)")
        }
    }

    @Test("The panel polls its children only while one is attached")
    func childPollStops() async throws {
        let controller = makeController()
        controller.start()
        defer { controller.stop() }
        controller.openTray()
        let unit = try #require(controller.unit(for: 1))
        let panel = try #require(unit.panel)
        #expect(!panel.isWatchingChildren)
        let child = NSWindow(contentRect: CGRect(x: -36000, y: -36000, width: 50, height: 50), styleMask: [.borderless], backing: .buffered, defer: false)
        child.isReleasedWhenClosed = false
        child.orderFrontRegardless()
        panel.addChildWindow(child, ordered: .above)
        #expect(panel.isWatchingChildren)
        // Ordered out without being removed, as Quick Look's close button does: the next tick
        // removes it and the poll ends.
        child.orderOut(nil)
        for _ in 0 ..< 150 where panel.isWatchingChildren {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(!panel.isWatchingChildren)
        #expect(panel.childWindows?.isEmpty ?? true)
    }

    @Test("A drag leaving just below the tray's body ends; the slack is at the top edge only")
    func dragExitBelowTheBody() throws {
        var pointer = CGPoint.zero
        let controller = makeController()
        controller.pointerLocation = { pointer }
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        _ = unit.drag(.entered)
        #expect(unit.appliedState == .expanded)
        let body = unit.appliedBody
        pointer = CGPoint(x: body.midX, y: body.minY - 0.5)
        _ = unit.drag(.exited)
        #expect(!unit.machine.isDragging)
    }

    @Test("A drop with the pointer resting on the tray leaves it open, with no close timer running")
    func dropWithThePointerStill() throws {
        var pointer = CGPoint.zero
        let controller = makeController(autoHideDelay: 5)
        controller.pointerLocation = { pointer }
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        _ = unit.drag(.entered)
        let body = unit.appliedBody
        pointer = CGPoint(x: body.midX, y: body.midY)
        _ = unit.drag(.ended)
        #expect(!unit.machine.isDragging)
        #expect(unit.machine.isOpen)
        #expect(unit.machine.deadline == nil, "No close timer while the pointer rests on the tray")
    }

    @Test("A drag leaving through the cutout beside the neck ends, though it is inside the panel's frame")
    func dragExitBesideTheNeck() throws {
        var pointer = CGPoint.zero
        let controller = makeController()
        controller.pointerLocation = { pointer }
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        _ = unit.drag(.entered)
        #expect(unit.appliedState == .expanded)
        let panel = try #require(unit.panel)
        // Beside the neck, in the bar's band: inside the panel's frame, outside what it draws.
        let neck = try #require(unit.appliedNeck)
        pointer = CGPoint(x: unit.appliedBody.minX + 4, y: neck.maxY - 4)
        #expect(panel.frame.contains(pointer))
        #expect(!unit.contains(pointer))
        _ = unit.drag(.exited)
        #expect(!unit.machine.isDragging)
    }

    @Test("A child ordered out without being closed, as Quick Look's close button does, lets the tray go too")
    func childOrderedOutLetsGo() async throws {
        var pointer = CGPoint.zero
        let controller = makeController(autoHideDelay: 0)
        controller.traySettings = TrayMachine.Settings(hoverDelay: 0, autoHideDelay: 0)
        controller.pointerLocation = { pointer }
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        let notch = unit.appliedBody
        pointer = CGPoint(x: notch.midX, y: notch.midY)
        unit.recheckPointer()
        await unit.pointerTask?.value
        let panel = try #require(unit.panel)
        let child = NSPanel(contentRect: CGRect(x: -36000, y: -36000, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        child.isReleasedWhenClosed = false
        child.orderFrontRegardless()
        panel.addChildWindow(child, ordered: .above)
        pointer = CGPoint(x: -1, y: -1)
        unit.recheckPointer()
        await unit.pointerTask?.value
        #expect(unit.appliedState == .expanded)
        child.orderOut(nil)
        for _ in 0 ..< 200 where unit.appliedState == .expanded {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(unit.appliedState != .expanded)
        #expect(panel.childWindows?.contains(child) != true)
    }
}
