//
//  ControlItemMenu+Access.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

extension ControlItemMenuController {
    /// What waits on top of the menu: new icons (ControlItemMenu+Arrivals), then Accessibility gone.
    func addNotices(to menu: NSMenu, appState: AppState) {
        addArrivalItem(to: menu, appState: appState)
        // Only a running engine needs it; read live as the menu is built, never the value held since launch (ONB-016).
        guard appState.itemManager.appState != nil else { return }
        accessItems(trusted: Self.trustOverride ?? AXHelpers.isProcessTrusted()).forEach(menu.addItem)
    }

    /// Tests: the trust read addNotices uses instead of the system's.
    @TaskLocal static var trustOverride: Bool?

    /// Without Accessibility: a line that says so, and the way to Rebrab's Privacy settings. Nothing while trusted.
    func accessItems(trusted: Bool) -> [NSMenuItem] {
        guard !trusted else { return [] }
        let line = NSMenuItem(
            title: String(localized: "Accessibility is off", comment: "Rebrab's menu, while Accessibility was turned off"),
            action: nil,
            keyEquivalent: ""
        )
        line.isEnabled = false
        let open = NSMenuItem(
            title: String(localized: "Open Privacy Settings…", comment: "Opens Rebrab's Privacy settings, where Accessibility can be turned on again"),
            action: #selector(openPrivacySettings(_:)),
            keyEquivalent: ""
        )
        open.target = self
        return [line, open, .separator()]
    }

    @objc func openPrivacySettings(_: NSMenuItem) {
        appState?.navigationState.settingsNavigationIdentifier = .privacy
        LiveApp.delegate?.openSettingsWindow()
    }
}
