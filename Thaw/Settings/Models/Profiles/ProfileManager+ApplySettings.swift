//
//  ProfileManager+ApplySettings.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension ProfileManager {
    /// Returns whether the apply may restart apps for its spacing.
    func applySnapshot(_ profile: Profile, to appState: AppState, relaunchesApps: Bool, spacingRelaunchApproved: Bool) -> Bool {
        profile.generalSettings.apply(to: appState.settings)
        profile.advancedSettings.merged(onto: .capture(from: appState.settings), storesAlwaysHiddenSection: profile.storesAlwaysHiddenSection)
            .apply(to: appState.settings, applyingSectionSwitch: false)

        ProfileHotkeyMerge.applyActions(profile.hotkeys, knownActions: profile.hotkeyActions, to: appState.settings.hotkeys)

        // Install the fallback template before per-display entries. Profiles
        // created on another machine may not contain this display's UUID.
        appState.settings.displaySettings.globalConfiguration = profile.globalDisplayConfiguration

        // Set before the configurations, whose change applies spacing under these settings.
        let relaunchSettings = ProfileRelaunchSafety.apply(profile, to: appState.settings.displaySettings)
        let mayRelaunch = ProfileRelaunchSafety.relaunchesApps(requested: relaunchesApps, settings: relaunchSettings, approved: spacingRelaunchApproved)
        if relaunchesApps, !mayRelaunch, relaunchSettings.applyMode == .relaunchApps {
            diagLog.info("Profile apply: restarting apps needs confirmation; saving spacing without relaunching")
        }
        appState.settings.displaySettings.assignConfigurations(profile.displayConfigurations, writeOnly: !mayRelaunch)
        appState.settings.displaySettings.unconfirmedSpacingProfileScope = profile.unconfirmedSpacingProfileScope
        appState.appearanceManager.configuration = profile.appearanceConfiguration

        Defaults.set(
            profile.menuBarLayout.customNames,
            forKey: .menuBarItemCustomNames
        )

        ProfileHotkeyMerge.applyItems(profile.menuBarLayout.itemHotkeys ?? [:], to: appState.menuBarManager)

        return mayRelaunch
    }
}
