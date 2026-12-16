//
//  ProfileSettingsBounds.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

/// A profile must leave settings that can still be backed up and synced. These are the persisted
/// ranges, which can be wider than the values offered by an individual control.
nonisolated enum ProfileSettingsBounds {
    static let interval: ClosedRange<Double> = 0 ... 3600
    static let delay: ClosedRange<Double> = 0 ... 60

    static let displayLimit = 512
    static let displayKeyLimit = 256

    static func validDisplays(_ displays: [String: DisplayThawBarConfiguration]) -> Bool {
        displays.count <= displayLimit && displays.keys.allSatisfy { $0.utf8.count <= displayKeyLimit }
    }
}

nonisolated extension GeneralSettingsSnapshot {
    var hasValidSettings: Bool {
        RehideStrategy(rawValue: rehideStrategyRawValue) != nil
            && ProfileSettingsBounds.interval.contains(rehideInterval)
            && ProfileSettingsBounds.interval.contains(tempShowInterval)
    }
}

nonisolated extension AdvancedSettingsSnapshot {
    var hasValidSettings: Bool {
        SectionDividerStyle(rawValue: sectionDividerStyle) != nil
            && ProfileSettingsBounds.delay.contains(showOnHoverDelay)
            && ProfileSettingsBounds.delay.contains(tooltipDelay)
            && ProfileSettingsBounds.interval.contains(iconRefreshInterval)
    }
}

nonisolated extension Profile {
    var hasValidSettings: Bool {
        generalSettings.hasValidSettings && advancedSettings.hasValidSettings
            && ProfileSettingsBounds.validDisplays(displayConfigurations)
    }
}
