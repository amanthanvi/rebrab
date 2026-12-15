//
//  MenuBarDisplayChangeEffects+Profile.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

extension MenuBarDisplayChangeEffects {
    /// Runs after startSettle, so the apply's layout waits for the settle and the settle's tail finds
    /// the apply pending instead of applying the profile a second time.
    func resolveDisplayProfile() async {
        let screens = NSScreen.screens
        let connected = Set(screens.compactMap { Bridging.getDisplayUUIDString(for: $0.displayID) })
        displayProfileSwitch.settle(
            displayUUID: Bridging.getActiveMenuBarDisplayUUID(),
            activeSpaceKey: SpaceInfo.activeSpace().persistentKey,
            connectedUUIDs: !screens.isEmpty && connected.count == screens.count ? connected : nil,
            on: profiles
        )
    }
}
