//
//  ShelfDropTarget.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI

/// What a drop on the shelf takes: files on disk, kept as bookmarks, and promised files from apps
/// that offer only promises, written into the shelf's own folder. Nothing reads the pasteboard
/// before the drop; a drag from the shelf itself is refused, so dropping a file back on the shelf
/// never removes it.
@MainActor
final class ShelfDropHandler: NotchFileDropTarget {
    /// A drag may outlive the module or its optional AirDrop target.
    var isActive: () -> Bool = { true }
    /// File URLs dropped; returns whether any was taken.
    var onFiles: ([URL]) -> Bool = { _ in false }
    /// Promised files dropped; returns whether they are being received.
    var onPromises: ([NSFilePromiseReceiver]) -> Bool = { _ in false }
    /// Whether promises are taken here; the AirDrop target takes files on disk only.
    var takesPromises = true
    /// Tells the view whether a drag it would take is over it, for its highlight.
    var onTargeted: (Bool) -> Void = { _ in }

    var types: [NSPasteboard.PasteboardType] {
        var types: [NSPasteboard.PasteboardType] = [.fileURL]
        if takesPromises {
            types += NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
        }
        return types
    }

    func accepts(_ info: NSDraggingInfo) -> Bool {
        isActive() && info.draggingSource == nil && info.draggingSourceOperationMask.contains(.copy)
            && info.draggingPasteboard.availableType(from: types) != nil
    }

    func entered(_ info: NSDraggingInfo) -> NSDragOperation {
        let takes = accepts(info)
        onTargeted(takes)
        return takes ? .copy : []
    }

    func exited() {
        onTargeted(false)
    }

    func perform(_ info: NSDraggingInfo) -> Bool {
        onTargeted(false)
        guard accepts(info) else { return false }
        let pasteboard = info.draggingPasteboard
        // Files on disk first, as bookmarks; promises only when the drag carries no file, so a
        // file is never copied when it could be linked.
        let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ?? []
        let urls = objects.compactMap { $0 as? URL }
        if !urls.isEmpty {
            // A remote file URL can otherwise be interpreted as a path on this Mac.
            return urls.allSatisfy(Self.isLocalFile) && isActive() && onFiles(urls)
        }
        guard takesPromises else { return false }
        let promises = (pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) ?? []).compactMap { $0 as? NSFilePromiseReceiver }
        return !promises.isEmpty && isActive() && onPromises(promises)
    }

    private static func isLocalFile(_ url: URL) -> Bool {
        let host = url.host()?.lowercased() ?? ""
        return url.isFileURL && (host.isEmpty || host == "localhost") && url.path.hasPrefix("/") && !url.path.contains("\0")
    }
}

/// A view that takes drops through a ShelfDropHandler. AppKit gives a drag to the deepest view
/// registered for it, so the Island's own views lose it when this one takes it; this view tells
/// the Island up the responder chain (`islandDrag…:`), so the tray stays open for the drop.
/// Its subviews fill it, kept at its bounds on every layout.
@MainActor
class ShelfDropTargetView: NSView {
    let dropHandler: ShelfDropHandler
    /// Whether a click on this view's empty space goes to the Island as its background click,
    /// which opens or closes the tray.
    var passesBackgroundClicks = false
    /// Whether the Island heard this view take the drag running now. Only a drag the view takes
    /// is reported: AppKit sends a refused one no exit or end, which would leave the tray waiting.
    private var toldIsland = false

    init(handler: ShelfDropHandler, frame: CGRect = .zero) {
        dropHandler = handler
        super.init(frame: frame)
        registerForDraggedTypes(handler.types)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func layout() {
        super.layout()
        for subview in subviews {
            subview.frame = bounds
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = dropHandler.entered(sender)
        if !operation.isEmpty, !toldIsland {
            toldIsland = true
            tellIsland(IslandMessage.dragEntered)
        }
        return operation
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        dropHandler.entered(sender)
    }

    override func draggingExited(_: NSDraggingInfo?) {
        dropHandler.exited()
        guard toldIsland else { return }
        toldIsland = false
        tellIsland(IslandMessage.dragExited)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropHandler.perform(sender)
    }

    override func draggingEnded(_: NSDraggingInfo) {
        dropHandler.exited()
        guard toldIsland else { return }
        toldIsland = false
        tellIsland(IslandMessage.dragEnded)
    }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    override func mouseUp(with event: NSEvent) {
        guard passesBackgroundClicks else { return super.mouseUp(with: event) }
        // Only a click released where it began, inside this view.
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        tellIsland(IslandMessage.backgroundTap)
    }

    override func mouseDown(with event: NSEvent) {
        guard passesBackgroundClicks else { return super.mouseDown(with: event) }
    }

    func tellIsland(_ message: Selector) {
        _ = tryToPerform(message, with: self)
    }
}
