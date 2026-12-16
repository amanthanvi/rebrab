//
//  IslandFileDropTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
@testable import NotchIsland
import NotchModuleTestSupport
import SwiftUI
import Testing

extension IslandDropPageTests {
    @MainActor
    private final class Destination: NotchFileDropTarget {
        var active = true
        var succeeds = true
        var received: [Int] = []

        func accepts(_ info: NSDraggingInfo) -> Bool {
            active && info.draggingPasteboard.availableType(from: islandDraggedTypes) != nil
        }

        func perform(_ info: NSDraggingInfo) -> Bool {
            received.append(info.draggingSequenceNumber)
            return succeeds
        }

        var page: NotchTrayPage {
            NotchTrayPage(id: "shelf", title: "Files", systemImage: "tray", fileDropTarget: self) { AnyView(EmptyView()) }
        }
    }

    private func fileDrag(over view: NSView) -> NotchTestDrag {
        let drag = NotchTestDrag()
        drag.draggingDestinationWindow = view.window
        drag.draggingLocation = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        drag.draggingPasteboard.declareTypes([.fileURL], owner: nil)
        return drag
    }

    @Test("Release on the closed notch or capsule delivers once, even before the page is drawn", arguments: [false, true])
    func trackingDrop(capsule: Bool) throws {
        let target = Destination()
        let controller = makeController()
        controller.content.pages = { [target.page] }
        if capsule {
            let frame = CGRect(x: -40000, y: -40000, width: 1728, height: 1117)
            let display = try #require(NSScreen.main)
            let screen = try #require(IslandScreen.capsule(
                displayID: 1,
                screen: display,
                room: frame.minX + 600 ... frame.minX + 1100,
                barHeight: 24,
                screenFrame: frame
            ))
            controller.screens = { [screen] }
        }
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        let strip = try #require(unit.tracking.contentView)
        let drag = fileDrag(over: strip)
        #expect(!unit.machine.isOpen)
        #expect(strip.draggingEntered(drag) == .copy)
        #expect(strip.draggingUpdated(drag) == .copy)
        #expect(unit.model.selectedPage == "shelf")
        #expect(strip.prepareForDragOperation(drag))
        #expect(target.received.isEmpty)
        #expect(strip.performDragOperation(drag))
        #expect(!strip.performDragOperation(drag))
        strip.draggingEnded(drag)
        #expect(target.received == [1])
        #expect(!unit.machine.isDragging)
    }

    @Test("The open background accepts a drop, yields to a module target and reports a refused delivery")
    func expandedDrop() async throws {
        let target = Destination()
        let controller = makeController()
        controller.content.pages = { [target.page] }
        controller.transitionSleep = { _ in }
        controller.start()
        defer { controller.stop() }
        controller.openTray()
        let unit = try #require(controller.unit(for: 1))
        await unit.transitionTask?.value
        let host = try #require(unit.panel?.hostingView)
        let drag = fileDrag(over: host)
        #expect(host.draggingEntered(drag) == .copy)
        #expect(host.draggingUpdated(drag) == .copy)
        #expect(host.prepareForDragOperation(drag))
        #expect(host.performDragOperation(drag))
        host.draggingEnded(drag)
        drag.draggingSequenceNumber += 1
        #expect(host.draggingEntered(drag) == .copy)
        host.islandDragEntered(nil)
        #expect(!host.performDragOperation(drag))
        host.islandDragEnded(nil)
        #expect(target.received == [1])
        drag.draggingSequenceNumber += 1
        target.succeeds = false
        #expect(host.draggingEntered(drag) == .copy)
        #expect(!host.performDragOperation(drag))
        host.draggingEnded(drag)
        #expect(target.received == [1, 3])
        #expect(!unit.machine.isDragging)
    }

    @Test("The panel taking over from the strip is the sole destination until the module stops")
    func dropHandoff() async throws {
        let target = Destination()
        let controller = makeController()
        controller.content.pages = { [target.page] }
        controller.transitionSleep = { _ in }
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        let strip = try #require(unit.tracking.contentView)
        let drag = fileDrag(over: strip)
        #expect(strip.draggingEntered(drag) == .copy)
        await unit.transitionTask?.value
        let host = try #require(unit.panel?.hostingView)
        drag.draggingDestinationWindow = host.window
        drag.draggingLocation = CGPoint(x: host.bounds.midX, y: host.bounds.midY)
        #expect(host.draggingEntered(drag) == .copy)
        strip.draggingExited(drag)
        #expect(!strip.performDragOperation(drag))
        #expect(host.performDragOperation(drag))
        host.draggingEnded(drag)
        drag.draggingSequenceNumber += 1
        #expect(host.draggingEntered(drag) == .copy)
        controller.acceptsDrops = { false }
        #expect(host.draggingUpdated(drag).isEmpty)
        controller.refreshDrops()
        #expect(!host.performDragOperation(drag))
        #expect(!unit.machine.isDragging)
        #expect(target.received == [1])
    }

    @Test("No drag opens a page without an active handler for its type and operation")
    func unsupportedDrags() throws {
        let controller = makeController()
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        let strip = try #require(unit.tracking.contentView)
        let drag = fileDrag(over: strip)
        #expect(strip.draggingEntered(drag).isEmpty)
        let target = Destination()
        controller.content.pages = { [target.page] }
        drag.draggingSource = strip
        #expect(strip.draggingEntered(drag).isEmpty)
        drag.draggingSource = nil
        drag.draggingSourceOperationMask = .move
        #expect(strip.draggingEntered(drag).isEmpty)
        drag.draggingSourceOperationMask = .copy
        drag.draggingPasteboard.declareTypes([.URL], owner: nil)
        #expect(strip.draggingEntered(drag).isEmpty)
        drag.draggingPasteboard.declareTypes([.fileURL], owner: nil)
        target.active = false
        #expect(strip.draggingEntered(drag).isEmpty)
        target.active = true
        controller.isOpeningBlocked = { true }
        #expect(strip.draggingEntered(drag).isEmpty)
        #expect(!strip.performDragOperation(drag))
        #expect(!unit.machine.isOpen)
        #expect(target.received.isEmpty)
    }

    @Test("Cancel, exit, a changed sequence, and a replacement module cannot receive an earlier drop")
    func invalidatedDrop() throws {
        let first = Destination()
        let replacement = Destination()
        let controller = makeController()
        controller.content.pages = { [first.page] }
        controller.start()
        defer { controller.stop() }
        let unit = try #require(controller.unit(for: 1))
        let strip = try #require(unit.tracking.contentView)
        let drag = fileDrag(over: strip)
        #expect(strip.draggingEntered(drag) == .copy)
        strip.draggingEnded(drag)
        #expect(!strip.performDragOperation(drag))
        drag.draggingSequenceNumber += 1
        #expect(strip.draggingEntered(drag) == .copy)
        strip.draggingExited(drag)
        #expect(!strip.performDragOperation(drag))
        #expect(strip.draggingEntered(drag) == .copy)
        drag.draggingSequenceNumber += 1
        #expect(!strip.performDragOperation(drag))
        #expect(strip.draggingEntered(drag) == .copy)
        controller.content.pages = { [replacement.page] }
        #expect(!strip.prepareForDragOperation(drag))
        #expect(!strip.performDragOperation(drag))
        strip.draggingEnded(drag)
        #expect(first.received.isEmpty)
        #expect(replacement.received.isEmpty)
    }
}
