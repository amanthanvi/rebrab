//
//  Bartender7ProfileTemplate.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Makes one Rebrab profile per Bartender layout.
///
/// Bartender's behavior, styling and shortcuts are global while Rebrab keeps
/// them in each profile, so every profile gets the same copy of them and only
/// the layout differs. Everything Bartender has no say over, such as Rebrab's
/// item names, display settings and its other shortcuts, comes from the base,
/// so applying an imported profile changes only what Bartender set.
nonisolated struct Bartender7ProfileTemplate {
    let base: ProfileContent
    let settings: Bartender7Settings
    let shortcuts: Bartender7Shortcuts
    let appearance: MenuBarAppearanceConfigurationV2?
    let screens: [NewDisplayBarSeed.Screen]

    /// What a profile holds when the caller has no current Rebrab state to start from.
    static var defaultBase: ProfileContent {
        ProfileContent(
            generalSettings: .defaults,
            advancedSettings: .defaults,
            hotkeys: [:],
            displayConfigurations: Defaults.DefaultValue.displayThawBarConfigurations,
            appearanceConfiguration: Defaults.DefaultValue.menuBarAppearanceConfigurationV2,
            menuBarLayout: MenuBarLayoutSnapshot(savedSectionOrder: [:], pinnedHiddenBundleIDs: [], pinnedAlwaysHiddenBundleIDs: [], customNames: [:])
        )
    }

    func entry(for layout: Bartender7Layout, knownBundleIDs: Set<String>) -> (ProfileExportEntry, Bartender7ImportReport) {
        let conversion = Bartender7LayoutConversion(layout, knownBundleIDs: knownBundleIDs, base: base.menuBarLayout)
        var report = conversion.report
        var content = base
        content.generalSettings = settings.general
        content.advancedSettings = settings.advanced
        settings.bar.apply(to: &content, screens: screens, wasRestrictedToNotches: base.generalSettings.useThawBarOnlyOnNotchedDisplay)
        // Show all items reveals Always Hidden, so its shortcut does nothing unless the section is on.
        let showsAll = shortcuts.actions[Bartender7Shortcuts.showAllAction] != nil
        content.advancedSettings.enableAlwaysHiddenSection = conversion.usesAlwaysHidden || showsAll || settings.advanced.enableAlwaysHiddenSection
        content.storesAlwaysHiddenSection = true
        var hotkeys = base.hotkeys.merging(shortcuts.actions) { _, bartender in bartender }
        shortcuts.clearedActions.forEach { hotkeys[$0] = nil }
        content.hotkeys = hotkeys
        // Applying a profile sets exactly the actions it lists, so a cleared one must be
        // listed to be cleared. Nil sets only stored ones and leaves Rebrab's others alone.
        content.hotkeyActions = shortcuts.clearedActions.isEmpty ? nil : Set(hotkeys.keys).union(shortcuts.clearedActions).sorted()
        content.appearanceConfiguration = appearance ?? base.appearanceConfiguration
        content.menuBarLayout = conversion.snapshot
        let itemHotkeys = (base.menuBarLayout.itemHotkeys ?? [:]).merging(shortcuts.items) { _, bartender in bartender }
        content.menuBarLayout.itemHotkeys = itemHotkeys.isEmpty ? nil : itemHotkeys
        // Scripts belong to Rebrab's own profiles; an imported one starts without any.
        content.automation = nil

        let profile = Profile(
            name: layout.name,
            createdAt: layout.createdAt ?? Date(),
            modifiedAt: layout.updatedAt ?? layout.createdAt ?? Date(),
            content: content
        )
        var entry = ProfileExportEntry(profile: profile)
        entry.applyShortcut = shortcuts.presets[layout.id]
        if layout.displayIdentifiers.count == 1 {
            entry.associatedDisplayUUID = layout.displayIdentifiers[0]
            report.imported(.presets, "\(layout.name): automatic display", note: "Applies by itself when Rebrab sees the display under the same identifier, and takes that display from any other profile")
        } else if layout.displayIdentifiers.count > 1 {
            report.notImported(.presets, "\(layout.name): automatic displays", reason: .multipleDisplays)
        }
        return (entry, report)
    }
}
