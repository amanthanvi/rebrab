//
//  MenuBarManager+ContextMenu.swift
//  Project: Rebrab
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import ThawUI

extension MenuBarManager {
    // MARK: - Context Menu

    /// Right-click menu for Thaw controls.
    /// - Parameter point: Where to place the menu, in screen coordinates.
    func showSecondaryContextMenu(at point: CGPoint) {
        let menu = NSMenu(title: "\(Constants.displayName)")

        addZenExit(to: menu)
        // Reserve symbols for common actions, file locations, or devices; both editors qualify.
        // ControlItemMenuController uses the same rule for left-click menus.
        let editAppearanceItem = contextMenuItem(
            title: String(localized: "Edit Appearance…"),
            action: #selector(showAppearanceEditorPanel),
            symbolName: "swatchpalette",
            accessibilityDescription: String(localized: "Edit Appearance")
        )
        menu.addItem(editAppearanceItem)

        let editLayoutItem = contextMenuItem(
            title: String(localized: "Edit Layout…"),
            action: #selector(showLayoutEditorPanel),
            symbolName: "rectangle.topthird.inset.filled",
            accessibilityDescription: String(localized: "Edit Layout")
        )
        menu.addItem(editLayoutItem)

        if let profilesItem = makeProfilesMenuItem() {
            menu.addItem(.separator())
            menu.addItem(profilesItem)
        }

        menu.addItem(.separator())

        // Standard lifecycle actions stay text-only, matching native menus.
        // Leave Settings untargeted so the responder chain reaches the app delegate.
        let settingsItem = contextMenuItem(
            title: String(localized: "Settings…"),
            action: #selector(AppDelegate.openSettingsWindow),
            accessibilityDescription: String(localized: "Settings"),
            keyEquivalent: ",",
            targetsSelf: false
        )
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = contextMenuItem(
            title: String(localized: "Quit \(Constants.displayName)"),
            action: #selector(quitFromSecondaryContextMenu),
            accessibilityDescription: String(localized: "Quit"),
            keyEquivalent: "q",
            modifiers: .command
        )
        menu.addItem(MenuBarControlSession.shared.restoreMenuItem())
        menu.addItem(quitItem)

        // Option replaces Quit with Restart using the same key equivalent.
        let restartItem = contextMenuItem(
            title: String(localized: "Restart \(Constants.displayName)"),
            action: #selector(restartFromSecondaryContextMenu),
            accessibilityDescription: String(localized: "Restart"),
            keyEquivalent: "q",
            modifiers: [.command, .option]
        )
        restartItem.isAlternate = true
        menu.addItem(restartItem)

        menu.popUp(positioning: nil, at: point, in: nil)
    }

    private func addZenExit(to menu: NSMenu) {
        if isZenModeActive {
            menu.addItem(contextMenuItem(
                title: String(localized: "Leave Zen Mode"),
                action: #selector(leaveZenFromMenu),
                accessibilityDescription: String(localized: "Leave Zen Mode")
            ))
            menu.addItem(.separator())
        }
    }

    /// Defaults to this manager; use targetsSelf: false for responder-chain actions.
    /// Symbols are optional because most menu items should stay text-only.
    private func contextMenuItem(
        title: String,
        action: Selector,
        symbolName: String? = nil,
        accessibilityDescription: String,
        keyEquivalent: String = "",
        modifiers: NSEvent.ModifierFlags? = nil,
        targetsSelf: Bool = true
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        if let modifiers {
            item.keyEquivalentModifierMask = modifiers
        }
        if targetsSelf {
            item.target = self
        }
        if let symbolName {
            item.setSymbolImage(systemName: symbolName, accessibilityDescription: accessibilityDescription)
        }
        return item
    }

    /// Checks the active profile; returns nil when no profiles exist.
    private func makeProfilesMenuItem() -> NSMenuItem? {
        guard let appState, appState.profilesFeature.isOn, !appState.profileManager.profiles.isEmpty else {
            return nil
        }

        // Profiles lists named destinations rather than one common action; keep parent and entries text-only.
        let profilesItem = NSMenuItem(
            title: String(localized: "Profiles"),
            action: nil,
            keyEquivalent: ""
        )

        let submenu = NSMenu()
        for metadata in appState.profileManager.profiles {
            let item = NSMenuItem(
                title: metadata.name,
                action: #selector(applyProfileFromMenu(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = metadata.id
            if metadata.id == appState.profileManager.activeProfileID {
                item.state = .on
            }
            submenu.addItem(item)
        }
        profilesItem.submenu = submenu

        return profilesItem
    }

    @objc private func quitFromSecondaryContextMenu() {
        // popUp tracks in a nested run loop inside a MainActor task; defer termination to default mode after both unwind.
        // This lets the termination wait loop drain applicationShouldTerminate's restore and timeout tasks.
        ApplicationTermination.request()
    }

    @objc private func restartFromSecondaryContextMenu() {
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                self?.appState?.restartSelf()
            }
        }
    }

    @objc private func applyProfileFromMenu(_ menuItem: NSMenuItem) {
        guard
            let profileID = menuItem.representedObject as? UUID,
            let appState,
            appState.profileManager.layoutTask == nil,
            profileID != appState.profileManager.activeProfileID
        else { return }
        Task {
            do {
                try appState.profileManager.switchToProfile(id: profileID, on: appState)
            } catch {
                // The menu is gone; report failure like the Profiles pane so the pick does not appear successful.
                DiagLog(category: "MenuBarManager").error("Failed to apply profile: \(DiagnosticLogger.errorCode(error))")
                NSAlert(error: error).runModal()
            }
        }
    }
}
