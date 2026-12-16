//
//  NotchTestDrag.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// A synthetic drag on a private pasteboard. Nothing is posted to an app or the general clipboard.
@MainActor
public final class NotchTestDrag: NSObject, NSDraggingInfo {
    public let draggingPasteboard = NSPasteboard(name: NSPasteboard.Name("NotchTestDrag.\(UUID().uuidString)"))
    public var draggingSource: Any?
    public var draggingSourceOperationMask: NSDragOperation = .copy
    public weak var draggingDestinationWindow: NSWindow?
    public var draggingLocation = NSPoint.zero
    public var draggingSequenceNumber = 1
    public var draggingFormation = NSDraggingFormation.default
    public var animatesToDestination = false
    public var numberOfValidItemsForDrop = 1
    public var draggedImageLocation: NSPoint { draggingLocation }
    nonisolated public var draggedImage: NSImage? { nil }
    public var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    isolated deinit {
        draggingPasteboard.releaseGlobally()
    }

    public func slideDraggedImage(to _: NSPoint) {}
    public func resetSpringLoading() {}

    public func enumerateDraggingItems(
        options _: NSDraggingItemEnumerationOptions = [],
        for _: NSView?,
        classes _: [AnyClass],
        searchOptions _: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using _: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}
