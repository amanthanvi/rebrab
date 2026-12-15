//
//  ControlItemMenu+Notch.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

extension ControlItemMenuController {
    /// One item per command the running notch modules offer, after a separator; nothing
    /// while the suite is off.
    func addNotchCommands(to menu: NSMenu, appState: AppState) {
        let commands = appState.notchSuite.menuCommands
        guard !commands.isEmpty else { return }
        menu.addItem(.separator())
        for command in commands {
            let item = NSMenuItem(title: command.title, action: #selector(performNotchCommand(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = command.id
            menu.addItem(item)
        }
    }

    /// Looked up again by ID, so a module that stopped while the menu was open runs nothing.
    @objc func performNotchCommand(_ menuItem: NSMenuItem) {
        guard let id = menuItem.representedObject as? String, let appState else { return }
        appState.notchSuite.menuCommands.first { $0.id == id }?.perform()
    }
}
