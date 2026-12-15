//
//  IslandMessage.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The messages a module's AppKit views send the Island up the responder chain, with
/// `tryToPerform(_:with:)`. The Island's hosting view answers each one; a module never imports
/// the Island.
public enum IslandMessage {
    /// A drag a module's drop view accepted came over it: the tray stays open for the drag.
    public static let dragEntered = Selector(("islandDragEntered:"))
    /// That drag left the drop view.
    public static let dragExited = Selector(("islandDragExited:"))
    /// That drag, or a drag out of a module's view, ended.
    public static let dragEnded = Selector(("islandDragEnded:"))
    /// A click on a page's empty space, which opens or closes the tray as the background does.
    public static let backgroundTap = Selector(("islandBackgroundTap:"))
    /// A module's child window (a popover, Quick Look) went: the tray looks at the pointer again.
    public static let recheckPointer = Selector(("islandRecheckPointer:"))

    public static let all = [dragEntered, dragExited, dragEnded, backgroundTap, recheckPointer]
}
