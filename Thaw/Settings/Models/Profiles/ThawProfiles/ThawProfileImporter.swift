//
//  ThawProfileImporter.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawUI

/// Builds a Rebrab import from Thaw's saved profiles.
///
/// Rebrab keeps Thaw's profile file format, so a profile export from Thaw is a
/// profile export here, and Thaw's own profiles folder holds the same profiles
/// one file each. The importer reads them as they are and says what an import changes:
/// scripts come in switched off, and display and Space links only match on the Mac that made them.
nonisolated enum ThawProfileImporter {
    /// The newest export format this importer was written against.
    static let supportedVersion = 1

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// An export file: one profile, or every profile. savedShortcuts are Rebrab's own (HotkeyConflicts.saved()): an apply
    /// shortcut one of them holds doesn't come in, as ProfileApplyShortcuts.adopt would refuse it (#526).
    static func makeImport(exportFile data: Data, savedShortcuts: [HotkeyOwner: KeyCombination] = [:]) throws -> MenuBarAppImport {
        guard data.count <= MenuBarAppImportFiles.maxBytes else { throw MenuBarAppImportError.tooLarge }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["entries"] is [Any]
        else {
            throw MenuBarAppImportError.notThisApp(.thaw)
        }
        if let version = Bartender7Values.int(object["version"]), version > supportedVersion {
            throw MenuBarAppImportError.unsupportedVersion(.thaw, version)
        }
        guard let bundle = try? decoder().decode(ProfileExportBundle.self, from: data) else {
            throw MenuBarAppImportError.notThisApp(.thaw)
        }
        return try makeImport(bundle: bundle, savedShortcuts: savedShortcuts)
    }

    /// Profiles read from Thaw's own folder, with the links its manifest keeps beside them.
    static func makeImport(entries: [ProfileExportEntry], unreadable: [String]) throws -> MenuBarAppImport {
        try makeImport(bundle: ProfileExportBundle(entries: entries), unreadable: unreadable)
    }

    private static func makeImport(bundle: ProfileExportBundle, unreadable: [String] = [], savedShortcuts: [HotkeyOwner: KeyCombination] = [:]) throws -> MenuBarAppImport {
        try ProfileImportPolicy.validate(bundle)
        guard !bundle.entries.isEmpty || !unreadable.isEmpty else {
            throw MenuBarAppImportError.nothingToImport(.thaw)
        }
        var report = Bartender7ImportReport()
        for name in unreadable {
            report.notImported(.presets, name, reason: Bartender7ImportReason.unreadable)
        }
        var bundle = bundle
        var claims = ProfileApplyShortcuts.Claims(saved: savedShortcuts)
        for index in bundle.entries.indices {
            // The write adopts in this order and refuses what canAdopt refuses, so the preview says so first.
            if bundle.entries[index].applyShortcut != nil, let refusal = claims.claim(bundle.entries[index].applyShortcut) {
                bundle.entries[index].applyShortcut = nil
                report.notImported(.hotkeys, .applyShortcut(bundle.entries[index].profile.name), reason: refusal.reason)
            }
            describe(bundle.entries[index], into: &report)
        }
        return MenuBarAppImport(source: .thaw, bundle: bundle, selectedProfileIndex: nil, report: report)
    }

    private static func describe(_ entry: ProfileExportEntry, into report: inout Bartender7ImportReport) {
        let name = entry.profile.name
        report.imported(.presets, name)
        let layout = entry.profile.menuBarLayout
        let order = layout.itemOrder ?? layout.savedSectionOrder
        let items = order.values.reduce(0) { $0 + $1.count }
        if items > 0 {
            report.imported(.layout, .init(id: "\(name): \(items) item(s) in order", caption: "\(name): \(items) item(s) in order"))
        }
        if let groups = layout.itemGroups?.groups.count, groups > 0 {
            report.imported(.groups, .init(id: "\(name): \(groups) group(s)", caption: "\(name): \(groups) group(s)"))
        }
        if !entry.profile.hotkeys.isEmpty {
            report.imported(.hotkeys, .init(id: "\(name): shortcuts", caption: "\(name): shortcuts"))
        }
        if entry.applyShortcut != nil {
            report.imported(.hotkeys, .applyShortcut(name), activation: .applyShortcut)
        }
        if let automation = entry.profile.automation, !automation.isEmpty {
            report.imported(.other, .init(id: "\(name): scripts", caption: "\(name): scripts"), note: "Switched off until you approve them")
        }
        if entry.associatedDisplayUUID != nil {
            report.imported(
                .presets,
                .automaticDisplay(name),
                note: "Applies by itself when Rebrab sees the same display, and takes that display from any profile that has it now",
                activation: .association
            )
        }
        if entry.associatedDisplaySet != nil {
            report.importedDisplaySet(for: name)
        }
        if entry.associatedSpaceKey != nil {
            report.imported(
                .presets,
                .init(id: "\(name): automatic Space", caption: "\(name): automatic Space"),
                note: "Takes that Space from any profile that has it now. A Space from another Mac never matches.",
                activation: .association
            )
        }
    }
}
