//
//  SettingsBackupContent.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A local preference snapshot. Restore goes through the live models and a closed set of choices.
/// A backup cannot grant access, enable code or network traffic, select a profile or change the hiding method.
nonisolated struct SettingsBackupContent: Codable {
    let version: Int
    let visibility: SyncPreferences
    let switches: [String: Bool]
    let settingsAppearance: Int
    let searchStyle: String
    let searchPosition: String
    let arrival: String?
    let revealRoom: String?
    let divider: Int
    let refreshInterval: Double
    let orderTimeout: Double
    let screenCornerRadius: Double
    let appearance: MenuBarAppearanceConfigurationV2?
    /// Missing in early snapshots. An empty dictionary, unlike an absent one, removes later overrides.
    let spaceOverrides: [String: MenuBarAppearanceConfigurationV2]?
    let barLocation: ThawBarLocation
    let temporaryItemPlacement: TemporaryItemPlacement?
    /// Missing in earlier snapshots.
    let hoverArea: String?
    // Local checkpoints require these four fields. The portable format forbids all four.
    let template: DisplayThawBarConfiguration?
    let displays: [String: DisplayThawBarConfiguration]?
    let wideDisplay: Bool?
    let minimumWidth: Double?
    let confirmProfileSwitches: Bool
    let showSearchShortcuts: Bool

    private static let timeoutRange: ClosedRange<Double> = 0 ... 300
    private static let cornerRange: ClosedRange<Double> = 0 ... 512
    private static let widthRange: ClosedRange<Double> = 0 ... 100_000
    private static let spaceLimit = 512

    /// Only a local choice can authorize automatic hiding or change how the current controller makes room.
    private static let localOnly: Set<Defaults.Key> = [
        .automaticOverflow, .makeRoomForOverflow, .enableExperimentalOverflowPrevention, .autoZenWhileSharingScreen,
        .enableAlwaysHiddenSection, .enableControlItemPanel,
    ]

    /// These controls were added while version 1 was in use. An omitted switch leaves its current choice alone.
    private static let laterChoices: Set<Defaults.Key> = [
        .showNotifications, .showAppIconsInLayout, .automaticOverflow, .makeRoomForOverflow, .zenKeepsControls, .guardMovingItemClicks,
        .requireOptionForSpacerEdit,
    ]

    /// Switches an older backup can hold and nothing reads any more. They are ignored, never a reason to refuse the file.
    private static let retiredChoices: Set<String> = [MigrationManager.overflowBarKey]

    @MainActor
    private static let choices: [Defaults.Key: ReferenceWritableKeyPath<AppSettings, Bool>] = [
        .showThawIcon: \.general.showThawIcon,
        .showNotifications: \.general.showNotifications,
        .showDockIconWithSettings: \.general.showDockIconWithSettings,
        .customThawIconIsTemplate: \.general.customThawIconIsTemplate,
        .simpleMode: \.general.simpleMode,
        .simpleModeShowsPreview: \.general.simpleModeShowsPreview,
        .showSettingDescriptions: \.general.showSettingDescriptions,
        .hideApplicationMenus: \.general.hideApplicationMenus,
        .enableDesktopMenuHiding: \.general.enableDesktopMenuHiding,
        .enableSecondaryContextMenu: \.general.enableSecondaryContextMenu,
        .showAppIconsInLayout: \.layout.showAppIconsInLayout,
        .requireOptionForSpacerEdit: \.layout.requireOptionForSpacerEdit,
        .enableAlwaysHiddenSection: \.layout.enableAlwaysHiddenSection,
        .showAllSectionsOnUserDrag: \.layout.showAllSectionsOnUserDrag,
        .customSectionDividerIsTemplate: \.layout.customSectionDividerIsTemplate,
        .automaticOverflow: \.layout.enableMenuBarItemOverflow,
        .makeRoomForOverflow: \.layout.makeRoomForOverflow,
        .enableExperimentalOverflowPrevention: \.layout.enableExperimentalOverflowPrevention,
        .alwaysUseAppIconForMenuBarItems: \.layout.alwaysUseAppIconForMenuBarItems,
        .autoZenWhileSharingScreen: \.visibility.autoZenWhileSharingScreen,
        .zenKeepsControls: \.visibility.zenKeepsControls,
        .enableMenuBarItemDescenders: \.visibility.enableMenuBarItemDescenders,
        .enableSwapBar: \.visibility.enableSwapBar,
        .swapOnThawIconClick: \.visibility.swapOnThawIconClick,
        .showAlwaysHiddenOnIconDoubleClick: \.visibility.showAlwaysHiddenOnIconDoubleClick,
        .lockThawBarPosition: \.thawBar.lockThawBarPosition,
        .openHiddenItemsInMenuBar: \.thawBar.openHiddenItemsInMenuBar,
        .showAppIconsInThawBar: \.thawBar.showAppIconsInThawBar,
        .guardMovingItemClicks: \.thawBar.guardMovingItemClicks,
        .useThawBar: \.thawBar.useThawBar,
        .useThawBarOnlyOnNotchedDisplay: \.thawBar.useThawBarOnlyOnNotchedDisplay,
        .thawBarLocationOnHotkey: \.thawBar.thawBarLocationOnHotkey,
        .roundScreenCorners: \.appearance.roundScreenCorners,
        .showSpaceIndicator: \.spaces.showSpaceIndicator,
        .enableControlItemPanel: \.widgets.enableControlItemPanel,
    ]

    @MainActor
    init(_ settings: AppSettings, repairing: Bool = false, portable: Bool = false) {
        func number(_ value: Double, in range: ClosedRange<Double>, fallback: Double) -> Double {
            repairing && !range.contains(value) ? fallback : value
        }
        typealias Value = Defaults.DefaultValue
        typealias Bounds = ProfileSettingsBounds
        version = 1
        var general = GeneralSettingsSnapshot.capture(from: settings)
        var advanced = AdvancedSettingsSnapshot.capture(from: settings)
        general.rehideInterval = number(general.rehideInterval, in: Bounds.interval, fallback: Value.rehideInterval)
        general.tempShowInterval = number(general.tempShowInterval, in: Bounds.interval, fallback: Value.tempShowInterval)
        advanced.showOnHoverDelay = number(advanced.showOnHoverDelay, in: Bounds.delay, fallback: Value.showOnHoverDelay)
        advanced.tooltipDelay = number(advanced.tooltipDelay, in: Bounds.delay, fallback: Value.tooltipDelay)
        visibility = SyncPreferences(general: general, advanced: advanced)
        let paths = Self.choices.filter { !portable || !Self.localOnly.contains($0.key) }
        switches = Dictionary(uniqueKeysWithValues: paths.map { ($0.key.rawValue, settings[keyPath: $0.value]) })
        settingsAppearance = settings.general.settingsAppearance.rawValue
        searchStyle = settings.visibility.menuBarSearchPresentation.rawValue
        searchPosition = settings.visibility.menuBarSearchPlacement.rawValue
        arrival = portable ? nil : settings.layout.newAppArrival.rawValue
        revealRoom = portable ? nil : settings.layout.revealRoom.rawValue
        divider = settings.layout.sectionDividerStyle.rawValue
        refreshInterval = number(settings.layout.iconRefreshInterval, in: Bounds.interval, fallback: Value.iconRefreshInterval)
        orderTimeout = number(settings.layout.menuBarOrderFulfillmentTimeout, in: Self.timeoutRange, fallback: Value.menuBarOrderFulfillmentTimeout)
        screenCornerRadius = number(settings.appearance.screenCornerRadius, in: Self.cornerRange, fallback: Value.screenCornerRadius)
        let manager = settings.appState?.appearanceManager
        appearance = manager?.configuration
        spaceOverrides = portable ? nil : manager.map { owner in
            guard repairing else { return owner.spaceOverrides }
            return Self.recover(owner.spaceOverrides, limit: Self.spaceLimit, validKey: Self.validSpace)
        }
        barLocation = settings.thawBar.thawBarLocation
        temporaryItemPlacement = settings.thawBar.temporaryItemPlacement
        hoverArea = settings.visibility.hoverArea.rawValue
        template = portable ? nil : settings.displaySettings.globalConfiguration
        let configurations = settings.displaySettings.configurations
        let valid = repairing ? Self.recover(configurations, limit: Bounds.displayLimit) { $0.utf8.count <= Bounds.displayKeyLimit } : configurations
        displays = portable ? nil : valid
        wideDisplay = portable ? nil : settings.displaySettings.wideDisplayRule.isEnabled
        minimumWidth = portable ? nil : number(settings.displaySettings.wideDisplayRule.minimumWidth, in: Self.widthRange, fallback: Value.wideDisplayMinimumWidth)
        confirmProfileSwitches = Defaults.bool(forKey: .confirmProfileSwitches)
        showSearchShortcuts = Defaults.bool(forKey: .showSearchShortcutBar)
    }

    var savedHoverArea: HoverRevealArea? {
        HoverRevealArea.saved(hoverArea, hoverIsOn: visibility.hover)
    }

    private static func recover<Value>(_ values: [String: Value], limit: Int, validKey: (String) -> Bool) -> [String: Value] {
        let keys = values.keys.filter(validKey).sorted().prefix(limit)
        return keys.reduce(into: [:]) { $0[$1] = values[$1] }
    }

    private static func validSpace(_ key: String) -> Bool {
        key.utf8.count <= 256 && !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !key.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    @MainActor
    func validate(portable: Bool = false) throws {
        if portable {
            guard template == nil, displays == nil, wideDisplay == nil, minimumWidth == nil,
                  spaceOverrides == nil, arrival == nil, revealRoom == nil
            else { throw SettingsBackups.Failure.unreadable }
        } else {
            guard template != nil, wideDisplay != nil, let minimumWidth, Self.widthRange.contains(minimumWidth),
                  let displays, ProfileSettingsBounds.validDisplays(displays),
                  let arrival, NewAppArrival(rawValue: arrival) != nil, let revealRoom, RevealRoomSetting(rawValue: revealRoom) != nil
            else { throw SettingsBackups.Failure.unreadable }
        }
        if let spaceOverrides {
            guard appearance != nil, spaceOverrides.count <= Self.spaceLimit, spaceOverrides.keys.allSatisfy(Self.validSpace)
            else { throw SettingsBackups.Failure.unreadable }
        }
        let known = Set(Self.choices.keys.filter { !portable || !Self.localOnly.contains($0) }.map(\.rawValue))
        let required = known.subtracting(Self.laterChoices.map(\.rawValue))
        guard version == 1, visibility.isValid, known.union(Self.retiredChoices).isSuperset(of: switches.keys), required.isSubset(of: switches.keys),
              ProfileSettingsBounds.interval.contains(refreshInterval), Self.timeoutRange.contains(orderTimeout),
              Self.cornerRange.contains(screenCornerRadius),
              SettingsAppearance(rawValue: settingsAppearance) != nil, SearchPresentation(storedValue: searchStyle) != nil,
              SearchPanelPlacement(rawValue: searchPosition) != nil, SectionDividerStyle(rawValue: divider) != nil
        else {
            throw SettingsBackups.Failure.unreadable
        }
    }

    @MainActor
    func apply(to settings: AppSettings, portable: Bool = false) throws {
        try validate(portable: portable)
        guard let style = SettingsAppearance(rawValue: settingsAppearance), let presentation = SearchPresentation(storedValue: searchStyle),
              let position = SearchPanelPlacement(rawValue: searchPosition), let divider = SectionDividerStyle(rawValue: divider)
        else { throw SettingsBackups.Failure.unreadable }
        try restoreLook(in: settings.appState?.appearanceManager)
        visibility.apply(to: settings.visibility)
        for (key, path) in Self.choices {
            if let value = switches[key.rawValue] { settings[keyPath: path] = value }
        }
        settings.general.settingsAppearance = style
        settings.visibility.menuBarSearchPresentation = presentation
        settings.visibility.menuBarSearchPlacement = position
        if let arrival, let value = NewAppArrival(rawValue: arrival) { settings.layout.newAppArrival = value }
        if let revealRoom, let value = RevealRoomSetting(rawValue: revealRoom) { settings.layout.revealRoom = value }
        settings.layout.sectionDividerStyle = divider
        settings.layout.iconRefreshInterval = refreshInterval
        settings.layout.menuBarOrderFulfillmentTimeout = orderTimeout
        settings.appearance.screenCornerRadius = screenCornerRadius
        settings.thawBar.thawBarLocation = barLocation
        if let temporaryItemPlacement { settings.thawBar.temporaryItemPlacement = temporaryItemPlacement }
        if let savedHoverArea { settings.visibility.hoverArea = savedHoverArea }
        if !portable, let template, let displays, let wideDisplay, let minimumWidth {
            settings.displaySettings.globalConfiguration = template
            settings.displaySettings.assignConfigurations(displays, writeOnly: true)
            settings.displaySettings.wideDisplayRule.isEnabled = wideDisplay
            settings.displaySettings.wideDisplayRule.minimumWidth = minimumWidth
        }
        Defaults.set(confirmProfileSwitches, forKey: .confirmProfileSwitches)
        Defaults.set(showSearchShortcuts, forKey: .showSearchShortcutBar)
    }

    /// The manager's adopt path intentionally does not persist. Encode both values before making any change,
    /// then save and adopt the same accent-normalized looks so reopening Settings sees the restored map.
    @MainActor
    private func restoreLook(in manager: MenuBarAppearanceManager?) throws {
        guard let manager, let appearance else { return }
        let accent = MenuBarAppearanceManager.accentColor
        let shared = appearance.withAccentColor(accent)
        let spaces = spaceOverrides?.mapValues { $0.withAccentColor(accent) }
        let encoder = JSONEncoder()
        let saved = try encoder.encode(shared)
        let overrides = try spaces.map { try encoder.encode($0) }
        Defaults.set(saved, forKey: .menuBarAppearanceConfigurationV2)
        if let overrides { Defaults.set(overrides, forKey: .menuBarAppearanceSpaceOverrides) }
        manager.adopt(configuration: shared, spaceOverrides: spaces ?? manager.spaceOverrides)
    }
}
