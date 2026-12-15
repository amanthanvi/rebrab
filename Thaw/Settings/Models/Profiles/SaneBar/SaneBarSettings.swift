//
//  SaneBarSettings.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// Reads the settings of a SaneBar export into the settings a Rebrab profile carries.
///
/// A setting SaneBar has that Rebrab can't take is named in the report with its reason, never with its value.
nonisolated struct SaneBarSettings {
    private(set) var general: GeneralSettingsSnapshot
    private(set) var advanced: AdvancedSettingsSnapshot
    private(set) var bar = ImportedBarSettings()
    private(set) var report = Bartender7ImportReport()
    private(set) var consumedKeys = Set<String>()

    typealias Rule = @Sendable (inout Self, Any) -> Bool

    /// Rules run in order, so a later one for the same setting wins.
    static let rules: [(key: String, area: Bartender7ImportReport.Area, apply: Rule)] = [
        ("showOnHover", .behavior, { settings, value in settings.setBool(value) { $0.general.showOnHover = $1 } }),
        ("showOnScroll", .behavior, { settings, value in settings.setBool(value) { $0.general.showOnScroll = $1 } }),
        ("showOnClick", .behavior, { settings, value in settings.setBool(value) { $0.general.showOnClick = $1 } }),
        ("hoverDelay", .behavior, { settings, value in settings.setSeconds(value, in: 0 ... 10) { $0.advanced.showOnHoverDelay = $1 } }),
        ("autoRehide", .behavior, { settings, value in settings.setBool(value) { $0.general.autoRehide = $1 } }),
        ("rehideDelay", .behavior, { settings, value in settings.setRehideDelay(value) }),
        ("rehideOnAppChange", .behavior, { settings, value in settings.setRehideOnAppChange(value) }),
        ("hideApplicationMenusOnInlineReveal", .behavior, { settings, value in settings.setBool(value) { $0.advanced.hideApplicationMenus = $1 } }),
        ("showOnUserDrag", .behavior, { settings, value in settings.setBool(value) { $0.advanced.showAllSectionsOnUserDrag = $1 } }),
        ("alwaysHiddenSectionEnabled", .layout, { settings, value in settings.setBool(value) { $0.advanced.enableAlwaysHiddenSection = $1 } }),
        ("hideMainIcon", .behavior, { settings, value in settings.setBool(value) { $0.general.showThawIcon = !$1 } }),
        ("useSecondMenuBar", .bartenderBar, { settings, value in settings.bar.readEnabled(value) }),
    ]

    /// SaneBar settings with no Rebrab counterpart, and why.
    static let known: [String: (area: Bartender7ImportReport.Area, reason: Bartender7ImportReason)] = {
        var known: [String: (area: Bartender7ImportReport.Area, reason: Bartender7ImportReason)] = [
            "menuBarSpacing": (.behavior, .spacingRelaunchesApps),
            "menuBarSelectionPadding": (.behavior, .spacingRelaunchesApps),
            "layoutMode": (.behavior, .noEquivalent),
            "dividerStyle": (.styling, .dividerStyle),
            "menuBarIconStyle": (.styling, .iconChoices),
            "findIconRehideDelay": (.behavior, .noEquivalent),
            "gestureToggles": (.behavior, .noEquivalent),
            "useDirectionalScroll": (.behavior, .noEquivalent),
            "disableOnExternalMonitor": (.behavior, .noEquivalent),
            "showDockIcon": (.behavior, .dockIcon),
            "leftClickOpensBrowseIcons": (.behavior, .noEquivalent),
            "secondMenuBarShowVisible": (.bartenderBar, .barContents),
            "secondMenuBarShowAlwaysHidden": (.bartenderBar, .barContents),
            "iconHotkeys": (.hotkeys, .saneBarShortcuts),
            "iconGroups": (.groups, .saneBarGroups),
            "requireAuthToShowHiddenIcons": (.behavior, .authentication),
            "scriptTriggerEnabled": (.triggers, .scripts),
            "scriptTriggerPath": (.triggers, .scripts),
            "scriptTriggerInterval": (.triggers, .scripts),
        ]
        for key in ["spacerCount", "spacerStyle", "spacerWidth"] {
            known[key] = (.spacers, .spacers)
        }
        let triggerKeys = [
            "showOnAppLaunch", "triggerApps", "appLaunchTriggerAction", "appLaunchTriggerProfileId", "showOnLowBattery", "batteryThreshold",
            "batteryTriggerAction", "batteryTriggerProfileId", "showOnNetworkChange", "triggerNetworks", "networkTriggerAction",
            "networkTriggerProfileId", "showOnFocusModeChange", "triggerFocusModes", "focusTriggerAction", "focusTriggerProfileId",
            "showOnSchedule", "scheduleWeekdays", "scheduleTriggerAction", "scheduleTriggerProfileId", "scheduleStartHour",
            "scheduleStartMinute", "scheduleEndHour", "scheduleEndMinute",
        ]
        for key in triggerKeys {
            known[key] = (.triggers, .saneBarTriggers)
        }
        return known
    }()

    /// SaneBar's bookkeeping: onboarding, update checks and saved restore points. None of it is a choice, so none is reported.
    static let bookkeeping: Set<String> = [
        "hasCompletedOnboarding", "hasSeenFreemiumIntro", "checkForUpdatesAutomatically", "lastUpdateCheck",
        "hasCompletedHealthWizard", "layoutRescueRestorePoint", "layoutRescueRestorePointCreatedAt",
    ]

    /// Starts from the base settings, so keys SaneBar lacks leave Rebrab's values alone.
    init(settings: [String: Any], general: GeneralSettingsSnapshot = .defaults, advanced: AdvancedSettingsSnapshot = .defaults) {
        self.general = general
        self.advanced = advanced
        for rule in Self.rules {
            guard let value = settings[rule.key] else { continue }
            consumedKeys.insert(rule.key)
            if rule.apply(&self, value) {
                report.imported(rule.area, rule.key)
            } else {
                report.notImported(rule.area, rule.key, reason: .unreadable)
            }
        }
        consumedKeys.formUnion(Self.bookkeeping)
        for (key, entry) in Self.known.sorted(by: { $0.key < $1.key }) where settings[key] != nil {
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

    /// SaneBar hides again after this many seconds, which is Rebrab's timed rehide.
    private mutating func setRehideDelay(_ value: Any) -> Bool {
        guard let seconds = Bartender7Values.double(value), seconds > 0 else { return false }
        general.rehideStrategyRawValue = RehideStrategy.timed.rawValue
        general.rehideInterval = seconds.clamped(to: 1 ... 3600)
        return true
    }

    /// Hiding again when the focused app changes is another rehide rule; Rebrab uses one at a time, and this one wins.
    private mutating func setRehideOnAppChange(_ value: Any) -> Bool {
        guard let bool = Bartender7Values.bool(value) else { return false }
        if bool {
            general.rehideStrategyRawValue = RehideStrategy.focusedApp.rawValue
        }
        return true
    }
}
