//
//  ShelfTileView.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
import SwiftUI

/// What a tile's label shows besides its file: hover, and Option held over it.
@MainActor
@Observable
final class ShelfTileState {
    var isHovered = false
    var isOptionHeld = false
}

/// One file on the shelf. A click opens it (NS-SHELF-007); a drag takes a copy out, `.copy` only,
/// and the file leaves the shelf only after a drop that succeeded, never a cancelled one
/// (NS-SHELF-005); Option-clicking the close mark removes it (NS-SHELF-013), deleting only the
/// shelf's own copy of a promised file, never an original. Its menu offers Quick Look, Share and
/// AirDrop. Drops on a tile go to the shelf, as anywhere on the page.
@MainActor
final class ShelfTileView: ShelfDropTargetView, NSDraggingSource {
    static let size = CGSize(width: 76, height: 76)
    /// The close mark, top right, in the view's coordinates (origin bottom left).
    static let closeRect = CGRect(x: size.width - 22, y: size.height - 22, width: 22, height: 22)

    private(set) var item: ShelfItem
    let state = ShelfTileState()
    private weak var model: ShelfModel?
    private let label: NSHostingView<ShelfTileLabel>
    private var mouseDown: NSEvent?
    private var isDragging = false
    private var scoped: URL?
    private var flagsMonitor: Any?

    init(item: ShelfItem, model: ShelfModel, handler: ShelfDropHandler) {
        self.item = item
        self.model = model
        // Drawing a tile never changes the shelf: the file is looked at, not refreshed.
        label = NSHostingView(rootView: ShelfTileLabel(name: item.name, icon: Self.icon(for: model.peekURL(for: item)), state: state))
        label.sizingOptions = []
        // Sized from the start and kept at the tile's bounds (layout()), so the drawn close mark
        // and closeRect agree.
        super.init(handler: handler, frame: CGRect(origin: .zero, size: Self.size))
        label.frame = bounds
        addSubview(label)
        describe()
    }

    /// The item changed under the same tile, as when SwiftUI reuses it.
    func update(item: ShelfItem) {
        guard item != self.item else { return }
        self.item = item
        label.rootView = ShelfTileLabel(name: item.name, icon: Self.icon(for: model?.peekURL(for: item)), state: state)
        describe()
    }

    private func describe() {
        toolTip = item.name
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(item.name)
    }

    static func icon(for url: URL?) -> NSImage {
        guard let url else { return NSImage(systemSymbolName: "questionmark.square.dashed", accessibilityDescription: nil) ?? NSImage() }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    // The label never takes the pointer; the tile does.
    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    override func accessibilityPerformPress() -> Bool {
        model?.open(item)
        return true
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        state.isHovered = true
        state.isOptionHeld = event.modifierFlags.contains(.option)
        // Option pressed or released without a move: a local monitor while hovered, which hears
        // it while Rebrab is active. Never a global one.
        if flagsMonitor == nil {
            flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                self?.state.isOptionHeld = event.modifierFlags.contains(.option)
                return event
            }
        }
    }

    override func mouseMoved(with event: NSEvent) {
        // An entry AppKit never reported (the tile appeared under a resting pointer) counts now.
        if !state.isHovered {
            mouseEntered(with: event)
        }
        state.isOptionHeld = event.modifierFlags.contains(.option)
    }

    override func mouseExited(with _: NSEvent) {
        state.isHovered = false
        state.isOptionHeld = false
        removeFlagsMonitor()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            removeFlagsMonitor()
            state.isHovered = false
            state.isOptionHeld = false
        }
    }

    private func removeFlagsMonitor() {
        flagsMonitor.map(NSEvent.removeMonitor)
        flagsMonitor = nil
    }

    // MARK: Click and drag

    override func mouseDown(with event: NSEvent) {
        mouseDown = event
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isDragging, let start = mouseDown else { return }
        let from = start.locationInWindow, to = event.locationInWindow
        guard hypot(to.x - from.x, to.y - from.y) > 3 else { return }
        beginDrag(with: start)
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDown = nil }
        guard !isDragging, mouseDown != nil else { return }
        if Self.closeRect.contains(convert(event.locationInWindow, from: nil)) {
            // The close mark removes only with Option, so a stray click never empties the shelf.
            if event.modifierFlags.contains(.option) {
                model?.remove(item.id)
            }
            return
        }
        model?.open(item)
    }

    private func beginDrag(with event: NSEvent) {
        mouseDown = nil
        guard let model, let url = model.url(for: item) else { return }
        let writer: any NSPasteboardWriting
        if item.isOwnedCopy {
            guard let provider = model.copyProvider(for: item.id) else { return }
            writer = provider
        } else {
            // A file from disk goes out as its URL, copied, never moved.
            if url.startAccessingSecurityScopedResource() {
                scoped = url
            }
            writer = url as NSURL
        }
        isDragging = true
        let dragItem = NSDraggingItem(pasteboardWriter: writer)
        dragItem.setDraggingFrame(bounds, contents: Self.icon(for: url))
        beginDraggingSession(with: [dragItem], event: event, source: self)
    }

    func draggingSession(_: NSDraggingSession, sourceOperationMaskFor _: NSDraggingContext) -> NSDragOperation {
        // Copy only, so an original is never moved.
        .copy
    }

    func draggingSession(_: NSDraggingSession, endedAt _: NSPoint, operation: NSDragOperation) {
        isDragging = false
        scoped?.stopAccessingSecurityScopedResource()
        scoped = nil
        if Self.leavesShelf(after: operation) {
            model?.removeAfterDragOut(item.id)
        }
        // In case a drop view of the tray heard this drag start and never its end.
        tellIsland(IslandMessage.dragEnded)
    }

    /// Whether a drag out that ended with `operation` takes the file off the shelf: only a drop
    /// that copied it.
    nonisolated static func leavesShelf(after operation: NSDragOperation) -> Bool {
        operation.contains(.copy)
    }

    // MARK: Menu

    override func menu(for _: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        for (title, action) in [
            (String(localized: "Open"), #selector(openItem)),
            (String(localized: "Quick Look"), #selector(quickLookItem)),
            (String(localized: "Share…"), #selector(shareItem)),
            (String(localized: "Send with AirDrop"), #selector(airDropItem)),
            (String(localized: "Show in Finder"), #selector(revealItem)),
            (String(localized: "Remove from Shelf"), #selector(removeItem)),
        ] {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
            entry.target = self
            menu.addItem(entry)
        }
        return menu
    }

    @objc private func openItem() {
        model?.open(item)
    }

    @objc private func quickLookItem() {
        guard let url = model?.url(for: item) else { return }
        ShelfSharing.quickLook(url, from: self)
    }

    @objc private func shareItem() {
        guard let url = model?.url(for: item) else { return }
        ShelfSharing.share([url], from: self)
    }

    @objc private func airDropItem() {
        guard let url = model?.url(for: item) else { return }
        ShelfSharing.airDrop([url])
    }

    @objc private func revealItem() {
        guard let url = model?.url(for: item) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc private func removeItem() {
        model?.remove(item.id)
    }
}

/// The tile's look: the file's icon and name, and the close mark while Option is held over it.
struct ShelfTileLabel: View {
    let name: String
    let icon: NSImage
    let state: ShelfTileState

    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: icon)
                .resizable()
                .scaledToFit()
                .frame(width: 40, height: 40)
            Text(name)
                .font(.caption2)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .truncationMode(.middle)
        }
        .padding(6)
        .frame(width: ShelfTileView.size.width, height: ShelfTileView.size.height)
        .background(state.isHovered ? Color.white.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 10))
        .overlay(alignment: .topTrailing) {
            // Faint on hover, so the target is there to find; full with Option, which removes.
            if state.isHovered {
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.black, .white)
                    .opacity(state.isOptionHeld ? 1 : 0.35)
                    .padding(3)
                    .accessibilityHidden(true)
            }
        }
    }
}
