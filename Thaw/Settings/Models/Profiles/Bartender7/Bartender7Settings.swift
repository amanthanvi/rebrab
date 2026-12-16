//
//  Bartender7Settings.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// Reads Bartender's behavior and Bartender Bar settings into the settings a
/// Rebrab profile carries.
///
/// Bartender 7.2.1 still reads several Bartender 5 and 6 keys next to its own
/// GoldenGate keys. Where both exist for one setting, the GoldenGate key wins.
nonisolated struct Bartender7Settings {
    private(set) var general: GeneralSettingsSnapshot
    private(set) var advanced: AdvancedSettingsSnapshot
    private(set) var bar = ImportedBarSettings()
    private(set) var report = Bartender7ImportReport()
    private(set) var consumedKeys = Set<String>()
    /// Keys whose value was read but that the import doesn't take, each with the report's reason.
    private var unmatched = [String: Bartender7ImportReason]()

    typealias Rule = @Sendable (inout Self, Any) -> Bool

    /// Older keys first, so a newer key read later for the same setting wins.
    static let rules: [(key: String, area: Bartender7ImportReport.Area, apply: Rule)] = [
        ("MouseOverMenuBarTogglesBartender", .behavior, { settings, value in settings.setBool(value) { $0.general.showOnHover = $1 } }),
        ("MouseOverDelay", .behavior, { settings, value in settings.setHoverDelay(value) }),
        ("ShowAllItemsWhenDragging", .behavior, { settings, value in settings.setBool(value) { $0.advanced.showAllSectionsOnUserDrag = $1 } }),
        ("showMenuBarIcon", .behavior, { settings, value in settings.setBool(value) { $0.general.showThawIcon = $1 } }),
        ("GoldenGateShowsAppIconBadges", .layout, { settings, value in settings.setBool(value) { $0.general.showAppIconsInLayout = $1 } }),
        ("Gaps-RequireAltOrRightClickToShowGapPopup", .spacers, { settings, value in settings.setBool(value) { $0.general.requireOptionForSpacerEdit = $1 } }),
        ("GoldenGateHideBartenderMenuBarItem", .behavior, { settings, value in settings.setBool(value) { $0.general.showThawIcon = !$1 } }),
        ("GoldenGateEmptyMenuBarTrigger", .behavior, { settings, value in settings.setRevealTrigger(value) }),
        ("GoldenGateEmptyMenuBarAutoHideDelay", .behavior, { settings, value in settings.setRehideDelay(value) }),
        ("UseBartenderBar", .bartenderBar, { settings, value in settings.bar.readEnabled(value) }),
        ("GoldenGateBartenderBarEnabled", .bartenderBar, { settings, value in settings.bar.readEnabled(value) }),
        ("bartenderBar.enabled", .bartenderBar, { settings, value in settings.bar.readEnabled(value) }),
        ("BartenderBarOnlyOnNotchScreens", .bartenderBar, { settings, value in settings.bar.readNotchRestriction(value) }),
        ("bartenderBar.onlyOnNotchScreens", .bartenderBar, { settings, value in settings.bar.readNotchRestriction(value) }),
        // Rebrab's launch at login is a login item, outside profiles; an import never registers one (#518).
        ("launchAtLogin.isEnabled", .other, { settings, value in settings.leave(value, "launchAtLogin.isEnabled", reason: .notInProfiles) }),
    ]

    /// Starts from the base settings, so keys Bartender lacks leave Rebrab's values alone.
    init(domain: [String: Any], general: GeneralSettingsSnapshot = .defaults, advanced: AdvancedSettingsSnapshot = .defaults) {
        self.general = general
        self.advanced = advanced
        for rule in Self.rules {
            guard let value = domain[rule.key] else { continue }
            consumedKeys.insert(rule.key)
            if rule.apply(&self, value) {
                if let reason = unmatched[rule.key] {
                    report.notImported(rule.area, rule.key, reason: reason)
                } else {
                    report.imported(rule.area, rule.key)
                }
            } else {
                report.notImported(rule.area, rule.key, reason: .unreadable)
            }
        }
        readOverflow(in: domain)
        bar.applyLegacy(to: &self.general)
    }

    /// The Bar fallback is independent of both ordinary Bar use and automatic
    /// hiding. Prefer the first readable key, reporting any conflicting alias.
    private mutating func readOverflow(in domain: [String: Any]) {
        var selected: Bool?
        for key in ["GoldenGateBartenderBarAutoEnablesForOverflow", "bartenderBar.autoEnablesForOverflow"] {
            guard let value = domain[key] else { continue }
            consumedKeys.insert(key)
            guard let enabled = Self.overflowSwitch(value) else {
                report.notImported(.bartenderBar, key, reason: .unreadable)
                continue
            }
            if let selected, selected != enabled {
                report.notImported(.bartenderBar, key, reason: .supersededOverflow)
                continue
            }
            selected = enabled
            general.useThawBarOnNativeOverflow = enabled
            let note: LocalizedStringResource = enabled
                ? "Uses the Rebrab Bar to reveal hidden items when macOS shows overflow."
                : "Allows hidden items to open in the menu bar when they fit, even if macOS shows overflow."
            report.imported(.bartenderBar, key, note: note)
        }
    }

    private static func overflowSwitch(_ value: Any) -> Bool? {
        if let number = value as? NSNumber, number.doubleValue != 0 && number.doubleValue != 1 { return nil }
        return Bartender7Values.bool(value)
    }

    private mutating func setBool(_ value: Any, _ apply: (inout Self, Bool) -> Void) -> Bool {
        guard let bool = Bartender7Values.bool(value) else { return false }
        apply(&self, bool)
        return true
    }

    /// Reads a setting the import leaves as it is, so the report gives the reason instead of calling it imported.
    private mutating func leave(_ value: Any, _ key: String, reason: Bartender7ImportReason) -> Bool {
        guard Bartender7Values.bool(value) != nil else { return false }
        unmatched[key] = reason
        return true
    }

    /// What a click or hover on an empty part of the menu bar does in Bartender.
    /// Bartender picks one of click, hover and right-click; Rebrab has
    /// switches for click and hover. Right-click has no match, so Rebrab's
    /// switches stay as they are and the report says so.
    private mutating func setRevealTrigger(_ value: Any) -> Bool {
        switch Bartender7TriggerReader.taggedCase(value)?.tag {
        case "click":
            general.showOnClick = true
            general.showOnHover = false
        case "hover":
            general.showOnHover = true
            general.showOnClick = false
        case "rightClick":
            unmatched["GoldenGateEmptyMenuBarTrigger"] = .noEquivalent
        default:
            return false
        }
        return true
    }

    /// Bartender caps the wait before a hover reveal at one second.
    private mutating func setHoverDelay(_ value: Any) -> Bool {
        guard let seconds = Self.seconds(value) else { return false }
        advanced.showOnHoverDelay = min(seconds, 1)
        return true
    }

    private static func seconds(_ value: Any) -> Double? {
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        guard let seconds = Bartender7Values.double(value), seconds >= 0 else { return nil }
        return seconds
    }

    /// Empty-bar reveals have their own timer, distinct from the Bar's timer.
    private mutating func setRehideDelay(_ value: Any) -> Bool {
        let choices: [String: Double] = ["none": 0, "10s": 10, "20s": 20, "30s": 30]
        let choice = Bartender7Values.string(value).flatMap { choices[$0.lowercased()] }
        guard let seconds = choice ?? Self.seconds(value) else { return false }
        general.autoRehide = seconds > 0
        if seconds > 0 {
            general.rehideStrategyRawValue = RehideStrategy.timed.rawValue
            general.rehideInterval = seconds.clamped(to: 1 ... 3600)
        }
        return true
    }
}
