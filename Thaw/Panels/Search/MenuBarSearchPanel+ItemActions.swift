//
//  MenuBarSearchPanel+ItemActions.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

struct SearchItemActionsTracking {
    let menu: NSMenu
    let showing: UInt64
}

extension MenuBarSearchPanel: NSMenuDelegate {
    /// The action callback may run after AppKit's menuDidClose, within the same popup turn.
    func presentItemActions() {
        guard let appState, let anchor = itemActionsAnchor, let item = selectedItem,
              let showing = activationState.showing
        else { return }
        let menu = MenuBarSearchItemActions.menu(
            for: item,
            appState: appState,
            activate: { [weak self] action in
                guard let self, activationState.showing == showing else { return }
                activate(item, as: action)
            },
            openSettings: { [weak self] in
                guard let self, activationState.showing == showing else { return }
                close()
                MenuBarSearchItemActions.openSettings(appState: appState)
            }
        )
        menu.delegate = self
        itemActionsTracking.append(SearchItemActionsTracking(menu: menu, showing: showing))
        activationEnvironment.popUp(menu, anchor)
        finishTrackingItemActions(menu)
    }

    func menuDidClose(_ menu: NSMenu) {
        guard !itemActionsTracking.contains(where: { $0.menu === menu }), !isPresentingItemActions else { return }
        if !activationEnvironment.isKeyWindow(self) { close() }
    }

    private func finishTrackingItemActions(_ menu: NSMenu) {
        guard let index = itemActionsTracking.firstIndex(where: { $0.menu === menu }) else { return }
        let tracking = itemActionsTracking.remove(at: index)
        guard activationState.showing == tracking.showing, !isPresentingItemActions else { return }
        if !activationEnvironment.isKeyWindow(self) { close() }
    }
}
