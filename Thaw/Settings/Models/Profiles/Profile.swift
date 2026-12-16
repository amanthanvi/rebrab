//
//  Profile.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import ThawModuleKit

// MARK: - ProfileContent

/// Groups all settings data for a profile, used to reduce init parameter count.
nonisolated struct ProfileContent {
    var generalSettings: GeneralSettingsSnapshot
    var advancedSettings: AdvancedSettingsSnapshot
    /// Whether the file this content came from stores the Always Hidden switch. A capture always does; content from an older file does not.
    var storesAlwaysHiddenSection = true
    var hotkeys: [String: Data]
    /// The shortcut actions that existed at save, so apply leaves newer ones alone. Nil in older profiles.
    var hotkeyActions: [String]?
    var displayConfigurations: [String: DisplayThawBarConfiguration]
    var globalDisplayConfiguration: DisplayThawBarConfiguration = Defaults.DefaultValue.globalDisplayConfiguration
    var confirmSpacingRelaunch: Bool = Defaults.DefaultValue.confirmSpacingRelaunch
    var unconfirmedSpacingProfileScope: SpacingProfileSaveScope = Defaults.DefaultValue.unconfirmedSpacingProfileScope
    /// Nil in older profiles, which leave the current mode alone when applied.
    var spacingApplyMode: SpacingApplyMode?
    var appearanceConfiguration: MenuBarAppearanceConfigurationV2
    var menuBarLayout: MenuBarLayoutSnapshot
    var automation: ProfileAutomation?
    /// The notch arrangement, or nil: applying leaves the notch alone, as older profiles do.
    var notch: NotchProfilePart?
}

// MARK: - Profile

/// A complete settings profile that can be saved to and restored from disk.
nonisolated struct Profile: Codable, Identifiable {
    let id: UUID
    var name: String
    var createdAt: Date
    var modifiedAt: Date
    var generalSettings: GeneralSettingsSnapshot
    var advancedSettings: AdvancedSettingsSnapshot
    var hotkeys: [String: Data]
    var hotkeyActions: [String]?
    var displayConfigurations: [String: DisplayThawBarConfiguration]
    var globalDisplayConfiguration: DisplayThawBarConfiguration = Defaults.DefaultValue.globalDisplayConfiguration
    var confirmSpacingRelaunch: Bool = Defaults.DefaultValue.confirmSpacingRelaunch
    var unconfirmedSpacingProfileScope: SpacingProfileSaveScope = Defaults.DefaultValue.unconfirmedSpacingProfileScope
    /// Nil in older profiles, which leave the current mode alone when applied.
    var spacingApplyMode: SpacingApplyMode?
    var appearanceConfiguration: MenuBarAppearanceConfigurationV2
    var menuBarLayout: MenuBarLayoutSnapshot
    var automation: ProfileAutomation?
    var notch: NotchProfilePart?
    /// Whether the saved file stores the Always Hidden switch; older ones read it as off. Encoded, so a rewrite such as a rename keeps the fact.
    var storesAlwaysHiddenSection = true

    /// Returns lightweight metadata for this profile.
    var metadata: ProfileMetadata {
        ProfileMetadata(
            id: id,
            name: name,
            createdAt: createdAt,
            modifiedAt: modifiedAt,
            includesNotch: notch == nil ? nil : true,
            notchMetadataInspected: true
        )
    }

    /// Returns the settings content of this profile.
    var content: ProfileContent {
        ProfileContent(
            generalSettings: generalSettings,
            advancedSettings: advancedSettings,
            storesAlwaysHiddenSection: storesAlwaysHiddenSection,
            hotkeys: hotkeys,
            hotkeyActions: hotkeyActions,
            displayConfigurations: displayConfigurations,
            globalDisplayConfiguration: globalDisplayConfiguration,
            confirmSpacingRelaunch: confirmSpacingRelaunch,
            unconfirmedSpacingProfileScope: unconfirmedSpacingProfileScope,
            spacingApplyMode: spacingApplyMode,
            appearanceConfiguration: appearanceConfiguration,
            menuBarLayout: menuBarLayout,
            automation: automation,
            notch: notch
        )
    }

    // MARK: - Forward-Compatible Decoding

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case createdAt
        case modifiedAt
        case generalSettings
        case advancedSettings
        case storesAlwaysHiddenSection
        case hotkeys
        case hotkeyActions
        case displayConfigurations
        case globalDisplayConfiguration
        case confirmSpacingRelaunch
        case unconfirmedSpacingProfileScope
        case spacingApplyMode
        case appearanceConfiguration
        case menuBarLayout
        case automation
        case notch
    }

    init(
        id: UUID = UUID(),
        name: String,
        createdAt: Date = Date(),
        modifiedAt: Date = Date(),
        content: ProfileContent
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
        self.generalSettings = content.generalSettings
        self.advancedSettings = content.advancedSettings
        self.storesAlwaysHiddenSection = content.storesAlwaysHiddenSection
        self.hotkeys = content.hotkeys
        self.hotkeyActions = content.hotkeyActions
        self.displayConfigurations = content.displayConfigurations
        self.globalDisplayConfiguration = content.globalDisplayConfiguration
        self.confirmSpacingRelaunch = content.confirmSpacingRelaunch
        self.unconfirmedSpacingProfileScope = content.unconfirmedSpacingProfileScope
        self.spacingApplyMode = content.spacingApplyMode
        self.appearanceConfiguration = content.appearanceConfiguration
        self.menuBarLayout = content.menuBarLayout
        self.automation = content.automation
        self.notch = content.notch
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? String(localized: "Untitled")
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        modifiedAt = try container.decodeIfPresent(Date.self, forKey: .modifiedAt) ?? Date()

        generalSettings = try container.decodeIfPresent(
            GeneralSettingsSnapshot.self,
            forKey: .generalSettings
        ) ?? .defaults

        advancedSettings = try container.decodeIfPresent(
            AdvancedSettingsSnapshot.self,
            forKey: .advancedSettings
        ) ?? .defaults
        storesAlwaysHiddenSection = try Self.readsStoredAlwaysHiddenSwitch(from: container)

        hotkeys = try container.decodeIfPresent([String: Data].self, forKey: .hotkeys) ?? [:]
        hotkeyActions = try container.decodeIfPresent([String].self, forKey: .hotkeyActions)

        displayConfigurations = try container.decodeIfPresent(
            [String: DisplayThawBarConfiguration].self,
            forKey: .displayConfigurations
        ) ?? Defaults.DefaultValue.displayThawBarConfigurations

        globalDisplayConfiguration = try container.decodeIfPresent(
            DisplayThawBarConfiguration.self,
            forKey: .globalDisplayConfiguration
        ) ?? Defaults.DefaultValue.globalDisplayConfiguration

        confirmSpacingRelaunch = try container.decodeIfPresent(Bool.self, forKey: .confirmSpacingRelaunch) ?? Defaults.DefaultValue.confirmSpacingRelaunch

        unconfirmedSpacingProfileScope = try container.decodeIfPresent(
            SpacingProfileSaveScope.self,
            forKey: .unconfirmedSpacingProfileScope
        ) ?? Defaults.DefaultValue.unconfirmedSpacingProfileScope

        spacingApplyMode = try container.decodeIfPresent(SpacingApplyMode.self, forKey: .spacingApplyMode)

        appearanceConfiguration = try container.decodeIfPresent(
            MenuBarAppearanceConfigurationV2.self,
            forKey: .appearanceConfiguration
        ) ?? Defaults.DefaultValue.menuBarAppearanceConfigurationV2

        menuBarLayout = try container.decodeIfPresent(
            MenuBarLayoutSnapshot.self,
            forKey: .menuBarLayout
        ) ?? MenuBarLayoutSnapshot(
            savedSectionOrder: [:],
            pinnedHiddenBundleIDs: [],
            pinnedAlwaysHiddenBundleIDs: [],
            customNames: [:]
        )

        automation = try container.decodeIfPresent(ProfileAutomation.self, forKey: .automation)
        notch = try container.decodeIfPresent(NotchProfilePart.self, forKey: .notch)
    }
}
