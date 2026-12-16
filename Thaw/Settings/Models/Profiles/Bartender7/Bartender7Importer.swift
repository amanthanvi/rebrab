//
//  Bartender7Importer.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawUI

/// Everything a Bartender 7 import produces. Nothing here has been written:
/// the profiles go through the profile import path, the triggers into the
/// Triggers module's store, and the Compatibility originals into the
/// per-app hiding journal, each by its owner.
nonisolated struct Bartender7Import {
    /// One Rebrab profile per Bartender preset, in the profile export format.
    var bundle: ProfileExportBundle
    /// The position in bundle.entries of the profile made from the preset Bartender had selected.
    var selectedProfileIndex: Int?
    var triggers: [Bartender7TriggerDraft]
    var compatibility: Bartender7Compatibility
    var report: Bartender7ImportReport
}

nonisolated enum Bartender7ImportError: LocalizedError, Equatable {
    case notBartenderPreferences

    var errorDescription: String? {
        String(localized: "These aren't Bartender 7 settings.")
    }
}

/// Builds a Rebrab import from Bartender 7 preferences and configuration exports.
nonisolated enum Bartender7Importer {
    nonisolated struct Environment {
        /// Bundle identifiers of installed apps, which settle how Bartender's hyphenated
        /// item names split; Bartender7Source.installedBundleIDs(namedIn:) finds them.
        /// An older item name whose app is not here is reported instead of guessed.
        var knownBundleIDs: Set<String> = []
        /// An app's display name for a trigger, given its bundle identifier.
        var appName: (String) -> String = { $0.split(separator: ".").last.map(String.init) ?? $0 }
        /// Rebrab's current profile content. Imported profiles start from it, so
        /// applying one changes only what Bartender set. Nil starts from Rebrab's defaults.
        var base: ProfileContent?
        /// Connected displays are the ones whose notch state the import can determine.
        var screens: [NewDisplayBarSeed.Screen] = []
        /// Every shortcut Rebrab has saved, in its four stores (HotkeyConflicts.saved()). A preset's shortcut one of them
        /// holds isn't imported, as ProfileApplyShortcuts.adopt would refuse it (#526).
        var savedShortcuts: [HotkeyOwner: KeyCombination] = [:]
    }

    /// Keys only Bartender 7 writes; at least one must be present. Presets
    /// alone don't count, because a converted configuration file always has them;
    /// such a file passes through its format marker instead.
    static let fingerprintKeys = [
        "ProfileSettings", "GoldenGateProfileSchemaVersion", "GoldenGateHiddenItemOrderKeys", "GoldenGateAlwaysHiddenItemOrderKeys",
        "TriggerSettings", "GoldenGateTriggerDocument", "UseBartenderBar", "topShelfEnabled",
        Bartender7Source.configurationMarkerKey,
    ]

    static func isBartenderDomain(_ domain: [String: Any]) -> Bool {
        fingerprintKeys.contains { domain[$0] != nil }
    }

    /// - Parameters:
    ///   - domain: Bartender's preferences, from its defaults domain, a copy of its
    ///     preferences file, or a converted configuration file.
    ///   - compatibilityBackups: The files in Bartender's Compatibility Backups folder, oldest first.
    /// - Throws: Bartender7ImportError when the domain holds no Bartender 7 keys,
    ///   or ProfileImportPolicy.ImportError when it holds more presets than one import may.
    static func makeImport(
        domain: [String: Any],
        compatibilityBackups: [Data] = [],
        environment: Environment = Environment()
    ) throws -> Bartender7Import {
        guard isBartenderDomain(domain) else {
            throw Bartender7ImportError.notBartenderPreferences
        }
        let known = environment.knownBundleIDs.union(bundleIDs(mentionedIn: domain)).union(Bartender7ItemKey.hostBundleIDs)
        var report = Bartender7ImportReport()
        var consumed = Bartender7Styling.keys.union(Bartender7Compatibility.keys)

        let base = environment.base ?? Bartender7ProfileTemplate.defaultBase
        let settings = Bartender7Settings(domain: domain, general: base.generalSettings, advanced: base.advancedSettings)
        var shortcuts = Bartender7Shortcuts(domain: domain, knownBundleIDs: known)
        shortcuts.checkConflicts(over: base, saved: environment.savedShortcuts)
        let (styling, stylingReport) = Bartender7Styling.read(domain: domain)
        let compatibility = Bartender7Compatibility(domain: domain, backups: compatibilityBackups)
        consumed.formUnion(settings.consumedKeys)
        consumed.formUnion(shortcuts.consumedKeys)
        [settings.report, shortcuts.report, stylingReport].forEach { report.append(contentsOf: $0) }
        if shortcuts.actions[Bartender7Shortcuts.showAllAction] != nil {
            report.imported(.hotkeys, .literal("Always Hidden section"), note: "Switched on so the Show all items shortcut has something to reveal")
        }

        var appearanceReport = Bartender7ImportReport()
        let appearance = styling?.appearance(over: base.appearanceConfiguration, report: &appearanceReport)
        report.append(contentsOf: appearanceReport)
        let (layouts, selectedIndex) = chooseLayouts(domain: domain, report: &report)
        guard layouts.count <= ProfileImportPolicy.maxEntries else {
            throw ProfileImportPolicy.ImportError.tooManyProfiles(layouts.count)
        }
        let template = Bartender7ProfileTemplate(base: base, settings: settings, shortcuts: shortcuts, appearance: appearance, screens: environment.screens)
        reportBarRestriction(settings.bar, base: base, screens: environment.screens, into: &report)
        let entries = profiles(for: layouts, template: template, known: known, saved: environment.savedShortcuts, report: &report)
        if entries.isEmpty {
            report.markNotApplied(where: { _ in true }, reason: .noSavedLayout)
        }
        var triggers = Bartender7TriggerReader(knownBundleIDs: known, appName: environment.appName, layouts: layouts, entries: entries)
        triggers.read(domain: domain)
        report.append(contentsOf: triggers.report)
        reportCompatibility(compatibility, into: &report)
        reportUnmatchedPresetShortcuts(shortcuts, layouts: layouts, into: &report)
        reportLeftovers(domain: domain, consumed: consumed, into: &report)
        return Bartender7Import(
            bundle: ProfileExportBundle(entries: entries),
            selectedProfileIndex: selectedIndex,
            triggers: triggers.drafts,
            compatibility: compatibility,
            report: report
        )
    }

    private static func reportBarRestriction(
        _ bar: ImportedBarSettings,
        base: ProfileContent,
        screens: [NewDisplayBarSeed.Screen],
        into report: inout Bartender7ImportReport
    ) {
        guard bar.onlyOnNotched == true else { return }
        if bar.isEnabled == true, !Set(base.displayConfigurations.keys).isSubset(of: Set(screens.map(\.uuid))) {
            report.notImported(.bartenderBar, .literal("Notch restriction for disconnected displays"), reason: .disconnectedDisplay)
        }
        if bar.isEnabled == nil, base.globalDisplayConfiguration.useThawBar || base.displayConfigurations.values.contains(where: \.useThawBar) {
            report.notImported(.bartenderBar, .literal("Notch restriction for existing displays"), reason: .unspecifiedBar)
        }
    }

    /// The layouts to import and which of them Bartender had selected.
    ///
    /// The macOS 27 presets win, unless Bartender is in Simple layout mode: that
    /// mode skips presets and keeps the layout in the older format, so the older
    /// layouts are what the person sees.
    static func chooseLayouts(domain: [String: Any], report: inout Bartender7ImportReport) -> ([Bartender7Layout], Int?) {
        let presets = Bartender7Layout.presets(from: domain["GoldenGateProfiles"])
        let legacy = Bartender7Layout.legacyProfiles(from: domain["ProfileSettings"])
        let simpleMode = Bartender7Values.bool(domain["SimpleLayoutModeEnabled"]) == true
        // Simple layout mode alone decides: its layout lives in the older keys even when no older preset exists.
        if !presets.isEmpty, !simpleMode {
            for profile in legacy {
                report.notImported(.presets, profile.name, reason: .replacedPreset)
            }
            presets.forEach { report.imported(.presets, $0.name) }
            let selectedID = Bartender7Values.string(domain["GoldenGateSelectedProfileID"]).map(Bartender7Layout.presetID)
            return (presets, presets.firstIndex { $0.id == selectedID })
        }
        for preset in presets {
            report.notImported(.presets, preset.name, reason: .simpleLayoutPreset)
        }
        return legacyLayouts(domain: domain, legacy: legacy, report: &report)
    }

    /// Bartender's current layout first, selected because it is the one in use,
    /// then its other older presets.
    private static func legacyLayouts(
        domain: [String: Any],
        legacy: [Bartender7Layout],
        report: inout Bartender7ImportReport
    ) -> ([Bartender7Layout], Int?) {
        let active = legacy.first { $0.id == Bartender7Layout.activeProfileKey }
        let current = Bartender7Layout.currentLayout(domain: domain, legacyActive: active) ?? active
        let layouts = [current].compactMap(\.self) + legacy.filter { $0.id != Bartender7Layout.activeProfileKey }
        if layouts.isEmpty {
            report.notImported(.presets, .literal("layout"), reason: .noSavedLayout)
        }
        layouts.forEach { report.imported(.presets, $0.name) }
        return (layouts, current == nil ? nil : 0)
    }

    /// Bundle identifiers Bartender itself recorded, which help split its older item names.
    static func bundleIDs(mentionedIn domain: [String: Any]) -> Set<String> {
        var ids = Set<String>()
        let catalog = Bartender7Values.dictionary(domain["GoldenGateColdStartCatalogV1"])
        let records = Bartender7Values.array(Bartender7Values.dictionary(catalog?["catalog"])?["records"]) ?? []
        for case let record as [String: Any] in records {
            ids.formUnion(Bartender7Values.strings(record["bundleIdentifiers"]))
        }
        for case let hotkey as [String: Any] in Bartender7Values.array(domain["per-item-hotkeys"]) ?? [] {
            if let id = Bartender7Values.string(hotkey["appBundleIdentifier"]) {
                ids.insert(id)
            }
        }
        return ids
    }

    /// One profile per layout. The write adopts their shortcuts in this order and refuses what canAdopt refuses, so a
    /// shortcut it would refuse is left off its profile and reported here first (#526).
    private static func profiles(
        for layouts: [Bartender7Layout],
        template: Bartender7ProfileTemplate,
        known: Set<String>,
        saved: [HotkeyOwner: KeyCombination],
        report: inout Bartender7ImportReport
    ) -> [ProfileExportEntry] {
        var claims = ProfileApplyShortcuts.Claims(saved: saved)
        // A preset cannot also use an incoming action or item's key to switch profiles.
        for combination in Array(template.shortcuts.actions.values) + template.shortcuts.items.values {
            _ = claims.claim(combination)
        }
        // ProfileAssociations assigns a repeated display to the last profile in write order.
        let lastDisplayOwners = Dictionary(layouts.enumerated().compactMap { index, layout -> (Set<String>, Int)? in
            guard let displays = layout.displayIdentifiers, !displays.isEmpty else { return nil }
            return (displays, index)
        }, uniquingKeysWith: { _, last in last })
        var refused = [String: ProfileApplyShortcuts.Refusal]()
        var kept = Set<String>()
        let entries = layouts.enumerated().map { index, layout in
            var (entry, layoutReport) = template.entry(for: layout, knownBundleIDs: known)
            if let displays = layout.displayIdentifiers, !displays.isEmpty, lastDisplayOwners[displays] != index {
                entry.associatedDisplayUUID = nil
                entry.associatedDisplaySet = nil
                layoutReport.markNotApplied(where: { $0.activation == .association }, reason: .displayTaken)
            }
            if let subject = template.shortcuts.presetKeys[layout.id], entry.applyShortcut != nil {
                if let refusal = claims.claim(entry.applyShortcut) {
                    entry.applyShortcut = nil
                    refused[subject] = refusal
                } else {
                    kept.insert(subject)
                }
            }
            report.append(contentsOf: layoutReport)
            return entry
        }
        // Layouts that share a preset id share its one report row, which stays imported while one of them keeps it.
        for (subject, refusal) in refused where !kept.contains(subject) {
            report.markNotApplied(where: { $0.area == .hotkeys && $0.subject == subject }, reason: refusal.reason)
        }
        return entries
    }

    /// A preset's shortcut goes on the profile made from that preset, so it carries over only when the preset does.
    /// Simple layout mode imports no macOS 27 preset, and a shortcut can outlive its preset (#518).
    private static func reportUnmatchedPresetShortcuts(
        _ shortcuts: Bartender7Shortcuts,
        layouts: [Bartender7Layout],
        into report: inout Bartender7ImportReport
    ) {
        let imported = Set(layouts.map(\.id))
        let lost = Set(shortcuts.presets.keys.filter { !imported.contains($0) }.compactMap { shortcuts.presetKeys[$0] })
        report.markNotApplied(where: { $0.area == .hotkeys && lost.contains($0.subject) }, reason: .presetNotImported)
    }

    private static func reportCompatibility(_ compatibility: Bartender7Compatibility, into report: inout Bartender7ImportReport) {
        guard !compatibility.isEmpty else { return }
        let note: LocalizedStringResource = "Kept as the original values Rebrab restores"
        if !compatibility.originalAllowedStates.isEmpty {
            let count = compatibility.originalAllowedStates.count
            report.imported(
                .compatibility,
                .init(id: "Allow in the Menu Bar originals for \(count) app(s)", caption: "Allow in the Menu Bar originals for \(count) app(s)"),
                note: note
            )
        }
        if !compatibility.originalSystemItemValues.isEmpty {
            let count = compatibility.originalSystemItemValues.count
            report.imported(
                .compatibility,
                .init(id: "Apple item originals for \(count) item(s)", caption: "Apple item originals for \(count) item(s)"),
                note: note
            )
        }
        if !compatibility.originalPositions.isEmpty {
            let count = compatibility.originalPositions.count
            report.imported(
                .compatibility,
                .init(id: "MenuBarAgent position originals for \(count) item(s)", caption: "MenuBarAgent position originals for \(count) item(s)"),
                note: note
            )
        }
    }

    /// The most leftover keys named one by one; the rest are counted in one entry.
    static let maxLeftoverEntries = 500

    private static func reportLeftovers(domain: [String: Any], consumed: Set<String>, into report: inout Bartender7ImportReport) {
        let leftovers = domain.keys.filter { !consumed.contains($0) }.sorted()
        if leftovers.count > maxLeftoverEntries {
            report.notImported(.other, .moreSettings(leftovers.count - maxLeftoverEntries), reason: .unrecognized)
        }
        for key in leftovers.prefix(maxLeftoverEntries) {
            // Standard hiding is Rebrab's default, so only Compatibility needs a word.
            if key == "GoldenGateHidingMode", Bartender7TriggerReader.taggedCase(domain[key])?.tag != "compatibility" {
                continue
            }
            if let entry = Bartender7SettingKeys.classify(key) {
                report.notImported(entry.area, key, reason: entry.reason)
            }
        }
    }
}
