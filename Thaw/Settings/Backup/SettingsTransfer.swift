//
//  SettingsTransfer.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CryptoKit
import Foundation

/// The app keeps the reviewed bytes and the undo scope. The child can name either operation only once.
/// Import creates fresh, inactive copies. A file never selects a local profile, even on a name collision.
@MainActor
final class SettingsTransfer {
    nonisolated enum Action: Codable {
        case export
        case review(UUID)
        case confirm(UUID)
        case cancel(UUID)
        case undo(UUID)
    }

    nonisolated struct Review: Codable, Identifiable {
        let id: UUID
        let names: [String]
        let includesLayout: Bool
        let automatic: Bool
    }

    nonisolated enum Reply: Codable {
        case exported(Data, includesLayout: Bool)
        case review(Review)
        case imported(undo: UUID, partial: Bool)
        case cancelled
        case undone
    }

    private struct Prepared {
        let review: Review
        let document: PortableSettings
        let local: Data
    }

    private struct Undo {
        let id = UUID()
        let prior: SettingsBackupContent?
        let imported: [ProfileMetadata: Data]
        let after: Data
    }

    private var prepared: Prepared?
    private var undo: Undo?

    func clear() {
        prepared = nil
        undo = nil
    }

    func perform(_ action: Action, app: AppState, handoff: HandoffDirectory? = nil) throws -> Reply {
        switch action {
        case .export:
            guard app.profileManager.layoutTask == nil, !LayoutBackups.isApplying else { throw SettingsBackups.Failure.busy }
            let document = try PortableSettings(app: app)
            let data = try document.encoded()
            _ = try PortableSettings.read(data)
            return .exported(data, includesLayout: document.currentLayout != nil)
        case let .review(id):
            guard let handoff else { throw TransferFailure.unavailable }
            return try review(handoff.readHandoffFile(id), app: app)
        case let .confirm(id): return try confirm(id, app: app)
        case let .cancel(id):
            if prepared?.review.id == id { prepared = nil }
            return .cancelled
        case let .undo(id): return try undo(id, app: app)
        }
    }

    func review(_ data: Data, app: AppState) throws -> Reply {
        prepared = nil
        let document = try PortableSettings.read(data)
        let names = try copyNames(document, manager: app.profileManager)
        let review = Review(
            id: UUID(),
            names: names,
            includesLayout: document.currentLayout != nil,
            automatic: app.profileSync.status.automatic
        )
        prepared = try Prepared(review: review, document: document, local: fingerprint(app.settings))
        return .review(review)
    }

    /// Keep both names usable by sync, even if two source profiles already shared one name.
    private func copyNames(_ document: PortableSettings, manager: ProfileManager) throws -> [String] {
        try manager.requireWritableManifest()
        var used = Set(manager.profiles.map(\.name))
        return document.copies.map { profile in
            var name = profile.name
            var sequence = 1
            while !used.insert(name).inserted {
                sequence += 1
                let suffix = " (\(sequence))"
                var base = profile.name
                while base.utf8.count + suffix.utf8.count > 256 { base.removeLast() }
                name = base + suffix
            }
            return name
        }
    }

    private func confirm(_ id: UUID, app: AppState) throws -> Reply {
        guard let pending = prepared, pending.review.id == id else { throw TransferFailure.changed }
        prepared = nil
        let manager = app.profileManager
        guard manager.layoutTask == nil, !LayoutBackups.isApplying else { throw SettingsBackups.Failure.busy }
        guard app.settings.appState === app, pending.local == (try fingerprint(app.settings)),
              pending.review.automatic == app.profileSync.status.automatic,
              pending.review.names == (try copyNames(pending.document, manager: manager))
        else { throw TransferFailure.changed }
        let previous = SettingsBackupContent(app.settings, repairing: true, portable: true)
        let result = try addCopies(pending, app: app)
        // After even one committed profile, never invite a blind retry. A stopped import leaves preferences
        // alone, and the exact new IDs are still available for undo.
        let additions = result.profileIDs ?? []
        let partial = result.stopped || additions.count != pending.review.names.count
        if !partial { try pending.document.preferences.apply(to: app.settings, portable: true) }
        let saved = try Undo(
            prior: partial ? nil : previous,
            imported: receipts(for: additions, manager: manager),
            after: fingerprint(app.settings)
        )
        undo = saved
        return .imported(undo: saved.id, partial: partial)
    }

    private func addCopies(_ pending: Prepared, app: AppState) throws -> ProfileImportResult {
        let manager = app.profileManager
        let local = ProfileSyncLocal(manager: manager, settings: app.settings)
        // A host with Profiles off has no manager setup. The regular importer already checkpoints when
        // attached. A settings-only transfer or an unattached manager must take that same checkpoint here.
        if pending.review.names.isEmpty {
            try SettingsBackups(settings: app.settings).save(.beforeImport)
            return ProfileImportResult(profileIDs: [])
        }
        guard let groups = app.itemGroupManager.readableSnapshot else { throw TransferFailure.unavailable }
        let copies = zip(pending.document.copies, pending.review.names).map { profile, name in
            var entry = local.newEntry(profile, groups: groups)
            entry.profile.name = name
            pending.document.preferences.seed(&entry.profile)
            return entry
        }
        let data = try ProfileImportPolicy.encoded(ProfileExportBundle(entries: copies), using: manager.encoder)
        if manager.appState == nil { try SettingsBackups(settings: app.settings).save(.beforeImport) }
        return try manager.importProfile(fromContents: data)
    }

    /// Refuse the entire undo if any copy acquired edits, bindings or a live role. Never undo a user's
    /// subsequent work, and never accept a list of deletion targets from a document or from the child.
    private func undo(_ id: UUID, app: AppState) throws -> Reply {
        let manager = app.profileManager
        guard let saved = undo, saved.id == id else { throw TransferFailure.undoChanged }
        guard manager.layoutTask == nil, !LayoutBackups.isApplying else { throw SettingsBackups.Failure.busy }
        let ids = saved.imported.keys.map(\.id)
        guard saved.after == (try fingerprint(app.settings)),
              saved.imported == (try? receipts(for: ids, manager: manager)),
              ids.allSatisfy({ manager.activeProfileID != $0 && ProfileApplyShortcuts().shortcut(for: $0) == nil })
        else { throw TransferFailure.undoChanged }
        try SettingsBackups(settings: app.settings).save(.beforeRestore)
        for id in ids { try manager.deleteProfile(id: id) }
        try saved.prior?.apply(to: app.settings, portable: true)
        undo = nil
        return .undone
    }

    private func receipts(for ids: [UUID], manager: ProfileManager) throws -> [ProfileMetadata: Data] {
        var entries = [ProfileMetadata: Data]()
        let directory = try SyncDirectory(manager.manifestURL.deletingLastPathComponent())
        for id in ids {
            guard let meta = manager.profiles.first(where: { $0.id == id }) else { throw TransferFailure.undoChanged }
            let bytes = try directory.read(manager.profileURL(for: id).lastPathComponent)
            entries[meta] = Data(SHA256.hash(data: bytes))
        }
        return entries
    }

    private func fingerprint(_ settings: AppSettings) throws -> Data {
        let encoder = AppearanceArchive.encoder()
        encoder.outputFormatting = .sortedKeys
        let preferences = SettingsBackupContent(settings, repairing: true, portable: true)
        return try Data(SHA256.hash(data: encoder.encode(preferences)))
    }
}

private extension SettingsBackupContent {
    /// A later Apply of a transferred layout must not undo the preferences imported with it. Leave each
    /// profile's own visibility timing and section choice intact, and keep local-only fields from the host.
    func seed(_ profile: inout Profile) {
        func choice(_ key: Defaults.Key, _ fallback: Bool) -> Bool { switches[key.rawValue] ?? fallback }
        var general = profile.generalSettings
        general.showThawIcon = choice(.showThawIcon, general.showThawIcon)
        general.customThawIconIsTemplate = choice(.customThawIconIsTemplate, general.customThawIconIsTemplate)
        general.useThawBar = choice(.useThawBar, general.useThawBar)
        general.useThawBarOnlyOnNotchedDisplay = choice(.useThawBarOnlyOnNotchedDisplay, general.useThawBarOnlyOnNotchedDisplay)
        general.useThawBarOnNativeOverflow = switches[Defaults.Key.useThawBarOnNativeOverflow.rawValue]
        general.showAppIconsInLayout = switches[Defaults.Key.showAppIconsInLayout.rawValue]
        general.requireOptionForSpacerEdit = switches[Defaults.Key.requireOptionForSpacerEdit.rawValue]
        general.thawBarLocation = barLocation
        general.thawBarLocationOnHotkey = choice(.thawBarLocationOnHotkey, general.thawBarLocationOnHotkey)
        profile.generalSettings = general
        var advanced = profile.advancedSettings
        advanced.showAllSectionsOnUserDrag = choice(.showAllSectionsOnUserDrag, advanced.showAllSectionsOnUserDrag)
        advanced.sectionDividerStyle = divider
        advanced.hideApplicationMenus = choice(.hideApplicationMenus, advanced.hideApplicationMenus)
        advanced.enableSecondaryContextMenu = choice(.enableSecondaryContextMenu, advanced.enableSecondaryContextMenu)
        advanced.iconRefreshInterval = refreshInterval
        profile.advancedSettings = advanced
        if let appearance { profile.appearanceConfiguration = appearance }
    }
}
