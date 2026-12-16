//
//  ClipboardDrag.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
import SwiftUI
import Synchronization

/// Each gesture owns one revision and its own promised-data callbacks. No
/// payload is read until the destination requests a representation.
final class ClipTransfer: Sendable {
    private struct State {
        var delivered = Set<Int>()
        var ended = false
    }

    let id: UUID
    let count: Int
    let types: [String]
    private let permit: ClipboardGate.Permit
    private let store: ClipboardStore
    private let state = Mutex(State())
    private let deadline = ContinuousClock.now.advanced(by: .seconds(120))

    init(_ row: ClipRow, permit: ClipboardGate.Permit, store: ClipboardStore) {
        id = row.id
        self.permit = permit
        self.store = store
        count = max(1, row.fileCount)
        types = switch row.kind {
        case .text: [ClipboardFilter.text]
        case .rich: [ClipboardFilter.text, ClipboardFilter.rich]
        case .image: ["public.png"]
        case .file: [ClipboardFilter.file]
        }
    }

    func provide(index: Int, type: String, now: Date, deliver: (Data) -> Bool) {
        guard deadline > .now, types.contains(type), !state.withLock({ $0.ended }),
              let contents = try? store.item(id, now: now, permit: permit).export(),
              contents.indices.contains(index), let data = contents[index][type] else { return }
        state.withLock { state in
            guard !state.ended, deadline > .now else { return }
            try? permit.commit {
                if deliver(data) { state.delivered.insert(index) }
            }
        }
    }

    @discardableResult
    func finish(accepted: Bool) -> Bool {
        state.withLock { state in
            guard !state.ended else { return false }
            state.ended = true
            return accepted && permit.current && deadline > .now && state.delivered.count == count
        }
    }
}

private final class ClipDataProvider: NSObject, NSPasteboardItemDataProvider {
    let transfer: ClipTransfer
    let index: Int

    init(transfer: ClipTransfer, index: Int) {
        self.transfer = transfer
        self.index = index
    }

    func pasteboard(_: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        transfer.provide(index: index, type: type.rawValue, now: .now) { item.setData($0, forType: type) }
    }
}

struct ClipDragHandle: NSViewRepresentable {
    let history: ClipboardHistory
    let row: ClipRow
    let owner: UUID

    func makeNSView(context: Context) -> ClipDragView {
        ClipDragView()
    }

    func updateNSView(_ view: ClipDragView, context: Context) {
        view.history = history
        view.rowID = row.id
        view.owner = owner
    }

    static func dismantleNSView(_ view: ClipDragView, coordinator: ()) {
        view.cancel()
    }
}

@MainActor
final class ClipDragView: NSView, NSDraggingSource {
    weak var history: ClipboardHistory?
    var rowID: UUID?
    var owner: UUID?
    private var gesture: (NSDraggingSession, ClipTransfer)?
    private var origin: NSEvent?
    private var providers = [ClipDataProvider]()

    override func mouseDown(with event: NSEvent) {
        origin = event
    }

    override func mouseUp(with event: NSEvent) {
        origin = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard gesture == nil, let origin, let history, history.available,
              let owner, history.browser.owner == owner,
              let row = history.browser.rows.first(where: { $0.id == rowID }) else { return }
        let from = origin.locationInWindow, to = event.locationInWindow
        guard hypot(to.x - from.x, to.y - from.y) > 3 else { return }
        self.origin = nil
        let transfer = ClipTransfer(row, permit: history.gate.issue(), store: history.store)
        history.browser.drag = transfer
        let types = transfer.types.map { NSPasteboard.PasteboardType($0) }
        providers = (0 ..< transfer.count).map { ClipDataProvider(transfer: transfer, index: $0) }
        let items = providers.compactMap { provider -> NSDraggingItem? in
            let promise = NSPasteboardItem()
            guard promise.setDataProvider(provider, forTypes: types) else { return nil }
            let item = NSDraggingItem(pasteboardWriter: promise)
            item.setDraggingFrame(bounds, contents: NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: nil))
            return item
        }
        guard items.count == transfer.count else {
            transfer.finish(accepted: false)
            return
        }
        tryToPerform(IslandMessage.dragEntered, with: self)
        gesture = (beginDraggingSession(with: items, event: origin, source: self), transfer)
    }

    func draggingSession(_: NSDraggingSession, sourceOperationMaskFor _: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt _: NSPoint, operation: NSDragOperation) {
        guard let (current, transfer) = gesture, current === session else { return }
        defer { cancel() }
        guard transfer.finish(accepted: operation == .copy),
              let history, let owner, history.browser.drag === transfer, history.settings.deleteAfterDrag else { return }
        history.edit(transfer.id, owner: owner, change: .delete)
    }

    func cancel() {
        if let (_, transfer) = gesture {
            transfer.finish(accepted: false)
            tryToPerform(IslandMessage.dragEnded, with: self)
        }
        gesture = nil
        origin = nil
        providers.removeAll()
    }
}
