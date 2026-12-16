//
//  IceImporter.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Builds a Rebrab import from Ice's preferences.
///
/// Ice keeps its settings in its defaults domain and offers no export, so a
/// file is a copy of that domain, such as `defaults export <ice's bundle identifier> -`.
/// Ice does not store where each item sits in its preferences, so the profile
/// carries Ice's settings, appearance and shortcuts and leaves the layout alone.
nonisolated enum IceImporter {
    /// Keys Ice writes; one of them marks a domain as Ice's.
    static let fingerprintKeys = [
        "ShowOnHover", "ShowOnScroll", "ShowOnClick", "AutoRehide", "RehideInterval", "HideApplicationMenus",
        "EnableAlwaysHiddenSection", "MenuBarAppearanceConfigurationV2", "UseIceBar", "ShowIceIcon", "IceIcon",
        "ShowSectionDividers", "ShowContextMenuOnRightClick",
    ]

    static let profileName = "Ice"
    /// The largest appearance document read.
    static let maxAppearanceBytes = 1024 * 1024

    static func isIceDomain(_ domain: [String: Any]) -> Bool {
        fingerprintKeys.contains { domain[$0] != nil }
    }

    /// - Parameters:
    ///   - domain: Ice's preferences, from its defaults domain or a copy of its preferences file.
    ///   - base: Rebrab's current profile content. Imported settings are laid over it, so applying
    ///     the profile changes only what Ice set. Nil starts from Rebrab's defaults.
    static func makeImport(domain: [String: Any], base: ProfileContent? = nil) throws -> MenuBarAppImport {
        guard isIceDomain(domain) else {
            if Bartender7Importer.isBartenderDomain(domain) {
                throw MenuBarAppImportError.looksLike(Bartender6Importer.isBartender6Domain(domain) ? .bartender6 : .bartender7, picked: .ice)
            }
            throw MenuBarAppImportError.notThisApp(.ice)
        }
        let base = base ?? Bartender7ProfileTemplate.defaultBase
        let settings = IceSettings(domain: domain, general: base.generalSettings, advanced: base.advancedSettings)
        var report = settings.report
        var consumed = settings.consumedKeys
        var content = base
        content.generalSettings = settings.general
        content.advancedSettings = settings.advanced
        settings.bar.apply(to: &content)
        content.storesAlwaysHiddenSection = true

        consumed.insert("MenuBarAppearanceConfigurationV2")
        if let appearance = appearance(in: domain, report: &report) {
            content.appearanceConfiguration = appearance
        }
        consumed.insert("Hotkeys")
        content.hotkeys = base.hotkeys.merging(hotkeys(in: domain, report: &report)) { _, ice in ice }
        // Ice keeps each item's place in the menu bar itself, which Rebrab reads from the live bar.
        report.notImported(.layout, .literal("menu bar layout"), reason: .iceLayout)
        // Scripts belong to Rebrab's own profiles; an imported one starts without any.
        content.automation = nil

        ImportLeftovers.report(
            keys: domain.keys,
            consumed: consumed,
            isBookkeeping: { key in IceSettings.internalPrefixes.contains { key.hasPrefix($0) } },
            into: &report
        )
        let entry = ProfileExportEntry(profile: Profile(name: profileName, content: content))
        report.imported(.presets, profileName)
        return MenuBarAppImport(source: .ice, bundle: ProfileExportBundle(entries: [entry]), selectedProfileIndex: 0, setsLayout: false, report: report)
    }

    static func makeImport(preferencesFile data: Data, base: ProfileContent? = nil) throws -> MenuBarAppImport {
        try makeImport(domain: MenuBarAppImportFiles.propertyList(data), base: base)
    }

    /// Ice stores its appearance as JSON in Data, the format Rebrab kept.
    private static func appearance(in domain: [String: Any], report: inout Bartender7ImportReport) -> MenuBarAppearanceConfigurationV2? {
        let key = "MenuBarAppearanceConfigurationV2"
        guard let value = domain[key] else { return nil }
        guard let data = value as? Data, data.count <= maxAppearanceBytes,
              let configuration = try? JSONDecoder().decode(MenuBarAppearanceConfigurationV2.self, from: data)
        else {
            report.notImported(.styling, key, reason: .unreadable)
            return nil
        }
        report.imported(.styling, .literal("menu bar appearance"))
        return configuration
    }

    /// Ice's shortcuts, by action, for the actions Rebrab has that hold a shortcut Rebrab can register.
    private static func hotkeys(in domain: [String: Any], report: inout Bartender7ImportReport) -> [String: Data] {
        guard let stored = domain["Hotkeys"] else { return [:] }
        guard let bindings = stored as? [String: Any] else {
            report.notImported(.hotkeys, "Hotkeys", reason: .unreadable)
            return [:]
        }
        var hotkeys = [String: Data]()
        let actions = Set(HotkeyAction.settingsActions.map(\.rawValue))
        for name in bindings.keys.sorted().prefix(Bartender7Values.maxListCount) {
            guard actions.contains(name) else {
                report.notImported(.hotkeys, name, reason: .shortcutNotRecognized)
                continue
            }
            guard let data = bindings[name] as? Data else {
                report.notImported(.hotkeys, name, reason: .shortcutUnreadable)
                continue
            }
            do {
                // A stored JSON null is a cleared shortcut, which carries nothing over.
                guard try HotkeyBindingStore.combination(from: data) != nil else { continue }
                hotkeys[name] = data
                report.imported(.hotkeys, name)
            } catch {
                report.notImported(.hotkeys, name, reason: .shortcutUnreadable)
            }
        }
        return hotkeys
    }
}
