//
//  ProfileSyncLocal.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// Only the app process owns this store. A sync edits saved profiles without selecting one, running
/// hooks or touching the live menu bar layout. A later Apply still goes through normal admission.
@MainActor
struct ProfileSyncLocal {
    let manager: ProfileManager
    let settings: AppSettings

    var recovery: URL {
        manager.manifestURL.deletingLastPathComponent().appending(path: "Sync Recovery", directoryHint: .isDirectory)
    }

    func snapshot() throws -> ProfileSyncSetup {
        try ProfileSyncSetup(settings: settings, profiles: savedProfiles())
    }

    /// Transfer and folder sync read the same bounded, identity-checked local files.
    func savedProfiles() throws -> [Profile] {
        try manager.requireWritableManifest()
        guard manager.profiles.count <= ProfileImportPolicy.maxEntries else { throw SyncFailure.invalid }
        let folder = try SyncDirectory(manager.manifestURL.deletingLastPathComponent())
        var budget = ProfileImportPolicy.maxBytes * 2
        return try manager.profiles.map { meta in
            let data = try folder.read(manager.profileURL(for: meta.id).lastPathComponent, limit: min(budget, ProfileImportPolicy.maxBytes))
            budget -= data.count
            let profile = try manager.decoder.decode(Profile.self, from: data)
            guard profile.id == meta.id, profile.name == meta.name else { throw SyncFailure.changed }
            return profile
        }
    }

    func saveRecovery(_ setup: ProfileSyncSetup) throws -> SyncRevision {
        do {
            let backup = try SyncRevision.next(author: UUID(), setup: setup, after: [])
            try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let directory = try SyncDirectory(recovery)
            try directory.save(backup)
            guard try directory.recover(backup.author) == backup else { throw SyncFailure.backup }
            return backup
        } catch {
            throw SyncFailure.backup
        }
    }

    func restorePoint(_ id: UUID) throws -> SyncRevision {
        do {
            return try SyncDirectory(recovery).recover(id)
        } catch {
            throw SyncFailure.backup
        }
    }

    /// Complete admission before rotating the recovery point. Do not suspend between the final read and the last edit.
    /// Local-only presets survive a remote rename or deletion. Locally bound settings survive a matching name.
    func apply(_ setup: ProfileSyncSetup, over reviewed: ProfileSyncSetup, checkpoint: () throws -> Void) throws {
        try setup.validate()
        guard manager.layoutTask == nil, !LayoutBackups.isApplying else { throw SyncFailure.busy }
        guard try snapshot() == reviewed else { throw SyncFailure.changed }
        let existing = Dictionary(uniqueKeysWithValues: manager.profiles.map { ($0.name, $0.id) })
        var updates = [Profile]()
        var additions = [ProfileExportEntry]()
        let newProfiles = setup.profiles.filter { existing[$0.name] == nil }
        guard existing.count + newProfiles.count <= ProfileImportPolicy.maxEntries else { throw SyncFailure.invalid }
        if !newProfiles.isEmpty {
            // Applying a profile lands its groups, including an explicit empty set. Only a readable local
            // store can supply that choice. A peer never supplies it, and a matched profile keeps its own.
            let owner = manager.appState?.itemGroupManager ?? MenuBarItemGroupManager()
            guard let groups = owner.readableSnapshot else { throw SyncFailure.invalid }
            additions = newProfiles.map { newEntry($0, groups: groups) }
        }
        for entry in setup.profiles {
            if let id = existing[entry.name] {
                let profile = try manager.loadProfile(id: id)
                guard profile.id == id else { throw SyncFailure.changed }
                if SyncProfile(profile) != entry { updates.append(entry.updating(profile)) }
            }
        }
        let bundle = ProfileExportBundle(entries: additions)
        try ProfileImportPolicy.validate(bundle)
        let data = try manager.encoder.encode(bundle)
        guard data.count <= ProfileImportPolicy.maxBytes else { throw SyncFailure.invalid }
        try checkpoint()
        try write(data, adding: additions.count, updating: updates, preferences: setup.settings)
    }

    private func write(_ data: Data, adding count: Int, updating updates: [Profile], preferences: SyncPreferences) throws {
        do {
            if count > 0 {
                let result = try manager.importProfile(fromContents: data)
                guard !result.stopped, result.added == count else { throw SyncFailure.partial }
            }
            for profile in updates { try manager.replaceProfile(profile) }
            preferences.apply(to: settings.visibility)
        } catch is SettingsBackups.Failure {
            throw SyncFailure.backup
        } catch {
            throw SyncFailure.partial
        }
    }

    func newEntry(_ entry: SyncProfile, groups: MenuBarItemGroupSet) -> ProfileExportEntry {
        let content = ProfileContent(
            generalSettings: .capture(from: settings),
            advancedSettings: .capture(from: settings),
            hotkeys: [:],
            hotkeyActions: [],
            displayConfigurations: settings.displaySettings.configurations,
            globalDisplayConfiguration: settings.displaySettings.globalConfiguration,
            confirmSpacingRelaunch: true,
            appearanceConfiguration: manager.appState?.appearanceManager.configuration ?? Defaults.DefaultValue.menuBarAppearanceConfigurationV2,
            menuBarLayout: MenuBarLayoutSnapshot(
                savedSectionOrder: [:],
                pinnedHiddenBundleIDs: [],
                pinnedAlwaysHiddenBundleIDs: [],
                customNames: Defaults.dictionary(forKey: .menuBarItemCustomNames) as? [String: String] ?? [:],
                itemHotkeys: HotkeyBindingStore.items.rawBindings(),
                itemGroups: groups
            )
        )
        return ProfileExportEntry(profile: entry.updating(Profile(name: entry.name, content: content)))
    }
}
