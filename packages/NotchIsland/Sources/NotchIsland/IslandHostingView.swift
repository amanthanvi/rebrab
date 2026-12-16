//
//  IslandHostingView.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI

/// Hit-tests against the drawn shape, reports hover over the panel, and passes drags to
/// SwiftUI as well as to the unit.
final class IslandHostingView: NSHostingView<IslandView> {
    weak var model: IslandModel?
    var onPointer: ((Bool) -> Void)?
    /// A real entry or exit of the Island's own areas.
    var onPointerEvent: (() -> Void)?
    var onDrag: ((IslandDrag) -> Bool)?
    weak var fileDrop: IslandFileDrop?
    private var contentDrag: Int?

    /// Takes file drags only while a running module accepts drops.
    var acceptsDrags = false {
        didSet {
            guard acceptsDrags != oldValue else { return }
            if acceptsDrags {
                registerForDraggedTypes(islandDraggedTypes)
            } else {
                unregisterDraggedTypes()
            }
        }
    }

    required init(rootView: IslandView) {
        super.init(rootView: rootView)
    }

    @available(*, unavailable)
    @MainActor dynamic required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Whether a point in the window's coordinates (origin bottom left) is on the drawn body:
    /// inside its shape, not just its bounding rect, so the shoulders and corners let clicks
    /// through. `slack` also counts that many points above the body, for the screen's top row.
    func bodyContains(_ point: NSPoint, slack: CGFloat = 0) -> Bool {
        guard let model else { return false }
        let body = model.bodyFrame
        let panel = model.panelFrame
        let local = CGPoint(x: point.x - (body.minX - panel.minX), y: (body.maxY - panel.minY) - point.y)
        let path = model.shape.path(in: CGRect(origin: .zero, size: body.size))
        if path.contains(local) {
            return true
        }
        return slack > 0 && local.y < 0 && local.y >= -slack && path.contains(CGPoint(x: local.x, y: 0.5))
    }

    /// `point` is in the superview's coordinates. The hosting view is flipped, so the point
    /// goes to the window's coordinates, which bodyContains expects, rather than to this view's.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let windowPoint = superview?.convert(point, to: nil) ?? point
        return bodyContains(windowPoint) ? super.hitTest(point) : nil
    }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    // MARK: Hover

    /// The rects hover is tracked in, in the window's coordinates: the neck within the bar and
    /// the body below it, never the panel's whole bounding rect beside the neck.
    var hoverRects: () -> [CGRect] = { [] }
    /// The areas this view added; NSHostingView keeps its own, which SwiftUI hover needs.
    private(set) var islandAreas: [NSTrackingArea] = []

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in islandAreas {
            removeTrackingArea(area)
        }
        islandAreas = hoverRects().map { rect in
            NSTrackingArea(rect: convert(rect, from: nil), options: islandTrackingOptions.subtracting(.inVisibleRect), owner: self)
        }
        islandAreas.forEach(addTrackingArea)
    }

    private func isIslandArea(_ event: NSEvent) -> Bool {
        islandAreas.contains { $0 === event.trackingArea }
    }

    /// Whether a point in the window's coordinates is in the hover rects, counting the screen's
    /// top row. Read from geometry, not by counting entries and exits, which arrive in either
    /// order when the pointer crosses from one rect to the next.
    func hoverContains(_ point: NSPoint) -> Bool {
        hoverRects().contains { CGRect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height + 1).contains(point) }
    }

    /// Reports where an entry or exit of the Island's own areas left the pointer.
    func reportPointer(at point: NSPoint) {
        onPointer?(hoverContains(point))
    }

    override func mouseEntered(with event: NSEvent) {
        guard isIslandArea(event) else { return super.mouseEntered(with: event) }
        onPointerEvent?()
        reportPointer(at: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        guard isIslandArea(event) else { return super.mouseExited(with: event) }
        onPointerEvent?()
        reportPointer(at: event.locationInWindow)
    }

    // SwiftUI targets take precedence. AppKit delivers to a registered child view directly.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let content = super.draggingEntered(sender)
        contentDrag = nil
        guard content.isEmpty else {
            contentDrag = sender.draggingSequenceNumber
            fileDrop?.yieldToContent()
            return content
        }
        return fileDrop?.enter(sender, in: self) ?? []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        // NSView's default update repeats the last operation, including our own .copy.
        // Only a drag SwiftUI accepted at entry belongs to its update path.
        if contentDrag == sender.draggingSequenceNumber { return super.draggingUpdated(sender) }
        return fileDrop?.update(sender, in: self) ?? []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        super.draggingExited(sender)
        contentDrag = nil
        fileDrop?.exit(sender, from: self)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        super.draggingEnded(sender)
        contentDrag = nil
        fileDrop?.end(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if contentDrag == sender.draggingSequenceNumber { return super.prepareForDragOperation(sender) }
        return fileDrop?.prepare(sender, in: self) == true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if contentDrag == sender.draggingSequenceNumber { return super.performDragOperation(sender) }
        return fileDrop?.perform(sender, in: self) == true
    }

    // MARK: Messages from a module's AppKit views, up the responder chain

    /// A module's drop target took over the drag inside the panel.
    @objc func islandDragEntered(_: Any?) {
        fileDrop?.yieldToContent()
        _ = onDrag?(.entered)
    }

    /// The drag left a module's drop target; the unit ends it only if it left the panel too.
    @objc func islandDragExited(_: Any?) {
        _ = onDrag?(.exited)
    }

    /// The drag a module's drop target had ended, dropped or cancelled.
    @objc func islandDragEnded(_: Any?) {
        _ = onDrag?(.ended)
    }

    /// A click on a module's empty AppKit background, which the tray's own tap can't see.
    @objc func islandBackgroundTap(_: Any?) {
        model?.onBackgroundTap()
    }

    /// A module's child window (a share popover, Quick Look) closed: look again at where the
    /// pointer is.
    @objc func islandRecheckPointer(_: Any?) {
        onPointer?(hoverContains(window.map { $0.convertPoint(fromScreen: NSEvent.mouseLocation) } ?? .zero))
    }
}

extension NSHostingView {
    /// For a hosting view that fills a window whose owner sets its frame: the view stops sizing
    /// the window too. The app has the same helper (RebrabHUD); this copy stays internal to
    /// NotchIsland so the two never clash.
    func leavingSizeToItsWindow() -> Self {
        sizingOptions = []
        return self
    }
}
