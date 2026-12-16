//
//  ShelfInteractionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Carbon.HIToolbox
import NotchCoreUI
import NotchModuleTestSupport
import SwiftUI
import Testing
@testable import NotchShelf

@MainActor
@Suite("Files tray interaction")
struct ShelfInteractionTests {
    private final class Actions {
        var accepts = true
        var calls: [ShelfFileAction] = []
        var sent: [URL] = []
        var claims = 0
        var permitted = true

        @MainActor
        var interaction: NotchTrayInteraction {
            NotchTrayInteraction(claimKeyboard: {
                self.claims += 1
                return self.permitted
            })
        }

        @MainActor
        var services: ShelfFileServices {
            ShelfFileServices(
                open: { _ in
                    self.calls.append(.open)
                    return self.accepts
                },
                quickLook: { _, _ in
                    self.calls.append(.quickLook)
                    return self.accepts
                },
                share: { _, _ in self.calls.append(.share) },
                airDrop: { urls in
                    self.calls.append(.airDrop)
                    self.sent = urls
                    return self.accepts
                },
                reveal: { _ in self.calls.append(.reveal) }
            )
        }
    }

    @MainActor
    private final class Fixture {
        let scratch: Scratch
        let recorder: ContextRecorder
        let model: ShelfModel
        let actions = Actions()
        let page = ShelfDropState()
        let files: [URL]

        init(count: Int = 1) async throws {
            let scratch = try Scratch()
            self.scratch = scratch
            files = try (0 ..< count).map { try scratch.file("Long file name for fixture number \($0).txt") }
            let recorder = try ContextRecorder(module: "shelf")
            self.recorder = recorder
            model = ShelfModel(
                defaults: recorder.context.defaults,
                storage: ShelfStorage(folder: scratch.shelf),
                now: { recorder.now },
                log: { _, _ in },
                services: actions.services
            )
            model.add(fileURLs: files)
            await model.addTask?.value
        }

        func tile(_ index: Int = 0) throws -> ShelfTileView {
            try #require(model.items.indices.contains(index))
            let tile = ShelfTileView(item: model.items[index], model: model, handler: .shelf(model, state: page), page: page)
            tile.interaction = actions.interaction
            return tile
        }

        func finish() {
            model.stop()
            recorder.tearDown()
        }
    }

    @Test("A focused tile responds to Return, Space and Command-Delete only on its active page")
    func keyboard() async throws {
        let fixture = try await Fixture(count: 3)
        defer { fixture.finish() }
        let first = try fixture.tile()
        let middle = try fixture.tile(1)
        let last = try fixture.tile(2)
        #expect(first.acceptsFirstResponder)
        #expect(first.becomeFirstResponder())
        #expect(first.state.isFocused)
        #expect(first.resignFirstResponder())
        #expect(!first.state.isFocused)
        #expect(first.neighbor(-1) == nil)
        #expect(middle.neighbor(-1) === first)
        #expect(middle.neighbor(1) === last)
        #expect(last.neighbor(1) == nil)
        #expect(fixture.actions.claims == 0)
        middle.keyDown(with: try key(kVK_LeftArrow))
        middle.keyDown(with: try key(kVK_RightArrow))
        middle.keyDown(with: try key(kVK_Tab))
        middle.keyDown(with: try key(kVK_Tab, .shift))
        middle.keyDown(with: try key(kVK_Return, .control))
        #expect(fixture.actions.claims == 2)
        fixture.actions.permitted = false
        middle.keyDown(with: try key(kVK_Return))
        middle.keyDown(with: try key(kVK_Delete, .command))
        #expect(fixture.actions.calls.isEmpty)
        #expect(fixture.model.items.count == 3)
        fixture.actions.permitted = true
        middle.keyDown(with: try key(kVK_Return))
        middle.keyDown(with: try key(kVK_ANSI_KeypadEnter))
        middle.keyDown(with: try key(kVK_Space))
        middle.keyDown(with: try key(kVK_Delete, .command, repeating: true))
        #expect(fixture.actions.calls == [.open, .open, .quickLook])
        #expect(fixture.model.items.count == 3)
        middle.keyDown(with: try key(kVK_Delete, .command))
        #expect(first.neighbor(1) === last)
        #expect(!middle.acceptsFirstResponder)
        #expect(!middle.accessibilityPerformPress())
        #expect(fixture.model.items.map(\.id) == [first.item.id, last.item.id])
        #expect(FileManager.default.fileExists(atPath: fixture.files[1].path))
    }

    @Test("A click opens once, the close mark needs Option, and a stale menu cannot act")
    func pointer() async throws {
        let fixture = try await Fixture()
        defer { fixture.finish() }
        let tile = try fixture.tile()
        let menu = try #require(tile.menu(for: key(kVK_Return)))
        let open = try #require(menu.items.first)
        let action = try #require(open.action)
        #expect(tile.tryToPerform(action, with: open))
        try click(tile, at: NSPoint(x: 20, y: 20))
        let corner = NSPoint(x: ShelfTileView.closeRect.midX, y: ShelfTileView.closeRect.midY)
        try click(tile, at: corner)
        try click(tile, at: NSPoint(x: -1, y: 0))
        #expect(fixture.actions.calls == [.open, .open])
        #expect(fixture.model.items == [tile.item])
        try click(tile, at: corner, modifiers: .option)
        #expect(fixture.model.items.isEmpty)
        #expect(tile.tryToPerform(action, with: open))
        #expect(fixture.actions.calls == [.open, .open])
        #expect(FileManager.default.fileExists(atPath: fixture.files[0].path))
    }

    private func click(_ tile: ShelfTileView, at point: NSPoint, modifiers: NSEvent.ModifierFlags = []) throws {
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: modifiers, timestamp: 0,
                windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 0
            ))
        }
        tile.mouseDown(with: try event(.leftMouseDown))
        tile.mouseUp(with: try event(.leftMouseUp))
    }

    @Test("VoiceOver and the file menu expose the same actions and report refusal")
    func accessibility() async throws {
        let fixture = try await Fixture()
        defer { fixture.finish() }
        let tile = try fixture.tile()
        #expect(tile.accessibilityRole() == .button)
        #expect(tile.accessibilityLabel() == tile.item.name)
        let actions = try #require(tile.accessibilityCustomActions())
        let menu = try #require(tile.menu(for: key(kVK_Return)))
        #expect(menu.items.map(\.title) == ShelfFileAction.allCases.map(\.title))
        #expect(actions.map(\.name) == Array(menu.items.dropFirst().map(\.title)))
        #expect(!tile.accessibilityPerformShowMenu(), "The view is off-window")
        fixture.actions.accepts = false
        #expect(!tile.accessibilityPerformPress())
        #expect(fixture.model.issue == .file)
        #expect(actions.first?.handler?() == false)
        #expect(fixture.model.issue == .file)
        fixture.actions.accepts = true
        #expect(tile.accessibilityPerformPress())
        #expect(fixture.model.issue == nil)
        for action in actions.dropLast() {
            #expect(action.handler?() == true)
        }
        #expect(fixture.actions.calls == [.open, .quickLook, .open, .quickLook, .share, .airDrop, .reveal])
        #expect(fixture.model.items.count == 1)
        #expect(actions.last?.handler?() == true)
        #expect(actions.last?.handler?() == false)
        #expect(!tile.accessibilityPerformPress())
        #expect(fixture.model.items.isEmpty)
        #expect(FileManager.default.fileExists(atPath: fixture.files[0].path))
    }

    @Test("An unavailable AirDrop rejects the drop, shows a retryable error and leaves the shelf alone")
    func airDrop() async throws {
        let fixture = try await Fixture(count: 2)
        defer { fixture.finish() }
        let model = fixture.model
        let handler = ShelfDropHandler.airDrop(model, state: fixture.page)
        let tile = try fixture.tile()
        let actions = try #require(tile.accessibilityCustomActions())
        let send = try #require(actions.first { $0.name == ShelfFileAction.airDrop.title })
        #expect(handler.isActive())
        #expect(!handler.takesPromises)
        #expect(!handler.onFiles([]))
        fixture.actions.accepts = false
        #expect(!handler.onFiles(fixture.files))
        #expect(model.issue == .airDrop)
        #expect(fixture.actions.sent == fixture.files)
        fixture.actions.accepts = true
        #expect(handler.onFiles(fixture.files))
        #expect(model.issue == nil)
        model.showsAirDrop = false
        #expect(!handler.isActive())
        #expect(!handler.onFiles(fixture.files))
        #expect(fixture.actions.calls == [.airDrop, .airDrop])
        fixture.actions.accepts = false
        #expect(send.handler?() == false)
        #expect(model.issue == .airDrop)
        fixture.actions.accepts = true
        #expect(send.handler?() == true)
        #expect(model.issue == nil)
        #expect(fixture.actions.sent.map(\.lastPathComponent) == [tile.item.name])
        #expect(model.items.count == 2)
    }

    @Test("Missing files fail before contacting any service and can still be removed")
    func missingFile() async throws {
        let fixture = try await Fixture()
        defer { fixture.finish() }
        let tile = try fixture.tile()
        try FileManager.default.removeItem(at: fixture.files[0])
        let actions = try #require(tile.accessibilityCustomActions())
        #expect(!tile.accessibilityPerformPress())
        for action in actions.dropLast() {
            #expect(action.handler?() == false)
            #expect(fixture.model.issue == .file)
        }
        #expect(fixture.actions.calls.isEmpty)
        #expect(actions.last?.handler?() == true)
        #expect(fixture.model.issue == nil)
        #expect(fixture.model.items.isEmpty)
    }

    private func key(_ code: Int, _ modifiers: NSEvent.ModifierFlags = [], repeating: Bool = false) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: repeating, keyCode: UInt16(code)
        ))
    }
}

extension ShelfInteractionTests {
    @Test("An obsolete page cannot change, open or delete a restarted shelf's files")
    func stopped() async throws {
        let fixture = try await Fixture()
        defer { fixture.finish() }
        let model = fixture.model
        let original = try fixture.tile()
        let owned = try model.storage.newPromiseFolder().appendingPathComponent("adopted.txt")
        try Data("owned".utf8).write(to: owned)
        #expect(model.addReceivedPromise(owned))
        let copy = try fixture.tile(1)
        let actions = try #require(copy.accessibilityCustomActions())
        let airDrop = ShelfDropHandler.airDrop(model, state: fixture.page)
        let snapshot = model.items
        let defaults = fixture.recorder.context.defaults
        let saved = defaults.data(forKey: ShelfModel.Key.contents)
        let pending = try fixture.scratch.file("pending.txt")
        #expect(model.add(fileURLs: [pending]) == 1)
        model.stop()
        await model.addTask?.value
        let next = ShelfModule(storage: model.storage)
        try next.start(context: fixture.recorder.context)
        defer { next.stop() }
        await next.model?.loadTask?.value
        #expect(!original.acceptsFirstResponder)
        #expect(!original.accessibilityPerformPress())
        #expect(original.menu(for: try key(kVK_Return)) == nil)
        for action in actions {
            #expect(action.handler?() == false)
        }
        #expect(!original.dropHandler.isActive())
        #expect(!original.dropHandler.onFiles(fixture.files))
        #expect(!original.dropHandler.onPromises([NSFilePromiseReceiver()]))
        #expect(!airDrop.isActive())
        #expect(!airDrop.onFiles(fixture.files))
        #expect(!model.open(original.item))
        #expect(!model.perform(.reveal, on: copy.item.id, from: copy))
        #expect(model.peekURL(for: original.item) == nil)
        #expect(model.url(for: copy.item) == nil)
        #expect(model.copyProvider(for: copy.item.id) == nil)
        #expect(!model.addReceivedPromise(owned))
        model.remove(copy.item.id)
        model.removeAfterDragOut(original.item.id)
        model.removeAll()
        fixture.recorder.now = fixture.recorder.now.addingTimeInterval(2 * 3600)
        model.retention = .hour
        model.showsAirDrop = false
        model.load()
        #expect(model.loadTask == nil)
        #expect(model.retention == .day)
        #expect(model.showsAirDrop)
        #expect(defaults.string(forKey: ShelfModel.Key.retention) == nil)
        #expect(defaults.bool(forKey: ShelfModel.Key.showsAirDrop, default: true))
        #expect(defaults.data(forKey: ShelfModel.Key.contents) == saved)
        #expect(next.model?.items == snapshot)
        #expect(model.items == snapshot)
        #expect(fixture.actions.claims == 0)
        #expect(fixture.actions.calls.isEmpty)
        #expect(FileManager.default.fileExists(atPath: owned.path))
        #expect(FileManager.default.fileExists(atPath: fixture.files[0].path))
    }

    @Test("All six tiles and the optional drop target fit in the Island below the other tabs")
    func multiTabTray() async throws {
        let fixture = try await Fixture(count: ShelfContents.capacity)
        defer { fixture.finish() }
        let model = fixture.model
        let host = NSHostingView(rootView: ShelfTrayView(model: model)
            .environment(\.notchTrayInteraction, fixture.actions.interaction))
        host.sizingOptions = []
        host.frame = CGRect(x: 0, y: 0, width: 540, height: 115)
        let notices: [ShelfIssue?] = [nil, .airDrop, .file]
        for notice in notices {
            model.issue = notice
            host.layoutSubtreeIfNeeded()
            #expect(host.window == nil)
            let targets = dropTargets(in: host)
            let tiles = targets.compactMap { $0 as? ShelfTileView }
            try #require(tiles.count == ShelfContents.capacity)
            let send = try #require(targets.first { !$0.dropHandler.takesPromises })
            let sendRect = send.convert(send.bounds, to: host)
            #expect(sendRect.size == CGSize(width: 112, height: 26))
            #expect(host.bounds.contains(sendRect))
            let frames = tiles.map { $0.convert($0.bounds, to: host) }.sorted(by: { $0.minX < $1.minX })
            for frame in frames {
                #expect(frame.size == ShelfTileView.size)
                #expect(host.bounds.contains(frame))
                #expect(!frame.intersects(sendRect))
            }
            for (left, right) in zip(frames, frames.dropFirst()) {
                #expect(!left.intersects(right))
            }
            #expect(tiles.allSatisfy { $0.acceptsFirstResponder })
        }
        #expect(fixture.actions.claims == 0)
        let tile = try #require(dropTargets(in: host).compactMap { $0 as? ShelfTileView }.first)
        #expect(tile.accessibilityPerformPress())
        #expect(fixture.actions.calls == [.open])
        model.showsAirDrop = false
        host.layoutSubtreeIfNeeded()
        #expect(dropTargets(in: host).allSatisfy { $0.dropHandler.takesPromises })
        model.stop()
        host.layoutSubtreeIfNeeded()
        #expect(dropTargets(in: host).isEmpty)
        #expect(!tile.accessibilityPerformPress())
    }

    private func dropTargets(in view: NSView) -> [ShelfDropTargetView] {
        if let target = view as? ShelfDropTargetView { return [target] }
        return view.subviews.flatMap { dropTargets(in: $0) }
    }
}
