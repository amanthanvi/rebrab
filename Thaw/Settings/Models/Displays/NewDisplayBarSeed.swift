//
//  NewDisplayBarSeed.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// What a display Rebrab sees for the first time starts with, when "Only on displays with a notch" is on (MB-SB-002).
///
/// The rule restricts the template and never widens it: a new display gets the Rebrab Bar only if the template has it on
/// and the display has a notch. Everything else in the seed stays the template's. A display that already has an entry is
/// never touched, so a switch the user set by hand survives, and turning the rule on or off re-seeds nothing.
nonisolated enum NewDisplayBarSeed {
    /// The facts about one connected screen that capturing it needs: its identity, name and whether it has a notch.
    struct Screen: Equatable {
        let uuid: String
        let name: String
        let hasNotch: Bool
    }

    /// The screens macOS names, as the display manager captures them. A screen with an empty name is left out: that can
    /// happen for a mirrored slave or briefly while a display wakes, and it would add an anonymous row to the Displays pane.
    @MainActor
    static func connectedScreens() -> [Screen] {
        NSScreen.managedScreens.compactMap { screen in
            guard let uuid = Bridging.getDisplayUUIDString(for: screen.displayID) else { return nil }
            let name = screen.localizedName.trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : Screen(uuid: uuid, name: name, hasNotch: screen.hasNotch)
        }
    }

    /// The Bar switch a new display starts with.
    static func useThawBar(onlyOnNotched: Bool, hasNotch: Bool, template: Bool) -> Bool {
        onlyOnNotched ? (template && hasNotch) : template
    }

    /// Whether the Template tab offers the switch: under the restriction it does nothing while the template's Bar is off.
    static func offersSwitch(templateUsesThawBar: Bool) -> Bool {
        templateUsesThawBar
    }

    /// Whether the user asked for the Bar only on notched displays, as the given settings store has it.
    static func isOn(in store: UserDefaults) -> Bool {
        store.bool(forKey: Defaults.Key.useThawBarOnlyOnNotchedDisplay.rawValue)
    }

    /// The configurations with an entry added for each screen that has none, copied from the template with its Bar switch
    /// decided by the rule. Every existing entry comes back as it was.
    static func seeded(
        _ configurations: [String: DisplayThawBarConfiguration],
        screens: [Screen],
        template: DisplayThawBarConfiguration,
        onlyOnNotched: Bool
    ) -> [String: DisplayThawBarConfiguration] {
        var result = configurations
        for screen in screens where result[screen.uuid] == nil {
            let useBar = useThawBar(onlyOnNotched: onlyOnNotched, hasNotch: screen.hasNotch, template: template.useThawBar)
            result[screen.uuid] = template.withUseThawBar(useBar)
        }
        return result
    }
}
