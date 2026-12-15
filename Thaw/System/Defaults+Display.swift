//
//  Defaults+Display.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Per-display settings and the menu bar's spacing and appearance.
nonisolated extension Defaults.DefaultValue {
    static let hotkeys: [String: Data]? = nil
    static let menuBarAppearanceConfigurationV2 = MenuBarAppearanceConfigurationV2.defaultConfiguration
    static let displayThawBarConfigurations: [String: DisplayThawBarConfiguration] = [:]
    static let globalDisplayConfiguration: DisplayThawBarConfiguration = .defaultConfiguration
    static let confirmSpacingRelaunch = true
    static let unconfirmedSpacingProfileScope: SpacingProfileSaveScope = .activeProfile
    static let spacingApplyMode: SpacingApplyMode = .relaunchApps
    static let showEveryItemOnWideDisplays = false
    static let wideDisplayMinimumWidth: Double = 2560
}

nonisolated extension Defaults {
    /// The registered defaults for DefaultValue's display and spacing settings.
    static var displayRegistrations: [Key: Any] {
        [
            .confirmSpacingRelaunch: DefaultValue.confirmSpacingRelaunch,
            .unconfirmedSpacingProfileScope: DefaultValue.unconfirmedSpacingProfileScope.rawValue,
            .spacingApplyMode: DefaultValue.spacingApplyMode.rawValue,
            .showEveryItemOnWideDisplays: DefaultValue.showEveryItemOnWideDisplays,
            .wideDisplayMinimumWidth: DefaultValue.wideDisplayMinimumWidth,
        ]
    }
}
