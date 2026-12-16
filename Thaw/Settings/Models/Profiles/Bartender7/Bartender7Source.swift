//
//  Bartender7Source.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation

/// Where Bartender 7 keeps what the importer reads, and how to read it.
/// Every read here is read-only; nothing of Bartender's is changed.
nonisolated enum Bartender7Source {
    /// The defaults domains of the Setapp build and of the direct download.
    static let domains = ["com.surteesstudios.Bartender-setapp", "com.surteesstudios.Bartender"]

    /// The largest preferences or configuration file read.
    static let maxFileBytes = 16 * 1024 * 1024
    /// The most Compatibility backup files read, newest dropped first.
    static let maxBackupFiles = 200
    /// The most bytes read across all Compatibility backup files.
    static let maxBackupBytes = 64 * 1024 * 1024

    nonisolated enum SourceError: LocalizedError, Equatable {
        case tooLarge
        case unreadable
        case newerConfigurationFormat(Int)

        var errorDescription: String? {
            switch self {
            case .tooLarge: String(localized: "The file is too large to be Bartender settings.")
            case .unreadable: String(localized: "The file isn't Bartender settings Rebrab can read.")
            case let .newerConfigurationFormat(version): String(localized: "This Bartender configuration uses format \(version), which Rebrab can't read yet.")
            }
        }
    }

    /// The installed Bartender's preferences, read through CFPreferences so
    /// unsaved changes Bartender has not flushed to disk are included.
    static func installedDomain() -> [String: Any]? {
        for domain in domains {
            let values = CFPreferencesCopyMultiple(nil, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            // A domain left by another app under the same name, or a stub, is skipped.
            if let values = values as? [String: Any], Bartender7Importer.isBartenderDomain(values) {
                return values
            }
        }
        return nil
    }

    /// The bundle identifiers of installed apps that Bartender's older item
    /// names could start with, for the importer's knownBundleIDs.
    /// The import UI must pass this into Bartender7Importer.Environment.knownBundleIDs.
    @MainActor
    static func installedBundleIDs(namedIn domain: [String: Any], workspace: NSWorkspace = .shared) -> Set<String> {
        var candidates = Set<String>()
        func collect(_ keys: some Sequence<String>) {
            for key in keys {
                guard candidates.count < Bartender7Values.maxListCount else { return }
                let remaining = Bartender7Values.maxListCount - candidates.count
                candidates.formUnion(Bartender7ItemKey.bundleIDCandidates(in: key).prefix(remaining))
            }
        }
        for profile in (Bartender7Values.dictionary(domain["ProfileSettings"]) ?? [:]).values.prefix(ProfileImportPolicy.maxEntries) {
            let stored = Bartender7Values.dictionary(profile) ?? [:]
            let groups = (Bartender7Values.dictionary(stored["subItemItems"]) ?? [:]).values.prefix(Bartender7Layout.maxGroups)
            for name in ["Show", "Hide", "AlwaysHide"] { collect(Bartender7Values.strings(stored[name])) }
            for group in groups { collect(Bartender7Values.strings(group)) }
        }
        for trigger in (Bartender7Values.dictionary(domain["TriggerSettings"]) ?? [:]).values.prefix(Bartender7TriggerReader.maxTriggers) {
            let items = Bartender7Values.dictionary(Bartender7Values.dictionary(trigger)?["menuBarItemsToActivate"]) ?? [:]
            collect(items.keys.prefix(Bartender7Values.maxListCount))
        }
        return candidates.filter { workspace.urlForApplication(withBundleIdentifier: $0) != nil }
    }

    /// Application Support/Bartender 7/Compatibility Backups.
    static func compatibilityBackupsDirectory(fileManager: FileManager = .default) -> URL? {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "Bartender 7/Compatibility Backups", directoryHint: .isDirectory)
    }

    /// A copy of Bartender's preferences file.
    static func domain(fromPreferencesFile data: Data) throws -> [String: Any] {
        guard data.count <= maxFileBytes else { throw SourceError.tooLarge }
        guard let domain = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw SourceError.unreadable
        }
        return domain
    }

    /// A Bartender configuration file (.bartenderconfig), turned into the
    /// shape of the preferences domain so one importer reads both.
    ///
    /// The file is a header (format, formatVersion, appVersion, macOSVersion,
    /// exportedAt), the presets in the portable form, and the settings by
    /// defaults key. A setting is a Bool, number, string or list as itself, and
    /// Data as {"data": base64}.
    static func domain(fromConfigurationFile data: Data) throws -> [String: Any] {
        guard data.count <= maxFileBytes else { throw SourceError.tooLarge }
        let object = (try? JSONSerialization.jsonObject(with: data)) ?? (try? PropertyListSerialization.propertyList(from: data, format: nil))
        guard let document = object as? [String: Any], let profiles = document["profiles"] as? [Any] else {
            throw SourceError.unreadable
        }
        // A format that is there must be Bartender's own name, written as text.
        let format = document["format"]
        if let format, (format as? String) != configurationFormat {
            throw SourceError.unreadable
        }
        if let raw = document["formatVersion"] {
            guard let version = Bartender7Values.integer(raw), version > 0 else { throw SourceError.unreadable }
            if version > supportedConfigurationVersion { throw SourceError.newerConfigurationFormat(version) }
        }
        var domain = [String: Any]()
        for (key, value) in document["settings"] as? [String: Any] ?? [:] {
            domain[key] = configurationValue(value)
        }
        domain["GoldenGateProfiles"] = profiles
        if format != nil {
            domain[configurationMarkerKey] = true
        }
        return domain
    }

    /// The format name Bartender writes in its configuration files' header.
    static let configurationFormat = "com.surteesstudios.bartender.config"

    /// Set in a converted configuration file's domain when its header named
    /// Bartender's format. The name can't clash with a Bartender key.
    static let configurationMarkerKey = "Rebrab.Bartender7ConfigurationFormat"

    /// The newest configuration format this importer was written against.
    static let supportedConfigurationVersion = 1

    private static func configurationValue(_ value: Any) -> Any {
        guard let wrapped = value as? [String: Any], wrapped.count == 1, let base64 = wrapped["data"] as? String else {
            return value
        }
        return Data(base64Encoded: base64) ?? value
    }

    /// The Compatibility backup files, oldest first by modification date.
    static func compatibilityBackups(in directory: URL, fileManager: FileManager = .default) -> [Data] {
        let urls = (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        let dated = urls.compactMap { url -> (URL, Date, Int)? in
            // Only plain files: a link could point anywhere and a pipe would block the read.
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink != true
            else { return nil }
            return (url, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0)
        }
        var budget = maxBackupBytes
        var backups = [Data]()
        let ordered = dated
            .filter { $0.2 <= maxFileBytes }
            .sorted { $0.1 == $1.1 ? $0.0.lastPathComponent < $1.0.lastPathComponent : $0.1 < $1.1 }
            .prefix(maxBackupFiles)
        for (url, _, size) in ordered where size <= budget {
            guard let data = try? Data(contentsOf: url) else { continue }
            budget -= data.count
            backups.append(data)
        }
        return backups
    }
}
