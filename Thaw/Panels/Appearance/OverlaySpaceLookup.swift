//
//  OverlaySpaceLookup.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// Which Space a screen shows, as the appearance overlay needs it to pick its level and visibility.
@MainActor
enum OverlaySpaceLookup {
    static func isFullscreenSpace(on screen: NSScreen) -> Bool {
        guard let spaceID = currentSpaceID(on: screen) else { return false }
        return Bridging.isSpaceFullscreen(spaceID)
    }

    static func currentSpaceID(on screen: NSScreen) -> CGSSpaceID? {
        let space = Bridging.getCurrentSpaceID(for: screen.displayID)
        if let space, space != 0 { return space }
        return resolvedSpaceID(
            displaySpace: space,
            activeSpace: Bridging.getActiveSpaceID(),
            ownsActiveMenuBar: screen == NSScreen.activeMenuBarScreenOrMain
        )
    }

    /// The per-display query can stop answering; the screen with the active menu bar then shows the active Space.
    static nonisolated func resolvedSpaceID(
        displaySpace: CGSSpaceID?,
        activeSpace: CGSSpaceID,
        ownsActiveMenuBar: Bool
    ) -> CGSSpaceID? {
        if let displaySpace, displaySpace != 0 {
            return displaySpace
        }
        guard ownsActiveMenuBar, activeSpace != 0 else { return nil }
        return activeSpace
    }
}
