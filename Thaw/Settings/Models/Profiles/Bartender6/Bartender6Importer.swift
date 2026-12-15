//
//  Bartender6Importer.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Builds a Rebrab import from Bartender 6's preferences.
///
/// Bartender 6 keeps each preset under ProfileSettings as lists of item names to
/// Show, Hide and AlwaysHide, with activeProfile the one in use. Bartender 7
/// still reads that shape, so the Bartender 7 importer's readers do the work;
/// this importer decides what counts as Bartender 6 and tells the two apart.
nonisolated enum Bartender6Importer {
    /// Keys only Bartender 7 writes. A domain holding one is Bartender 7's, even
    /// when it also keeps the older presets.
    static let bartender7Keys = [
        "GoldenGateProfileSchemaVersion", "GoldenGateProfiles", "GoldenGateSelectedProfileID",
        "GoldenGateHiddenItemOrderKeys", "GoldenGateAlwaysHiddenItemOrderKeys", "GoldenGateTriggerDocument",
        "GoldenGateHidingMode", "topShelfEnabled", Bartender7Source.configurationMarkerKey,
    ]

    /// The keys a Bartender 6 preset holds its items under.
    static let presetKeys = ["Show", "Hide", "AlwaysHide"]

    static func isBartender7Domain(_ domain: [String: Any]) -> Bool {
        bartender7Keys.contains { domain[$0] != nil }
    }

    /// Whether the domain holds at least one Bartender 5 or 6 style preset.
    static func hasPreset(_ domain: [String: Any]) -> Bool {
        guard let settings = Bartender7Values.dictionary(domain["ProfileSettings"]) else { return false }
        return settings.values.prefix(ProfileImportPolicy.maxEntries + 1).contains { value in
            guard let preset = Bartender7Values.dictionary(value) else { return false }
            return presetKeys.contains { preset[$0] != nil }
        }
    }

    static func isBartender6Domain(_ domain: [String: Any]) -> Bool {
        hasPreset(domain) && !isBartender7Domain(domain)
    }

    /// - Parameters:
    ///   - domain: Bartender 6's preferences, from its defaults domain or a copy of its preferences file.
    ///   - environment: The same environment as a Bartender 7 import: installed apps' bundle
    ///     identifiers settle how Bartender's hyphenated item names split.
    /// - Throws: MenuBarAppImportError when the domain is not Bartender 6's, or
    ///   ProfileImportPolicy.ImportError when it holds more presets than one import may.
    static func makeImport(domain: [String: Any], environment: Bartender7Importer.Environment = .init()) throws -> MenuBarAppImport {
        if isBartender7Domain(domain) {
            throw MenuBarAppImportError.looksLike(.bartender7, picked: .bartender6)
        }
        guard hasPreset(domain) else {
            throw MenuBarAppImportError.notThisApp(.bartender6)
        }
        let result = try Bartender7Importer.makeImport(domain: domain, environment: environment)
        return result.appImport(as: .bartender6)
    }

    /// A Bartender 6 preferences file: a property list copy of the defaults domain.
    static func makeImport(preferencesFile data: Data, environment: Bartender7Importer.Environment = .init()) throws -> MenuBarAppImport {
        try makeImport(domain: MenuBarAppImportFiles.propertyList(data), environment: environment)
    }
}
