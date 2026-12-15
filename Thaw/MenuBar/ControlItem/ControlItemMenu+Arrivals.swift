//
//  ControlItemMenu+Arrivals.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

extension ControlItemMenuController {
    /// "New icons waiting…" on top, after a separator, while MB-SEC-042's questions wait: the prompt, after a dismissal has
    /// handed the icon's clicks back. Nothing when nothing waits.
    func addArrivalItem(to menu: NSMenu, appState: AppState) {
        let triage = appState.menuBarManager.newIconFollower.triage
        triage.tidy()
        guard triage.isWaiting else { return }
        let item = NSMenuItem(
            title: String(localized: "New icons waiting…", comment: "Opens the prompt that asks where a new app's icons go"),
            action: #selector(openArrivalPrompt(_:)),
            keyEquivalent: ""
        )
        item.target = self
        menu.addItem(item)
        menu.addItem(.separator())
    }

    @objc func openArrivalPrompt(_: NSMenuItem) {
        appState?.menuBarManager.newIconFollower.prompt.openFromMenu()
    }
}
