//
//  MenuBarAppImportReader.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import UniformTypeIdentifiers

/// Finds each source on this Mac and reads its setup into a MenuBarAppImport.
/// Everything here is read-only: another app's preferences and files are never written.
@MainActor
enum MenuBarAppImportReader {
    /// What this Mac has of one source.
    struct Detection: Equatable {
        /// The app itself is installed.
        var appInstalled = false
        /// It has saved settings Rebrab can read straight from this Mac.
        var hasSettings = false
        /// How many saved profiles it has, for a source that keeps them as files.
        var savedProfileCount: Int?

        /// Whether choosing the source can read this Mac without a file.
        var canReadInstalled: Bool {
            hasSettings
        }
    }

    // MARK: Detection

    static func detect(_ source: MenuBarAppImportSource, workspace: NSWorkspace = .shared) -> Detection {
        var detection = Detection()
        detection.appInstalled = bundleIdentifiers(of: source).contains { workspace.urlForApplication(withBundleIdentifier: $0) != nil }
        switch source {
        case .bartender7:
            detection.hasSettings = installedBartender7Domain() != nil
        case .bartender6:
            detection.hasSettings = Bartender6Source.installedDomain() != nil
        case .ice:
            detection.hasSettings = IceSource.installedDomain() != nil
        case .thaw:
            let count = ThawSource.profilesDirectory().map(ThawSource.savedProfileCount(in:)) ?? 0
            detection.savedProfileCount = count
            detection.hasSettings = count > 0
        case .saneBar:
            break
        }
        return detection
    }

    static func bundleIdentifiers(of source: MenuBarAppImportSource) -> [String] {
        switch source {
        case .bartender7, .bartender6: Bartender7Source.domains
        case .ice: [IceSource.bundleIdentifier]
        case .thaw: ThawSource.bundleIdentifiers
        case .saneBar: ["com.sanebar.app"]
        }
    }

    /// Whether the source can be read from this Mac without a file, once detected.
    static func readsInstalled(_ source: MenuBarAppImportSource) -> Bool {
        source != .saneBar
    }

    /// The kinds of file worth choosing for a source.
    static func fileTypes(for source: MenuBarAppImportSource) -> [UTType] {
        switch source {
        case .bartender7: [UTType(filenameExtension: "bartenderconfig"), .propertyList, .json].compactMap(\.self)
        case .bartender6, .ice: [.propertyList]
        case .thaw, .saneBar: [.json]
        }
    }

    // MARK: Reading

    /// The source's setup as this Mac holds it.
    /// - Parameter base: Rebrab's current profile content, which imported settings are laid over.
    static func readInstalled(_ source: MenuBarAppImportSource, base: ProfileContent?) throws -> MenuBarAppImport {
        switch source {
        case .bartender7:
            guard let domain = installedBartender7Domain() else { throw MenuBarAppImportError.nothingToImport(source) }
            return try bartender7(domain: domain, base: base)
        case .bartender6:
            guard let domain = Bartender6Source.installedDomain() else { throw MenuBarAppImportError.nothingToImport(source) }
            return try Bartender6Importer.makeImport(domain: domain, environment: environment(for: domain, base: base))
        case .ice:
            guard let domain = IceSource.installedDomain() else { throw MenuBarAppImportError.nothingToImport(source) }
            return try IceImporter.makeImport(domain: domain, base: base)
        case .thaw:
            guard let directory = ThawSource.profilesDirectory() else { throw MenuBarAppImportError.nothingToImport(source) }
            return try ThawSource.makeImport(directory: directory)
        case .saneBar:
            throw MenuBarAppImportError.nothingToImport(source)
        }
    }

    /// The setup in a file the person chose.
    static func read(file url: URL, as source: MenuBarAppImportSource, base: ProfileContent?) throws -> MenuBarAppImport {
        let data = try MenuBarAppImportFiles.read(url)
        switch source {
        case .bartender7:
            let domain = try bartender7Domain(from: data)
            return try bartender7(domain: domain, base: base)
        case .bartender6:
            let domain = try MenuBarAppImportFiles.propertyList(data)
            return try Bartender6Importer.makeImport(domain: domain, environment: environment(for: domain, base: base))
        case .ice:
            return try IceImporter.makeImport(preferencesFile: data, base: base)
        case .thaw:
            return try ThawProfileImporter.makeImport(exportFile: data, savedShortcuts: HotkeyConflicts.saved())
        case .saneBar:
            return try SaneBarImporter.makeImport(exportFile: data, base: base)
        }
    }

    // MARK: Bartender

    /// The installed Bartender 7's preferences. Bartender 6 and 7 can share a defaults domain, so
    /// every domain is checked and one that only holds Bartender 6's settings is passed over.
    static func installedBartender7Domain() -> [String: Any]? {
        firstBartender7Domain(in: Bartender7Source.domains.compactMap(MenuBarAppImportFiles.preferences(domain:)))
    }

    /// The first of the domains that is Bartender 7's and not only Bartender 6's.
    static func firstBartender7Domain(in candidates: [[String: Any]]) -> [String: Any]? {
        candidates.first { Bartender7Importer.isBartenderDomain($0) && !Bartender6Importer.isBartender6Domain($0) }
    }

    private static func bartender7Domain(from data: Data) throws -> [String: Any] {
        do {
            return try Bartender7Source.domain(fromConfigurationFile: data)
        } catch Bartender7Source.SourceError.newerConfigurationFormat(let version) {
            throw MenuBarAppImportError.unsupportedVersion(.bartender7, version)
        } catch {
            // Not a configuration file: a copy of Bartender's preferences.
            return try Bartender7Source.domain(fromPreferencesFile: data)
        }
    }

    private static func bartender7(domain: [String: Any], base: ProfileContent?) throws -> MenuBarAppImport {
        if Bartender6Importer.isBartender6Domain(domain) {
            throw MenuBarAppImportError.looksLike(.bartender6, picked: .bartender7)
        }
        guard Bartender7Importer.isBartenderDomain(domain) else {
            throw MenuBarAppImportError.notThisApp(.bartender7)
        }
        let result = try Bartender7Importer.makeImport(domain: domain, environment: environment(for: domain, base: base))
        return result.appImport(as: .bartender7)
    }

    /// The installed apps that settle how Bartender's older hyphenated item names split, and app names for triggers.
    static func environment(for domain: [String: Any], base: ProfileContent?) -> Bartender7Importer.Environment {
        var environment = Bartender7Importer.Environment()
        environment.knownBundleIDs = Bartender7Source.installedBundleIDs(namedIn: domain)
        environment.appName = { bundleID in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
                return bundleID.split(separator: ".").last.map(String.init) ?? bundleID
            }
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        environment.base = base
        environment.screens = NewDisplayBarSeed.connectedScreens()
        environment.savedShortcuts = HotkeyConflicts.saved()
        return environment
    }
}
