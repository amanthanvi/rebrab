//
//  LayoutBarItemMenu+Spacer.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import ThawUI

/// A spacer's tile edits and removes that spacer where it is (GRP-010), as Layout › Spacers' row does.
extension LayoutBarItemMenu {
    /// Edit Spacer… and Remove Spacer, then a separator before the item's other entries. Simple Mode's Settings has no
    /// Layout page, so there Edit isn't offered: it would open a page without the spacer's row. The menu keeps the id it was
    /// built for, so a menu left open while its spacer goes away removes and opens nothing.
    static func addSpacerEntries(to menu: NSMenu, spacer id: UUID, appState: AppState, presentationID: UUID? = nil) {
        func stillEditable() -> Bool {
            appState.spacerManager.canEdit && appState.menuBarManager.layoutHold == nil
                && !appState.menuBarManager.revealGate.isScreened(MenuBarSpacer.identifier(for: id), for: presentationID)
        }
        guard stillEditable() else { return }
        if !appState.settings.general.simpleMode {
            menu.addItem(ClosureMenuItem(title: String(localized: "Edit Spacer…")) {
                guard stillEditable(), !appState.settings.general.simpleMode,
                      requestSpacerRow(id, spacers: appState.spacerManager, navigationState: appState.navigationState)
                else { return }
                appState.activate(withPolicy: appState.userWindowActivationPolicy)
                appState.openWindow(.settings)
            })
        }
        // The row's trash button's own path, so Undo puts the spacer back where it was.
        menu.addItem(ClosureMenuItem(title: MenuBarSpacerManager.removeActionName) {
            guard stillEditable() else { return }
            appState.spacerManager.removeSpacer(id: id, undoManager: appState.layoutUndo)
        })
        menu.addItem(.separator())
    }

    /// Asks Settings for Layout's Spacers tab, scrolled to this spacer's row. Settings ends a search it shows first
    /// (`SearchModel.endSearch(forRowRequest:)`), or its results would keep the detail column and take the scroll.
    /// Whether it asked: a menu left open while its spacer went away asks for nothing, and leaves a search alone.
    static func requestSpacerRow(_ id: UUID, spacers: MenuBarSpacerManager, navigationState: AppNavigationState) -> Bool {
        guard spacers.spacers.contains(where: { $0.id == id }) else { return false }
        SettingsSearchNavigation.selectSidebarPane(.menuBarLayout, navigationState: navigationState)
        navigationState.requestedSettingsDisclosure = .layoutSpacers
        navigationState.requestedSettingsRow = MenuBarSpacer.rowID(id)
        return true
    }
}

extension MenuBarSpacer {
    /// The scroll id of the spacer's row in Layout › Spacers. Not a search entry: search finds the Spacers list as a whole.
    nonisolated static func rowID(_ id: UUID) -> String {
        "layout.spacer.\(id.uuidString)"
    }
}
