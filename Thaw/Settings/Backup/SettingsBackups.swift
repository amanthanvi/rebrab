//
//  SettingsBackups.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CryptoKit
import Foundation

/// A ring local to this build. The link only names one verified entry, never a path or a settings payload.
@MainActor
struct SettingsBackups {
    nonisolated enum Reason: String, Codable {
        case manual, beforeReset, beforeImport, beforeRestore
    }

    nonisolated struct Entry: Codable, Identifiable, Equatable {
        let id: UUID
        let created: Date
        let reason: Reason
        let fingerprint: Data
    }

    nonisolated enum Action: Codable {
        case list
        case save
        case restore(Entry)
    }

    nonisolated enum Failure: LocalizedError, Equatable {
        case unavailable, unreadable, busy, invalidSettings

        var errorDescription: String? {
            switch self {
            case .unavailable: String(localized: "Rebrab couldn’t save and verify a settings backup. Check available disk space and try again.")
            case .invalidSettings: String(localized: "Some settings are invalid or too large to back up. Check your preferences and try again.")
            case .unreadable: String(localized: "The settings backup changed or couldn’t be read. No settings were restored.")
            case .busy: String(localized: "Wait for the profile or layout change to finish, then try again.")
            }
        }
    }

    private struct Document: Codable {
        let id: UUID
        let created: Date
        let reason: Reason
        let content: SettingsBackupContent

        var filename: String { "settings-\(id.uuidString).json" }

        func entry(for data: Data) -> Entry {
            Entry(id: id, created: created, reason: reason, fingerprint: Data(SHA256.hash(data: data)))
        }
    }

    @TaskLocal static var directoryOverride: URL?

    static var folder: URL {
        if let directoryOverride { return directoryOverride }
        if let profiles = ProfileManager.directoryOverride {
            return profiles.appending(path: "SettingsBackups", directoryHint: .isDirectory)
        }
        return LayoutBackups.directory().deletingLastPathComponent()
            .appending(path: "SettingsBackups", directoryHint: .isDirectory)
    }

    let settings: AppSettings
    let directory: URL

    init(settings: AppSettings, directory: URL = Self.folder) {
        self.settings = settings
        self.directory = directory
    }

    /// A detached settings model, as used in previews, has no running setup to back up.
    static func before(_ reason: Reason, settings: AppSettings) throws {
        guard settings.appState != nil || directoryOverride != nil else { return }
        try Self(settings: settings).save(reason)
    }

    func perform(_ action: Action) throws -> [Entry] {
        switch action {
        case .list: break
        case .save: try save(.manual)
        case let .restore(entry): try restore(entry)
        }
        return try list()
    }

    func list() throws -> [Entry] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        do {
            let folder = try SyncDirectory(directory)
            let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            return names.compactMap { name -> Entry? in
                guard name.hasPrefix("settings-"), name.hasSuffix(".json"),
                      let data = try? folder.read(name, limit: LayoutBackups.maxFileSize),
                      let document = try? JSONDecoder().decode(Document.self, from: data),
                      document.filename == name, (try? document.content.validate()) != nil else { return nil }
                return document.entry(for: data)
            }
            .sorted { $0.created > $1.created }
        } catch {
            throw Failure.unreadable
        }
    }

    /// Verify the entire new file before pruning. A link, a corrupt file or another format is never pruned.
    @discardableResult
    func save(_ reason: Reason) throws -> Entry {
        // Only an automatic checkpoint can substitute defaults for invalid local values. A manual backup
        // promises an exact snapshot. Never repair incoming bytes or mutate the live settings to take a backup.
        let content = SettingsBackupContent(settings, repairing: reason != .manual)
        let document = Document(id: UUID(), created: Date(), reason: reason, content: content)
        guard (try? content.validate()) != nil, let data = try? AppearanceArchive.encoder().encode(document),
              data.count <= LayoutBackups.maxFileSize else { throw Failure.invalidSettings }
        do {
            let previous = try list()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let folder = try SyncDirectory(directory)
            try folder.save(data, named: document.filename)
            let entry = document.entry(for: data)
            _ = try load(entry)
            for old in previous.dropFirst(LayoutBackups.keep - 1) {
                let name = "settings-\(old.id.uuidString).json"
                guard let bytes = try? folder.read(name, limit: LayoutBackups.maxFileSize),
                      Data(SHA256.hash(data: bytes)) == old.fingerprint else { continue }
                folder.prune(name, matching: bytes)
            }
            return entry
        } catch {
            throw Failure.unavailable
        }
    }

    private func load(_ entry: Entry) throws -> Document {
        do {
            let data = try SyncDirectory(directory).read("settings-\(entry.id.uuidString).json", limit: LayoutBackups.maxFileSize)
            guard Data(SHA256.hash(data: data)) == entry.fingerprint else { throw Failure.unreadable }
            let document = try JSONDecoder().decode(Document.self, from: data)
            guard document.entry(for: data) == entry else { throw Failure.unreadable }
            try document.content.validate()
            return document
        } catch {
            throw Failure.unreadable
        }
    }

    private func restore(_ entry: Entry) throws {
        guard settings.appState?.profileManager.layoutTask == nil, !LayoutBackups.isApplying else { throw Failure.busy }
        let document = try load(entry)
        try save(.beforeRestore)
        try document.content.apply(to: settings)
    }
}
