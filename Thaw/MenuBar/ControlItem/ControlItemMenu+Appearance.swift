//
//  ControlItemMenu+Appearance.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

extension ControlItemMenuController {
    /// Opens the appearance editor through the method the Option-right-click menu's Edit Appearance… calls. Tests
    /// replace it, since the real editor would open its popover on the screen.
    @TaskLocal static var appearanceEditorOpener: @MainActor @Sendable (AppState) -> Void = {
        $0.menuBarManager.showAppearanceEditorPanel()
    }

    /// "Edit Menu Bar Appearance…", among the settings entries (STY-017). It has no gate: the editor is there whenever
    /// this menu is. Reduced mode never builds the menu, and the editor hangs from the screen the menu opened on.
    func appearanceEditorItem() -> NSMenuItem {
        let item = NSMenuItem(
            title: String(localized: "Edit Menu Bar Appearance…", comment: "Rebrab icon menu entry that opens the menu bar appearance editor"),
            action: #selector(openAppearanceEditor(_:)),
            keyEquivalent: ""
        )
        item.target = self
        return item
    }

    @objc func openAppearanceEditor(_: NSMenuItem) {
        guard let appState else { return }
        Self.appearanceEditorOpener(appState)
    }
}
