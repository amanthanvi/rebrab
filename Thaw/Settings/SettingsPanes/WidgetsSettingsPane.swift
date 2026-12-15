//
//  WidgetsSettingsPane.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawModuleKit
import ThawUI

/// Small things that show you something at a glance: the widgets you build and the widget icon,
/// which run in the Widgets module, and the panel behind Thaw's icon. The page leaves
/// the sidebar with the module, but the panel keeps following its own setting.
struct WidgetsSettingsPane: View {
    @Bindable var settings: WidgetsSettings

    var body: some View {
        ThawForm {
            ThawSection {
                ModuleOpenRow(
                    module: .widgets,
                    title: "Widgets",
                    detail: "Build menu bar items from readings, logic and outputs with no code, and one icon that combines battery, Wi-Fi and other readings. They run in Rebrab Widgets, a module that comes with \(Constants.displayName). Each widget is its own item: move it in Layout, hide it, or switch it off in the list."
                )
            }

            ThawSection("Web requests") {
                WidgetsNetworkRow(settings: settings)
            }

            ThawSection("\(Constants.displayName)'s menu and icon") {
                enableControlItemPanel
            }
        }
    }

    /// The status menu as a panel. Alpha: it carries only the commands with a
    /// state worth seeing, so the menu is still the complete list.
    private var enableControlItemPanel: some View {
        Toggle(isOn: $settings.enableControlItemPanel) {
            HStack(spacing: ThawSpacing.compact) {
                Text("Panel instead of the status menu")
                    .settingsSearchAnchor("lab.enableControlItemPanel")
                ThawBadge.alpha
            }
        }
        .annotation(
            "Right-click \(Constants.displayName)’s icon to get a panel of controls instead of a menu of text.",
            more: "The panel shows the sections, Zen Mode, the active profile and the Swap Bar. Everything else stays in the menu, which comes back when this is off."
        )
    }
}
