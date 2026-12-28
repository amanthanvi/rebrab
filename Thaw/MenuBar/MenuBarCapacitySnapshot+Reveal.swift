//
//  MenuBarCapacitySnapshot+Reveal.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

extension MenuBarCapacitySnapshot {
    /// The room a reveal on screen has, from cached geometry only (M2 S3): the item cache, the section controller's
    /// cached overflow answer and the cached application menu frame. A reveal makes no Accessibility query.
    @MainActor
    static func forReveal(on screen: NSScreen, appState: AppState) -> Self {
        capture(
            on: screen,
            items: appState.itemManager.managedItems,
            overflowControlBounds: appState.menuBarManager.sectionController.nativeOverflowControlBounds(on: screen.displayID),
            reservedBounds: appState.notchSuite.reservedBounds(on: screen.displayID),
            cachedGeometryOnly: true
        )
    }
}
