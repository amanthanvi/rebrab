//
//  MenuBarDisplayChangeEffects+Profile.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

extension MenuBarDisplayChangeEffects {
    /// Runs after startSettle, so the apply's layout waits for the settle and the settle's tail finds
    /// the apply pending instead of applying the profile a second time.
    func resolveDisplayProfile() async {
        guard !Task.isCancelled else { return }
        let place = profiles.place()
        displayProfileSwitch.settle(
            displayUUID: place.displayUUID,
            activeSpaceKey: place.spaceKey,
            connectedUUIDs: profiles.connectedDisplaySet()?.identifiers,
            on: profiles
        )
        displayProfileSwitch.ownerWatcher?.profileOwnerSettled()
    }
}
