//
//  WidgetsSettings.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Combine
import Foundation
import Observation

/// Model for the Widgets page's settings.
@MainActor
@Observable
final class WidgetsSettings: SettingsURIHandling {
    /// Replaces Thaw's status menu with a panel; disabled secondary clicks use NSMenu.
    var enableControlItemPanel = Defaults.DefaultValue.enableControlItemPanel {
        didSet {
            guard oldValue != enableControlItemPanel else { return }
            Defaults.set(enableControlItemPanel, forKey: .enableControlItemPanel)
        }
    }

    /// Where the switch is saved: in Rebrab's own defaults, which the Widgets module only reads.
    static let networkAccessKey = "WidgetsNetworkAccess"

    /// Lets the URL request source of a widget go online. Off until you turn it on.
    var widgetsNetworkAccess = false {
        didSet {
            guard oldValue != widgetsNetworkAccess else { return }
            Defaults.store.set(widgetsNetworkAccess, forKey: Self.networkAccessKey)
        }
    }

    @ObservationIgnored
    private var settingsURIChanges: AnyCancellable?

    func performSetup() {
        loadInitialState()
        settingsURIChanges = subscribeToSettingsURIChanges()
    }

    func loadInitialState() {
        Defaults.ifPresent(key: .enableControlItemPanel, assign: &enableControlItemPanel)
        widgetsNetworkAccess = Defaults.store.bool(forKey: Self.networkAccessKey)
    }

    private static let uriBoolKeys: [String: ReferenceWritableKeyPath<WidgetsSettings, Bool>] = [
        "enableControlItemPanel": \.enableControlItemPanel,
    ]

    func handleExternalSettingsChange(_ notification: Notification) {
        applySettingsURIChange(notification, bools: Self.uriBoolKeys)
    }
}
