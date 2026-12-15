//
//  IslandDrag.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// What a drag over one of the Island's windows tells the unit.
enum IslandDrag {
    case entered
    /// The drag left a view; it may only have moved on to another view of the panel.
    case exited
    /// The drag is over: dropped or cancelled.
    case ended
}

/// The drag types the Island takes while a module accepts drops: files, URLs, and the file
/// promises apps like Photos and Mail offer instead of files.
let islandDraggedTypes: [NSPasteboard.PasteboardType] =
    [.fileURL, .URL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

/// Whether a drag event ends the drag the tray opened for. Pure, for tests.
enum IslandDragRules {
    /// An exit with the pointer still over the panel is the drag moving on to one of its views
    /// (a module's drop target); only an exit outside it, or the drag's end, ends the drag.
    static func endsDrag(_ drag: IslandDrag, pointerInsidePanel: Bool) -> Bool {
        switch drag {
        case .entered: false
        case .exited: !pointerInsidePanel
        case .ended: true
        }
    }
}
