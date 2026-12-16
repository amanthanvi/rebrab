//
//  Profile.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import ThawModuleKit

// MARK: - GeneralSettingsSnapshot

/// A codable snapshot of all General settings properties.
nonisolated struct GeneralSettingsSnapshot: Codable {
    var showThawIcon: Bool
    var thawIcon: ControlItemImageSet
    var lastCustomThawIcon: ControlItemImageSet?
    var customThawIconIsTemplate: Bool
    var useThawBar: Bool
    var useThawBarOnlyOnNotchedDisplay: Bool
    /// Older profiles leave the Bar fallback alone. This never authorizes automatic hiding.
    var useThawBarOnNativeOverflow: Bool?
    var thawBarLocation: ThawBarLocation
    var thawBarLocationOnHotkey: Bool
    /// Profiles saved before Layout badges leave their setting alone.
    var showAppIconsInLayout: Bool?
    var showOnClick: Bool
    var showOnHover: Bool
    var showOnScroll: Bool
    var autoRehide: Bool
    var rehideStrategyRawValue: Int
    var rehideInterval: TimeInterval
    var tempShowInterval: TimeInterval

    /// The value every field takes when a profile predates it.
    static let defaults = GeneralSettingsSnapshot(
        showThawIcon: Defaults.DefaultValue.showThawIcon,
        thawIcon: Defaults.DefaultValue.thawIcon,
        lastCustomThawIcon: nil,
        customThawIconIsTemplate: Defaults.DefaultValue.customThawIconIsTemplate,
        useThawBar: Defaults.DefaultValue.useThawBar,
        useThawBarOnlyOnNotchedDisplay: Defaults.DefaultValue.useThawBarOnlyOnNotchedDisplay,
        thawBarLocation: Defaults.DefaultValue.thawBarLocation,
        thawBarLocationOnHotkey: Defaults.DefaultValue.thawBarLocationOnHotkey,
        showOnClick: Defaults.DefaultValue.showOnClick,
        showOnHover: Defaults.DefaultValue.showOnHover,
        showOnScroll: Defaults.DefaultValue.showOnScroll,
        autoRehide: Defaults.DefaultValue.autoRehide,
        rehideStrategyRawValue: Defaults.DefaultValue.rehideStrategy.rawValue,
        rehideInterval: Defaults.DefaultValue.rehideInterval,
        tempShowInterval: Defaults.DefaultValue.tempShowInterval
    )

    @MainActor
    static func capture(from settings: AppSettings) -> GeneralSettingsSnapshot {
        GeneralSettingsSnapshot(
            showThawIcon: settings.general.showThawIcon,
            thawIcon: settings.general.thawIcon,
            lastCustomThawIcon: settings.general.lastCustomThawIcon,
            customThawIconIsTemplate: settings.general.customThawIconIsTemplate,
            useThawBar: settings.thawBar.useThawBar,
            useThawBarOnlyOnNotchedDisplay: settings.thawBar.useThawBarOnlyOnNotchedDisplay,
            useThawBarOnNativeOverflow: settings.thawBar.useThawBarOnNativeOverflow,
            thawBarLocation: settings.thawBar.thawBarLocation,
            thawBarLocationOnHotkey: settings.thawBar.thawBarLocationOnHotkey,
            showAppIconsInLayout: settings.layout.showAppIconsInLayout,
            showOnClick: settings.visibility.showOnClick,
            showOnHover: settings.visibility.showOnHover,
            showOnScroll: settings.visibility.showOnScroll,
            autoRehide: settings.visibility.autoRehide,
            rehideStrategyRawValue: settings.visibility.rehideStrategy.rawValue,
            rehideInterval: settings.visibility.rehideInterval,
            tempShowInterval: settings.visibility.tempShowInterval
        )
    }

    @MainActor
    func apply(to settings: AppSettings) {
        guard hasValidSettings, let strategy = RehideStrategy(rawValue: rehideStrategyRawValue) else { return }
        settings.general.showThawIcon = showThawIcon
        settings.general.lastCustomThawIcon = lastCustomThawIcon
        settings.general.customThawIconIsTemplate = customThawIconIsTemplate
        settings.general.thawIcon = thawIcon
        settings.thawBar.useThawBar = useThawBar
        settings.thawBar.useThawBarOnlyOnNotchedDisplay = useThawBarOnlyOnNotchedDisplay
        if let useThawBarOnNativeOverflow { settings.thawBar.useThawBarOnNativeOverflow = useThawBarOnNativeOverflow }
        settings.thawBar.thawBarLocation = thawBarLocation
        settings.thawBar.thawBarLocationOnHotkey = thawBarLocationOnHotkey
        if let showAppIconsInLayout { settings.layout.showAppIconsInLayout = showAppIconsInLayout }
        settings.visibility.showOnClick = showOnClick
        settings.visibility.showOnHover = showOnHover
        settings.visibility.showOnScroll = showOnScroll
        settings.visibility.autoRehide = autoRehide
        settings.visibility.rehideStrategy = strategy
        settings.visibility.rehideInterval = rehideInterval
        settings.visibility.tempShowInterval = tempShowInterval
    }

    enum CodingKeys: String, CodingKey {
        // The Ice-era key strings are pinned: profiles already written to
        // disk use them, and changing them would silently drop settings.
        case showThawIcon = "showIceIcon"
        case thawIcon = "iceIcon"
        case lastCustomThawIcon = "lastCustomIceIcon"
        case customThawIconIsTemplate = "customIceIconIsTemplate"
        case useThawBar = "useIceBar"
        case useThawBarOnlyOnNotchedDisplay = "useIceBarOnlyOnNotchedDisplay"
        case useThawBarOnNativeOverflow
        case thawBarLocation = "iceBarLocation"
        case thawBarLocationOnHotkey = "iceBarLocationOnHotkey"
        case showAppIconsInLayout = "showAppIconsInLayout"
        case showOnClick
        case showOnHover
        case showOnScroll
        case autoRehide
        case rehideStrategyRawValue
        case rehideInterval
        case tempShowInterval
    }
}

nonisolated extension GeneralSettingsSnapshot {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        showThawIcon = try container.decode(.showThawIcon, default: Self.defaults.showThawIcon)
        thawIcon = try container.decode(.thawIcon, default: Self.defaults.thawIcon)
        lastCustomThawIcon = try container.decodeIfPresent(ControlItemImageSet.self, forKey: .lastCustomThawIcon)
        customThawIconIsTemplate = try container.decode(.customThawIconIsTemplate, default: Self.defaults.customThawIconIsTemplate)
        useThawBar = try container.decode(.useThawBar, default: Self.defaults.useThawBar)
        useThawBarOnlyOnNotchedDisplay = try container.decode(.useThawBarOnlyOnNotchedDisplay, default: Self.defaults.useThawBarOnlyOnNotchedDisplay)
        useThawBarOnNativeOverflow = try container.decodeIfPresent(Bool.self, forKey: .useThawBarOnNativeOverflow)
        thawBarLocation = try container.decode(.thawBarLocation, default: Self.defaults.thawBarLocation)
        showAppIconsInLayout = try container.decodeIfPresent(Bool.self, forKey: .showAppIconsInLayout)
        thawBarLocationOnHotkey = try container.decode(.thawBarLocationOnHotkey, default: Self.defaults.thawBarLocationOnHotkey)
        showOnClick = try container.decode(.showOnClick, default: Self.defaults.showOnClick)
        showOnHover = try container.decode(.showOnHover, default: Self.defaults.showOnHover)
        showOnScroll = try container.decode(.showOnScroll, default: Self.defaults.showOnScroll)
        autoRehide = try container.decode(.autoRehide, default: Self.defaults.autoRehide)
        rehideStrategyRawValue = try container.decode(.rehideStrategyRawValue, default: Self.defaults.rehideStrategyRawValue)
        rehideInterval = try container.decode(.rehideInterval, default: Self.defaults.rehideInterval)
        tempShowInterval = try container.decode(.tempShowInterval, default: Self.defaults.tempShowInterval)
    }
}

// MARK: - AdvancedSettingsSnapshot

/// A codable snapshot of all Advanced settings properties.
nonisolated struct AdvancedSettingsSnapshot: Codable {
    var enableAlwaysHiddenSection: Bool
    var showAllSectionsOnUserDrag: Bool
    var sectionDividerStyle: Int
    var hideApplicationMenus: Bool
    var enableSecondaryContextMenu: Bool
    var showOnHoverDelay: TimeInterval
    var tooltipDelay: TimeInterval
    var showMenuBarTooltips: Bool
    var iconRefreshInterval: TimeInterval
    var autoZenWhileSharingScreen: Bool
    var enableDiagnosticLogging: Bool
    var enableMenuBarItemOverflow: Bool
    // Apple-item hiding follows the hiding method, which profiles do not switch, so older profiles' value is ignored.

    /// The value every field takes when a profile predates it.
    static let defaults = AdvancedSettingsSnapshot(
        enableAlwaysHiddenSection: Defaults.DefaultValue.enableAlwaysHiddenSection,
        showAllSectionsOnUserDrag: Defaults.DefaultValue.showAllSectionsOnUserDrag,
        sectionDividerStyle: Defaults.DefaultValue.sectionDividerStyle.rawValue,
        hideApplicationMenus: Defaults.DefaultValue.hideApplicationMenus,
        enableSecondaryContextMenu: Defaults.DefaultValue.enableSecondaryContextMenu,
        showOnHoverDelay: Defaults.DefaultValue.showOnHoverDelay,
        tooltipDelay: Defaults.DefaultValue.tooltipDelay,
        showMenuBarTooltips: Defaults.DefaultValue.showMenuBarTooltips,
        iconRefreshInterval: Defaults.DefaultValue.iconRefreshInterval,
        autoZenWhileSharingScreen: Defaults.DefaultValue.autoZenWhileSharingScreen,
        enableDiagnosticLogging: Defaults.DefaultValue.enableDiagnosticLogging,
        enableMenuBarItemOverflow: Defaults.DefaultValue.enableMenuBarItemOverflow
    )

    @MainActor
    static func capture(from settings: AppSettings) -> AdvancedSettingsSnapshot {
        AdvancedSettingsSnapshot(
            enableAlwaysHiddenSection: settings.layout.enableAlwaysHiddenSection,
            showAllSectionsOnUserDrag: settings.layout.showAllSectionsOnUserDrag,
            sectionDividerStyle: settings.layout.sectionDividerStyle.rawValue,
            hideApplicationMenus: settings.general.hideApplicationMenus,
            enableSecondaryContextMenu: settings.general.enableSecondaryContextMenu,
            showOnHoverDelay: settings.visibility.showOnHoverDelay,
            tooltipDelay: settings.visibility.tooltipDelay,
            showMenuBarTooltips: settings.visibility.showMenuBarTooltips,
            iconRefreshInterval: settings.layout.iconRefreshInterval,
            autoZenWhileSharingScreen: settings.visibility.autoZenWhileSharingScreen,
            enableDiagnosticLogging: settings.tools.enableDiagnosticLogging,
            enableMenuBarItemOverflow: Defaults.DefaultValue.enableMenuBarItemOverflow // Automatic overflow is a global preference.
        )
    }

    @MainActor
    func apply(to settings: AppSettings, applyingSectionSwitch: Bool = true) {
        guard hasValidSettings, let style = SectionDividerStyle(rawValue: sectionDividerStyle) else { return }
        if applyingSectionSwitch { settings.layout.enableAlwaysHiddenSection = enableAlwaysHiddenSection }
        settings.layout.showAllSectionsOnUserDrag = showAllSectionsOnUserDrag
        settings.layout.sectionDividerStyle = style
        settings.general.hideApplicationMenus = hideApplicationMenus
        settings.general.enableSecondaryContextMenu = enableSecondaryContextMenu
        settings.visibility.showOnHoverDelay = showOnHoverDelay
        settings.visibility.tooltipDelay = tooltipDelay
        settings.visibility.showMenuBarTooltips = showMenuBarTooltips
        settings.layout.iconRefreshInterval = iconRefreshInterval
        settings.visibility.autoZenWhileSharingScreen = autoZenWhileSharingScreen
        settings.tools.enableDiagnosticLogging = enableDiagnosticLogging
        // The legacy overflow field is read for compatibility. Profiles never enable automatic hiding.
    }
}

nonisolated extension AdvancedSettingsSnapshot {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enableAlwaysHiddenSection = try container.decode(
            .enableAlwaysHiddenSection, default: Self.defaults.enableAlwaysHiddenSection
        )
        showAllSectionsOnUserDrag = try container.decode(
            .showAllSectionsOnUserDrag, default: Self.defaults.showAllSectionsOnUserDrag
        )
        sectionDividerStyle = try container.decode(
            .sectionDividerStyle, default: Self.defaults.sectionDividerStyle
        )
        hideApplicationMenus = try container.decode(
            .hideApplicationMenus, default: Self.defaults.hideApplicationMenus
        )
        enableSecondaryContextMenu = try container.decode(
            .enableSecondaryContextMenu, default: Self.defaults.enableSecondaryContextMenu
        )
        showOnHoverDelay = try container.decode(
            .showOnHoverDelay, default: Self.defaults.showOnHoverDelay
        )
        tooltipDelay = try container.decode(.tooltipDelay, default: Self.defaults.tooltipDelay)
        showMenuBarTooltips = try container.decode(
            .showMenuBarTooltips, default: Self.defaults.showMenuBarTooltips
        )
        iconRefreshInterval = try container.decode(
            .iconRefreshInterval, default: Self.defaults.iconRefreshInterval
        )
        autoZenWhileSharingScreen = try container.decode(
            .autoZenWhileSharingScreen, default: Self.defaults.autoZenWhileSharingScreen
        )
        enableDiagnosticLogging = try container.decode(
            .enableDiagnosticLogging, default: Self.defaults.enableDiagnosticLogging
        )
        enableMenuBarItemOverflow = try container.decode(
            .enableMenuBarItemOverflow, default: Self.defaults.enableMenuBarItemOverflow
        )
    }
}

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
