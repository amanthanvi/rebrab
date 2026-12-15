//
//  IceSettings.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// Reads Ice's preferences into the settings a Rebrab profile carries.
///
/// Each rule reads a key the way Ice 0.11 writes it (its Defaults.Key names) and lays it
/// over the base settings. Keys only Thaw added, such as its renamed bar and divider keys, are not read. A key Ice has that Rebrab
/// can't take is named in the report with its reason, never with its value.
nonisolated struct IceSettings {
    private(set) var general: GeneralSettingsSnapshot
    private(set) var advanced: AdvancedSettingsSnapshot
    private(set) var bar = ImportedBarSettings()
    private(set) var report = Bartender7ImportReport()
    private(set) var consumedKeys = Set<String>()

    typealias Rule = @Sendable (inout Self, Any) -> Bool

    static let rules: [(key: String, area: Bartender7ImportReport.Area, apply: Rule)] = [
        ("ShowIceIcon", .behavior, { settings, value in settings.setBool(value) { $0.general.showThawIcon = $1 } }),
        ("ShowOnClick", .behavior, { settings, value in settings.setBool(value) { $0.general.showOnClick = $1 } }),
        ("ShowOnHover", .behavior, { settings, value in settings.setBool(value) { $0.general.showOnHover = $1 } }),
        ("ShowOnScroll", .behavior, { settings, value in settings.setBool(value) { $0.general.showOnScroll = $1 } }),
        ("AutoRehide", .behavior, { settings, value in settings.setBool(value) { $0.general.autoRehide = $1 } }),
        ("RehideStrategy", .behavior, { settings, value in settings.setRehideStrategy(value) }),
        ("RehideInterval", .behavior, { settings, value in settings.setSeconds(value, in: 0 ... 3600) { $0.general.rehideInterval = $1 } }),
        ("TempShowInterval", .behavior, { settings, value in settings.setSeconds(value, in: 0 ... 3600) { $0.general.tempShowInterval = $1 } }),
        ("ShowOnHoverDelay", .behavior, { settings, value in settings.setSeconds(value, in: 0 ... 10) { $0.advanced.showOnHoverDelay = $1 } }),
        ("HideApplicationMenus", .behavior, { settings, value in settings.setBool(value) { $0.advanced.hideApplicationMenus = $1 } }),
        ("ShowAllSectionsOnUserDrag", .behavior, { settings, value in settings.setBool(value) { $0.advanced.showAllSectionsOnUserDrag = $1 } }),
        ("ShowContextMenuOnRightClick", .behavior, { settings, value in settings.setBool(value) { $0.advanced.enableSecondaryContextMenu = $1 } }),
        ("ShowSectionDividers", .behavior, { settings, value in settings.setBool(value) { $0.advanced.sectionDividerStyle = $1 ? SectionDividerStyle.chevron.rawValue : SectionDividerStyle.noDivider.rawValue } }),
        ("EnableAlwaysHiddenSection", .layout, { settings, value in settings.setBool(value) { $0.advanced.enableAlwaysHiddenSection = $1 } }),
        ("UseIceBar", .bartenderBar, { settings, value in settings.bar.readEnabled(value) }),
        ("IceBarLocation", .bartenderBar, { settings, value in settings.setBarLocation(value) }),
    ]

    /// Ice settings with no Rebrab counterpart that Rebrab can take through a profile, and why.
    static let known: [String: (area: Bartender7ImportReport.Area, reason: Bartender7ImportReason)] = [
        "IceIcon": (.styling, .iconChoices),
        "CustomIceIconIsTemplate": (.styling, .iconChoices),
        "ItemSpacingOffset": (.behavior, .spacingRelaunchesApps),
        "DisplayIceBarConfigurations": (.bartenderBar, .displayBarSettings),
        "CanToggleAlwaysHiddenSection": (.layout, .noEquivalent),
        "IceBarPinnedLocation": (.bartenderBar, .displayBarSettings),
    ]

    /// Keys that are Ice's or macOS's bookkeeping rather than a choice, which the report leaves out.
    static let internalPrefixes = ["NS", "SU", "Apple", "com.apple.", "Sparkle", "hasMigrated"]

    /// Starts from the base settings, so keys Ice lacks leave Rebrab's values alone.
    init(domain: [String: Any], general: GeneralSettingsSnapshot = .defaults, advanced: AdvancedSettingsSnapshot = .defaults) {
        self.general = general
        self.advanced = advanced
        for rule in Self.rules {
            guard let value = domain[rule.key] else { continue }
            consumedKeys.insert(rule.key)
            if rule.apply(&self, value) {
                report.imported(rule.area, rule.key)
            } else {
                report.notImported(rule.area, rule.key, reason: .unreadable)
            }
        }
        for (key, entry) in Self.known where domain[key] != nil {
            consumedKeys.insert(key)
            report.notImported(entry.area, key, reason: entry.reason)
        }
        bar.applyLegacy(to: &self.general)
    }

    private mutating func setBool(_ value: Any, _ apply: (inout Self, Bool) -> Void) -> Bool {
        guard let bool = Bartender7Values.bool(value) else { return false }
        apply(&self, bool)
        return true
    }

    private mutating func setSeconds(_ value: Any, in range: ClosedRange<Double>, _ apply: (inout Self, Double) -> Void) -> Bool {
        guard let seconds = Bartender7Values.double(value), seconds >= 0 else { return false }
        apply(&self, seconds.clamped(to: range))
        return true
    }

    private mutating func setRehideStrategy(_ value: Any) -> Bool {
        guard let raw = Bartender7Values.int(value), RehideStrategy(rawValue: raw) != nil else { return false }
        general.rehideStrategyRawValue = raw
        return true
    }

    private mutating func setBarLocation(_ value: Any) -> Bool {
        // Ice has the first three places; Rebrab adds more, which an Ice file can't name.
        guard let raw = Bartender7Values.int(value), (0 ... 2).contains(raw), let location = ThawBarLocation(rawValue: raw) else { return false }
        bar.location = location
        return true
    }
}
