//
//  ImportedBarSettings.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

/// Only successfully read source fields replace the effective display settings.
nonisolated struct ImportedBarSettings {
    var isEnabled: Bool?
    var location: ThawBarLocation?
    var onlyOnNotched: Bool?

    mutating func readEnabled(_ value: Any) -> Bool {
        guard let enabled = Bartender7Values.bool(value) else { return false }
        isEnabled = enabled
        return true
    }

    mutating func readNotchRestriction(_ value: Any) -> Bool {
        guard let restricted = Bartender7Values.bool(value) else { return false }
        onlyOnNotched = restricted
        return true
    }

    /// Retain the legacy fields for profile compatibility. The notch restriction also seeds future displays.
    func applyLegacy(to general: inout GeneralSettingsSnapshot) {
        if let isEnabled { general.useThawBar = isEnabled }
        if let location { general.thawBarLocation = location }
        if let onlyOnNotched { general.useThawBarOnlyOnNotchedDisplay = onlyOnNotched }
    }

    func apply(
        to content: inout ProfileContent,
        screens: [NewDisplayBarSeed.Screen] = [],
        wasRestrictedToNotches: Bool = false
    ) {
        guard isEnabled != nil || location != nil || onlyOnNotched != nil else { return }
        let notches = Dictionary(screens.map { ($0.uuid, $0.hasNotch) }, uniquingKeysWith: { first, _ in first })
        var template = content.globalDisplayConfiguration
        if let location { template = template.withThawBarLocation(location) }
        if let isEnabled { template = template.withUseThawBar(isEnabled) }
        content.globalDisplayConfiguration = template

        let liftsRestriction = onlyOnNotched == false && wasRestrictedToNotches && template.useThawBar
        for (uuid, saved) in content.displayConfigurations {
            let hasNotch = notches[uuid]
            let applyEnabled = enabledOverride(hasNotch: hasNotch, liftsRestriction: liftsRestriction)
            var updated = location.map(saved.withThawBarLocation) ?? saved
            if let applyEnabled { updated = updated.withUseThawBar(applyEnabled) }
            content.displayConfigurations[uuid] = updated
        }
        if onlyOnNotched == true, isEnabled == true {
            content.displayConfigurations = NewDisplayBarSeed.seeded(
                content.displayConfigurations, screens: screens, template: template, onlyOnNotched: true
            )
        }
    }

    private func enabledOverride(hasNotch: Bool?, liftsRestriction: Bool) -> Bool? {
        if let isEnabled {
            if isEnabled, onlyOnNotched == true { return hasNotch }
            return isEnabled
        }
        // A restriction with no Bar switch keeps any Bar already on. Lifting the previous restriction can
        // restore an unnotched display while the template is on.
        return liftsRestriction && hasNotch == false ? true : nil
    }
}
