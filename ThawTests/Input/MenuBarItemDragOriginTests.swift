//
//  MenuBarItemDragOriginTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// Press-time drag admission coordinates, synchronous drag-origin handoff, menu-bar-band gating,
/// and pressLocation cleanup on non-drag ⌘-clicks (wringer 04#1.9, RC8).
@MainActor
@Suite("Menu bar item drag origin and admission", .serialized, .scratchDefaults)
struct MenuBarItemDragOriginTests {
    private func makeNarrowItem(on displayBounds: CGRect) -> MenuBarItem {
        let bounds = CGRect(
            x: displayBounds.maxX - 180,
            y: displayBounds.minY + 2,
            width: 22,
            height: 20
        )
        return MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.narrow"), title: "Narrow", instanceIndex: 0),
            windowID: 4242,
            ownerPID: 100,
            sourcePID: 200,
            bounds: bounds,
            title: "Narrow",
            isOnScreen: true
        )
    }

    private func makeMouseEvent(type: CGEventType, at location: CGPoint, command: Bool) throws -> NSEvent {
        let cgEvent = try #require(
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: location, mouseButton: .left)
        )
        if command {
            cgEvent.flags = .maskCommand
        }
        return try #require(NSEvent(cgEvent: cgEvent))
    }

    private func makeRig() -> (AppState, HIDEventManager, MenuBarItem, CGRect) {
        let displayBounds = NSScreen.screens.first.map { CGDisplayBounds($0.displayID) }
            ?? CGRect(x: 0, y: 0, width: 1512, height: 982)
        let appState = AppState()
        let item = makeNarrowItem(on: displayBounds)
        let controller = RecordingSectionController()
        controller.itemSections[item.uniqueIdentifier] = .visible
        appState.menuBarManager.sectionController = controller
        appState.itemManager.itemCache[.visible] = [item]
        appState.hidEventManager.appState = appState
        appState.wireDragMembershipHandoff()
        return (appState, appState.hidEventManager, item, displayBounds)
    }

    @Test("Press on narrow item admits drag even after cursor moves away before drag threshold")
    func pressOnNarrowItemAdmitsDragAfterCursorMovesAway() throws {
        let (appState, manager, item, displayBounds) = makeRig()
        defer { appState.itemManager.manualMembershipTask?.cancel() }

        let pressPoint = CGPoint(x: item.bounds.midX, y: item.bounds.midY)
        let movedAwayPoint = CGPoint(x: displayBounds.midX, y: displayBounds.minY + 400)

        let down = try makeMouseEvent(type: .leftMouseDown, at: pressPoint, command: true)
        let drag = try makeMouseEvent(type: .leftMouseDragged, at: movedAwayPoint, command: true)

        manager.notePressForItemDrag(down, appState: appState)
        manager.handleMenuBarItemDragStart(with: drag, appState: appState)

        #expect(manager.isDraggingMenuBarItem, "drag must be admitted from press-time location even when live drag point moved away")
        #expect(manager.dragOriginBridge.pressOrigin == DragPressOrigin(tag: item.tag, location: pressPoint))
        manager.handleMenuBarItemDragStop()
        #expect(!manager.isDraggingMenuBarItem)
    }

    @Test("Press outside the menu bar rejects drag even after dragging onto a menu bar item")
    func pressOutsideMenuBarRejectsDragOntoItem() throws {
        let (appState, manager, item, displayBounds) = makeRig()
        defer { appState.itemManager.manualMembershipTask?.cancel() }

        let outsideBarPoint = CGPoint(x: displayBounds.midX, y: displayBounds.minY + 400)
        let overItemPoint = CGPoint(x: item.bounds.midX, y: item.bounds.midY)

        #expect(!manager.isPointInsideMenuBarBand(outsideBarPoint), "point below bar band must skip Window Server fallback")
        #expect(!manager.isPointInsideMenuBarItem(outsideBarPoint, appState: appState))

        let down = try makeMouseEvent(type: .leftMouseDown, at: outsideBarPoint, command: true)
        let drag = try makeMouseEvent(type: .leftMouseDragged, at: overItemPoint, command: true)

        manager.notePressForItemDrag(down, appState: appState)
        manager.handleMenuBarItemDragStart(with: drag, appState: appState)

        #expect(!manager.isDraggingMenuBarItem, "press outside the menu bar must never admit an item drag")
    }

    @Test("Fast press -> drag -> stop within one main-actor turn preserves exact DragPressOrigin synchronously")
    func fastMouseUpPreservesDragPressOriginSynchronously() throws {
        let (appState, manager, item, displayBounds) = makeRig()
        defer { appState.itemManager.manualMembershipTask?.cancel() }

        let pressPoint = CGPoint(x: item.bounds.midX, y: item.bounds.midY)
        let dragPoint = CGPoint(x: displayBounds.midX, y: displayBounds.minY + 400)

        let down = try makeMouseEvent(type: .leftMouseDown, at: pressPoint, command: true)
        let drag = try makeMouseEvent(type: .leftMouseDragged, at: dragPoint, command: true)

        // Deliver down, drag, and stop synchronously before any async observation turn can resume.
        manager.notePressForItemDrag(down, appState: appState)
        manager.handleMenuBarItemDragStart(with: drag, appState: appState)
        manager.handleMenuBarItemDragStop()

        #expect(
            appState.itemManager.dragMembership.grabbedTags == [item.tag],
            "synchronous handoff must deliver DragPressOrigin before handleMenuBarItemDragStop clears pressedItemTag"
        )
        #expect(appState.itemManager.dragMembership.unreadGrabs == 0)
        #expect(appState.itemManager.dragMembership.pressLocation == nil)
    }

    @Test("Mouse-up without a drag clears stale dragMembership.pressLocation (RC8)")
    func nonDragClickClearsPressLocation() throws {
        let (appState, manager, item, _) = makeRig()
        let pressPoint = CGPoint(x: item.bounds.midX, y: item.bounds.midY)
        let down = try makeMouseEvent(type: .leftMouseDown, at: pressPoint, command: true)

        manager.notePressForItemDrag(down, appState: appState)
        #expect(appState.itemManager.dragMembership.pressLocation == pressPoint)

        // Release without ever starting a drag.
        manager.handleMenuBarItemDragStop()
        #expect(appState.itemManager.dragMembership.pressLocation == nil, "stale pressLocation must clear even when no drag started")
        #expect(manager.dragOriginBridge.pressOrigin == nil)
    }

    @Test("Drag with no recorded press or Command-after-down from outside the bar is rejected (Sol 6)")
    func dragWithoutMatchingPressOrFromOutsideBarIsRejected() throws {
        let (appState, manager, item, displayBounds) = makeRig()
        defer { appState.itemManager.manualMembershipTask?.cancel() }

        let overItemPoint = CGPoint(x: item.bounds.midX, y: item.bounds.midY)
        let outsideBarPoint = CGPoint(x: displayBounds.midX, y: displayBounds.minY + 400)
        let dragOverItem = try makeMouseEvent(type: .leftMouseDragged, at: overItemPoint, command: true)

        // 1. No prior press recorded at all: must NEVER fall back to event/live pointer.
        manager.handleMenuBarItemDragStart(with: dragOverItem, appState: appState)
        #expect(!manager.isDraggingMenuBarItem, "missing press origin must reject drag admission")
        #expect(appState.itemManager.dragMembership.grabbedTags.isEmpty)

        // 2. Press outside bar WITHOUT Command, then add Command while dragging over item: rejected by press-time point.
        let downWithoutCommand = try makeMouseEvent(type: .leftMouseDown, at: outsideBarPoint, command: false)
        manager.notePressForItemDrag(downWithoutCommand, appState: appState)
        #expect(manager.dragOriginBridge.pressOrigin?.location == outsideBarPoint)
        manager.handleMenuBarItemDragStart(with: dragOverItem, appState: appState)
        #expect(!manager.isDraggingMenuBarItem, "Command-after-down from outside the bar must be rejected")
        #expect(appState.itemManager.dragMembership.grabbedTags.isEmpty)
    }

    @Test("Suspending event monitors clears press origin and unwinds active drag when release is missed (Sol 6)")
    func monitorSuspensionClearsOriginAndUnwindsActiveDrag() throws {
        let (appState, _, item, displayBounds) = makeRig()
        let manager = HIDEventManager(
            configuration: AppSettings(),
            factory: { _, _ in NullEventMonitor() },
            activeTaps: HIDActiveTaps(isTrusted: { false })
        )
        manager.appState = appState
        var endedCount = 0
        manager.dragOriginBridge.onEnded = { endedCount += 1 }

        let pressPoint = CGPoint(x: item.bounds.midX, y: item.bounds.midY)
        let dragPoint = CGPoint(x: displayBounds.midX, y: displayBounds.minY + 400)
        let down = try makeMouseEvent(type: .leftMouseDown, at: pressPoint, command: true)
        let drag = try makeMouseEvent(type: .leftMouseDragged, at: dragPoint, command: true)

        // 1. Press on item, then suspend monitors (simulating missed mouse-up during suspension), then resume.
        manager.startAll()
        defer { manager.stopAll() }
        manager.notePressForItemDrag(down, appState: appState)
        #expect(manager.dragOriginBridge.pressOrigin != nil)
        manager.stopAll()
        #expect(manager.dragOriginBridge.pressOrigin == nil, "suspension must clear recorded press origin")
        #expect(manager.pressedItemTag == nil)
        manager.startAll()
        manager.handleMenuBarItemDragStart(with: drag, appState: appState)
        #expect(!manager.isDraggingMenuBarItem, "stale press from before suspension must not admit drag on resume")

        // 2. Active drag in flight when monitors go down: must unwind cleanly.
        manager.notePressForItemDrag(down, appState: appState)
        manager.handleMenuBarItemDragStart(with: drag, appState: appState)
        #expect(manager.isDraggingMenuBarItem)
        manager.stopAll()
        #expect(!manager.isDraggingMenuBarItem, "suspension must unwind an active drag")
        #expect(manager.dragOriginBridge.pressOrigin == nil)
        #expect(endedCount == 1, "suspension must notify drag ended callback")
    }
}
