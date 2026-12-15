//
//  AppState+Spotlight.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

extension AppState {
    /// Gives the presentation controller what it reads from the app. The item spotlight gets the items drawn on a menu bar now,
    /// by identity and with the frames MenuBarAgent's bar read gives them: the walk lists more than that, so SpotlightSource keeps
    /// only what the bar read places on the bar and nothing says is concealed, parked or off a drawn bar. Every input is read each time it is
    /// asked, so the answer follows the bar: the bar's walk runs off the main actor and the rest on it. The outline is at the
    /// frame the bar read gives, and a display whose bar isn't positively drawn gets none. The hide check gets whether a menu
    /// bar menu of a third-party item is open.
    func installPresentationInputs() {
        let store = MechanismPositionStore(mechanism: .shared)
        MenuBarPresentationProvider.setDrawnItems { [weak self] in
            guard let self else { return nil }
            let items = itemManager.onScreenItemSnapshot.items
            let drawnOnBar = await store.drawnFrames(among: items, peers: items)
            let drawnScreens = NSScreen.screens.filter { $0.isSystemMenuBarDrawn() == true }
            return SpotlightSource.drawnItems(
                items,
                concealed: menuBarManager.sectionController.effectivelyConcealedIdentifiers,
                notShown: itemManager.itemsNotShownOnBarTags,
                drawnOnBar: drawnOnBar,
                drawnBars: drawnScreens.map { CGDisplayBounds($0.displayID) }
            )
        }
        MenuBarPresentationProvider.setMenuOpen { [weak self] in
            await self?.itemManager.menuOpenMonitor.isAnyMenuOpen() ?? false
        }
    }
}
