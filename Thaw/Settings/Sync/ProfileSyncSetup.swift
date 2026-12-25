//
//  ProfileSyncSetup.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// The entire shared format. Never encode a Profile, an export bundle or a defaults dictionary into a sync file.
/// New profile fields, including code, actions, grants and local device choices, stay local by construction.
nonisolated struct ProfileSyncSetup: Codable, Equatable, Sendable {
    let settings: SyncPreferences
    let profiles: [SyncProfile]

    @MainActor
    init(settings: AppSettings, profiles: [Profile]) throws {
        self.settings = SyncPreferences(general: .capture(from: settings), advanced: .capture(from: settings))
        self.profiles = profiles.map(SyncProfile.init).sorted { $0.name < $1.name }
        try validate()
    }

    func validate() throws {
        guard profiles.count <= ProfileImportPolicy.maxEntries, settings.isValid,
              profiles.allSatisfy(\.isValid) else { throw SyncFailure.invalid }
        guard Set(profiles.map(\.name)).count == profiles.count else { throw SyncFailure.duplicate }
    }
}

/// Only the Visibility controls below travel, both for the active settings and in each saved preset.
nonisolated struct SyncPreferences: Codable, Equatable, Sendable {
    let click: Bool
    let hover: Bool
    let scroll: Bool
    let autoRehide: Bool
    let strategy: Int
    let rehideInterval: Double
    let tempShowInterval: Double
    let hoverDelay: Double
    let tooltips: Bool
    let tooltipDelay: Double

    init(general: GeneralSettingsSnapshot, advanced: AdvancedSettingsSnapshot) {
        click = general.showOnClick
        hover = general.showOnHover
        scroll = general.showOnScroll
        autoRehide = general.autoRehide
        strategy = general.rehideStrategyRawValue
        rehideInterval = general.rehideInterval
        tempShowInterval = general.tempShowInterval
        hoverDelay = advanced.showOnHoverDelay
        tooltips = advanced.showMenuBarTooltips
        tooltipDelay = advanced.tooltipDelay
    }

    var isValid: Bool {
        RehideStrategy(rawValue: strategy) != nil && ProfileSettingsBounds.interval.contains(rehideInterval)
            && ProfileSettingsBounds.interval.contains(tempShowInterval) && ProfileSettingsBounds.delay.contains(hoverDelay)
            && ProfileSettingsBounds.delay.contains(tooltipDelay)
    }

    @MainActor
    func apply(to settings: VisibilitySettings) {
        settings.showOnClick = click
        settings.showOnHover = hover
        settings.showOnScroll = scroll
        settings.autoRehide = autoRehide
        if let value = RehideStrategy(rawValue: strategy) { settings.rehideStrategy = value }
        settings.rehideInterval = rehideInterval
        settings.tempShowInterval = tempShowInterval
        settings.showOnHoverDelay = hoverDelay
        settings.showMenuBarTooltips = tooltips
        settings.tooltipDelay = tooltipDelay
    }

    func apply(to profile: inout Profile) {
        // The area isn't synced. A profile from before the choice has none, and turning its hover on without one would
        // read as a profile that hovered over the whole menu bar (HoverRevealArea.saved).
        if hover, !profile.generalSettings.showOnHover, profile.generalSettings.hoverArea == nil {
            profile.generalSettings.hoverArea = Defaults.DefaultValue.hoverArea
        }
        profile.generalSettings.showOnClick = click
        profile.generalSettings.showOnHover = hover
        profile.generalSettings.showOnScroll = scroll
        profile.generalSettings.autoRehide = autoRehide
        profile.generalSettings.rehideStrategyRawValue = strategy
        profile.generalSettings.rehideInterval = rehideInterval
        profile.generalSettings.tempShowInterval = tempShowInterval
        profile.advancedSettings.showOnHoverDelay = hoverDelay
        profile.advancedSettings.showMenuBarTooltips = tooltips
        profile.advancedSettings.tooltipDelay = tooltipDelay
    }
}

/// Names match presets across Macs without ever using a peer's UUID to select a local file or a script binding.
nonisolated struct SyncProfile: Codable, Equatable, Sendable {
    let name: String
    let settings: SyncPreferences
    let alwaysHidden: Bool
    let storesAlwaysHidden: Bool
    let order: [String: [String]]
    let itemOrder: [String: [String]]?
    let sections: [String: String]?
    let hidden: [String]
    let pinned: [String]
    let spacers: [MenuBarSpacer]?

    init(_ profile: Profile) {
        name = profile.name
        settings = SyncPreferences(general: profile.generalSettings, advanced: profile.advancedSettings)
        alwaysHidden = profile.advancedSettings.enableAlwaysHiddenSection
        storesAlwaysHidden = profile.storesAlwaysHiddenSection
        let layout = profile.menuBarLayout
        order = layout.savedSectionOrder
        itemOrder = layout.itemOrder
        sections = layout.itemSectionMap
        hidden = layout.pinnedHiddenBundleIDs
        pinned = layout.pinnedAlwaysHiddenBundleIDs
        spacers = layout.spacers
    }

    func updating(_ profile: Profile) -> Profile {
        var result = profile
        settings.apply(to: &result)
        result.advancedSettings.enableAlwaysHiddenSection = alwaysHidden
        result.storesAlwaysHiddenSection = storesAlwaysHidden
        result.menuBarLayout.savedSectionOrder = order
        result.menuBarLayout.itemOrder = itemOrder
        result.menuBarLayout.itemSectionMap = sections
        result.menuBarLayout.pinnedHiddenBundleIDs = hidden
        result.menuBarLayout.pinnedAlwaysHiddenBundleIDs = pinned
        result.menuBarLayout.spacers = spacers
        result.menuBarLayout.imported = true
        result.modifiedAt = Date()
        return result
    }

    var isValid: Bool {
        let limit = ProfileImportPolicy.maxIdentifiersPerSection
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.utf8.count <= 256, !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              settings.isValid, Self.validOrder(order), Self.validOrder(itemOrder ?? [:]),
              hidden.count <= limit, pinned.count <= limit,
              hidden.allSatisfy(Self.isBundle), pinned.allSatisfy(Self.isBundle),
              MenuBarSpacer.validForImport(spacers ?? []) else { return false }
        guard let sections else { return true }
        return sections.count <= 3 * limit
            && sections.allSatisfy { Self.isItem($0.key) && Self.sectionNames.contains($0.value) }
    }

    private static let sectionNames: Set<String> = ["visible", "hidden", "alwaysHidden"]

    private static func validOrder(_ order: [String: [String]]) -> Bool {
        order.allSatisfy { section, items in
            sectionNames.contains(section) && items.count <= ProfileImportPolicy.maxIdentifiersPerSection
                && items.allSatisfy(isItem)
        }
    }

    private static func isBundle(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 255 && value.utf8.allSatisfy {
            (65 ... 90).contains($0) || (97 ... 122).contains($0) || (48 ... 57).contains($0) || [45, 46, 95].contains($0)
        }
    }

    private static func isItem(_ value: String) -> Bool {
        guard value.utf8.count <= 768, let parts = MenuBarItemTag.persistentIdentifierParts(value),
              isBundle(parts.namespace), !parts.title.contains("/"), !parts.title.contains("@") else { return false }
        return !parts.title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }
}
