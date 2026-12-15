//
//  AppDelegate+Reopen.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension AppDelegate {
    /// Opening the app again is how someone whose icon macOS hasn't shown (a full menu bar: #126) gets in, and so is it for one whose icon macOS keeps undrawn. Settings opens on the
    /// page that says why: Layout, which carries the notice, unless Simple Mode's one page does.
    func openSettingsWindowForReopen() {
        if Self.reopensOnLayout(registration: appState.itemManager.controlRegistration, simpleMode: appState.settings.general.simpleMode) {
            appState.navigationState.settingsNavigationIdentifier = .menuBarLayout
        }
        openSettingsWindow()
    }

    static func reopensOnLayout(registration: ControlRegistration?, simpleMode: Bool) -> Bool {
        !simpleMode && (registration == .absent || registration == .folded || registration == .parked)
    }
}
