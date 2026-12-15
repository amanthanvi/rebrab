//
//  AppDelegate+Zen.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension AppDelegate {
    /// Runs a `rebrab://` action link, which any sender may open, as the hotkey does, unless Zen Mode refuses it because
    /// it would show or list hidden items (MB-REV-016). Hiding and closing still run.
    func performLinkAction(_ action: SettingsURIAction) {
        let wouldOpen = ZenTriggerRefusal.linkWouldOpen(action, appState: appState)
        guard !ZenTriggerRefusal.refusesNow(.link(action), wouldOpen: wouldOpen, appState: appState) else { return }
        action.hotkeyAction?.perform(appState: appState)
    }
}
