//
//  Defaults+General.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

nonisolated extension Defaults.DefaultValue {
    static let showThawIcon = true
    static let thawIcon = ControlItemImageSet.defaultThawIcon
    static let customThawIconIsTemplate = false
    static let simpleMode = false
    static let showSettingDescriptions = true
    static let simpleModeShowsPreview = true
    /// On, as Thaw 3 has always behaved: Settings makes Thaw a regular app.
    static let showDockIconWithSettings = true
    static let showNotifications = true
    static let roundScreenCorners = false
    static let screenCornerRadius = 10.0
    /// On: a switch to a profile shows its name on the HUD (PRF-022).
    static let confirmProfileSwitches = true
}

nonisolated extension Defaults {
    /// The registered defaults for DefaultValue's general settings.
    ///
    /// `settingsAppearance` is not registered, so its first read can tell it is unset and migrate.
    static var generalRegistrations: [Key: Any] {
        [
            .showThawIcon: DefaultValue.showThawIcon,
            .showDockIconWithSettings: DefaultValue.showDockIconWithSettings,
            .showNotifications: DefaultValue.showNotifications,
            .customThawIconIsTemplate: DefaultValue.customThawIconIsTemplate,
            .simpleMode: DefaultValue.simpleMode,
            .confirmProfileSwitches: DefaultValue.confirmProfileSwitches,
            .showSettingDescriptions: DefaultValue.showSettingDescriptions,
            .simpleModeShowsPreview: DefaultValue.simpleModeShowsPreview,
            .roundScreenCorners: DefaultValue.roundScreenCorners,
            .screenCornerRadius: DefaultValue.screenCornerRadius,
        ]
    }
}
