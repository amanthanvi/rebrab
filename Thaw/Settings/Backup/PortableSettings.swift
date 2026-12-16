//
//  PortableSettings.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The file contains only the portable preference allowlist and inert profile projections. In particular
/// it contains neither a native Profile nor a dictionary read from UserDefaults.
nonisolated struct PortableSettings: Codable {
    let version: Int
    let preferences: SettingsBackupContent
    let profiles: [SyncProfile]
    let currentLayout: SyncProfile?

    var copies: [SyncProfile] { profiles + [currentLayout].compactMap { $0 } }

    @MainActor
    init(app: AppState) throws {
        version = 1
        preferences = SettingsBackupContent(app.settings, portable: true)
        let local = ProfileSyncLocal(manager: app.profileManager, settings: app.settings)
        profiles = try local.savedProfiles().map(SyncProfile.init)
        currentLayout = profiles.count < ProfileImportPolicy.maxEntries ? Self.current(in: app) : nil
    }

    /// Never ask for a grant, initiate a scan or save an empty layout in place of one the app could not read.
    @MainActor
    private static func current(in app: AppState) -> SyncProfile? {
        guard let layout = try? app.profileManager.currentLayoutSnapshot(from: app),
              layout.savedSectionOrder.values.contains(where: { !$0.isEmpty })
              || !layout.pinnedHiddenBundleIDs.isEmpty || !layout.pinnedAlwaysHiddenBundleIDs.isEmpty
              || layout.spacers?.isEmpty == false else { return nil }
        let content = app.profileManager.capturedContent(from: app, menuBarLayout: layout)
        let profile = SyncProfile(Profile(name: String(localized: "Current layout"), content: content))
        return profile.isValid ? profile : nil
    }

    @MainActor
    func encoded() throws -> Data {
        guard version == 1, copies.count <= ProfileImportPolicy.maxEntries,
              copies.allSatisfy(\.isValid), (try? preferences.validate(portable: true)) != nil
        else { throw TransferFailure.invalid }
        let encoder = AppearanceArchive.encoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(self)
        guard data.count <= ProfileImportPolicy.maxBytes else { throw TransferFailure.invalid }
        return data
    }

    /// Only the versioned writer's exact schema is accepted. Extra fields such as scripts, consent or
    /// machine bindings must fail review, even though a Codable decoder alone would silently discard them.
    @MainActor
    static func read(_ data: Data) throws -> Self {
        guard data.count <= ProfileImportPolicy.maxBytes, let value = try? JSONDecoder().decode(Self.self, from: data),
              (try? value.encoded()) == data else { throw TransferFailure.invalid }
        return value
    }

    /// The process that showed the panel owns the URL. Do not pass paths or bookmarks to the host.
    @concurrent
    static func open(_ url: URL) async throws -> Data {
        guard url.isFileURL else { throw TransferFailure.invalid }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        guard let data = try? SyncDirectory(url.deletingLastPathComponent()).read(url.lastPathComponent)
        else { throw TransferFailure.invalid }
        return data
    }

    @concurrent
    static func save(_ data: Data, to url: URL) async throws {
        guard url.isFileURL, data.count <= ProfileImportPolicy.maxBytes else { throw TransferFailure.invalid }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        do {
            try SyncDirectory(url.deletingLastPathComponent()).save(data, named: url.lastPathComponent)
        } catch {
            throw TransferFailure.destination
        }
    }
}

nonisolated enum TransferFailure: LocalizedError, Equatable {
    case invalid, changed, destination, undoChanged, unavailable

    var errorDescription: String? {
        switch self {
        case .invalid: String(localized: "Choose an unmodified Rebrab settings file with at most 100 profiles and 16 MB of data.")
        case .changed: String(localized: "Settings or profiles changed. Open the file again to review the latest changes.")
        case .destination: String(localized: "Rebrab couldn’t save the settings file. Choose a new filename in a writable folder.")
        case .undoChanged: String(localized: "Settings or imported profiles changed. Restore preferences from Settings backups and review the imported profiles separately.")
        case .unavailable: String(localized: "Rebrab couldn’t prepare the settings transfer. Check your profiles and reopen Settings.")
        }
    }
}
