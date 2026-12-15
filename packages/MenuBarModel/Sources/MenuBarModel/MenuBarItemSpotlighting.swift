//
//  MenuBarItemSpotlighting.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

/// Outlines the real menu bar item that a tile in Rebrab's own UI stands for, so people can find it.
///
/// An item is named by its identity (`MenuBarItem.uniqueIdentifier`), not its title: two apps' first items are both
/// "Item-0". Only an item drawn on a display's menu bar now is outlined; one that is hidden, overflowed or stranded is
/// refused, and one outline is up at a time.
@MainActor
public protocol MenuBarItemSpotlighting: AnyObject {
    /// Whether the platform surface exists on this system.
    var isSupported: Bool { get }

    /// Turns the item's outline on or off. Only the item that lit it puts it out, so a late release from a tile the pointer
    /// left never turns off the next tile's outline. Pair every true with a false, or call `clearSpotlight()`.
    /// - Returns: false when the item can't be outlined: it isn't drawn now, or its frame isn't on a menu bar.
    @discardableResult
    func setItemSpotlighted(_ spotlighted: Bool, forItemIdentifier identifier: String) async -> Bool

    /// Puts out whatever is outlined, whoever lit it, as when Layout closes or Search does.
    func clearSpotlight()
}
