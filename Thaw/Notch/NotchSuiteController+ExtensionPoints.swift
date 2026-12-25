//
//  NotchSuiteController+ExtensionPoints.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI

extension NotchSuiteController {
    /// The Widgets page when a side has a widget, then the running modules' pages, in the
    /// user's order, then "Under the notch" (NS-SURF-019) when it's on: last, so it's the
    /// first page only when it's the only one.
    var trayPages: [NotchTrayPage] {
        (widgetsPage.map { [$0] } ?? []) + orderedModules.compactMap { running[$0]?.trayPage }
            + (underTheNotchPage.map { [$0] } ?? [])
    }

    /// Offer actual destinations, including configured widgets. The folded-items
    /// page is display-specific and never overrides the other displays' default.
    var defaultPageChoices: [NotchTrayPage] {
        trayPages.filter { $0.id != UnderTheNotchRules.pageID }
    }

    /// The first running module, in the user's order, that takes drops: a drag opens the tray on
    /// its page.
    var dropPage: ModuleID? {
        orderedModules.first { running[$0].map { type(of: $0).acceptsDrops } == true }
    }

    // MARK: Extension points

    /// The suite's own action, keyed apart from every module's.
    static let openTrayActionKey = "suite.openTray"

    /// Opens or closes the tray from the keyboard or Rebrab's menu, with no shortcut by default.
    private var openTrayAction: NotchHotkeyAction {
        NotchHotkeyAction(id: "openTray", title: String(localized: "Open Notch Tray")) { [weak self] in
            self?.toggleTray()
        }
    }

    /// The suite's action while it runs, then every running module's, each keyed
    /// `<module>.<action>` so two modules' actions never collide in the saved bindings.
    var hotkeyActions: [(key: String, action: NotchHotkeyAction)] {
        guard isRunning else { return [] }
        return [(key: Self.openTrayActionKey, action: openTrayAction)] + orderedModules.flatMap { id in
            (running[id]?.hotkeyActions ?? []).map { (key: "\(id.rawValue).\($0.id)", action: $0) }
        }
    }

    /// The shortcut for one action, by its key, for its recorder in the Notch pane.
    func hotkey(forKey key: String) -> Hotkey? {
        hotkeys[key]
    }

    /// Runs the action a notch shortcut is bound to.
    func performHotkey(_ hotkey: Hotkey) {
        guard let key = hotkeyActionMap[ObjectIdentifier(hotkey)] else { return }
        hotkeyActions.first { $0.key == key }?.action.perform()
    }

    /// The suite's command while it runs, then every running module's, for Rebrab's menu and
    /// Quick Search, with IDs keyed `<module>.<command>`.
    var menuCommands: [NotchHotkeyAction] {
        guard isRunning else { return [] }
        let open = NotchHotkeyAction(id: Self.openTrayActionKey, title: openTrayAction.title, perform: openTrayAction.perform)
        return [open] + orderedModules.flatMap { id in
            (running[id]?.menuCommands ?? []).map { command in
                NotchHotkeyAction(id: "\(id.rawValue).\(command.id)", title: command.title, perform: command.perform)
            }
        }
    }

    /// Every running module's Quick Search scopes.
    var searchProviders: [any NotchSearchProvider] {
        orderedModules.flatMap { running[$0]?.searchProviders ?? [] }
    }

    /// Every offered module's acknowledgement, on or off: the code ships either way. Read from
    /// the module types, so nothing is made.
    static func acknowledgements() -> [NotchAcknowledgement] {
        NotchModuleRegistry.offered.compactMap { $0.type.acknowledgement }
    }

    /// Rebuilds the shortcuts when the running modules changed, and only then, so a
    /// recorder on screen keeps the Hotkey it is bound to.
    func rebuildHotkeysIfNeeded() {
        let modules = isRunning ? Set(running.keys).union([ModuleID(rawValue: Self.openTrayActionKey)]) : []
        guard modules != hotkeyModules else { return }
        hotkeyModules = modules
        for hotkey in hotkeys.values {
            hotkey.disable()
        }
        hotkeys.removeAll()
        hotkeyActionMap.removeAll()
        guard let appState else { return }
        let store = HotkeyBindingStore.notch
        let saved = store.rawBindings()
        for (key, _) in hotkeyActions {
            let hotkey = Hotkey(action: .notchModuleAction, owner: HotkeyOwner(kind: .notch, id: key))
            hotkey.performSetup(with: appState)
            if let data = saved[key], let combination = try? HotkeyBindingStore.combination(from: data) {
                hotkey.keyCombination = combination
            }
            hotkeyActionMap[ObjectIdentifier(hotkey)] = key
            hotkey.keyCombinationDidChange = { [weak hotkey] in
                try? store.set(hotkey?.keyCombination, for: key)
            }
            hotkeys[key] = hotkey
        }
    }
}
