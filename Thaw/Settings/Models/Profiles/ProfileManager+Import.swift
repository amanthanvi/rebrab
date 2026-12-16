//
//  ProfileManager+Import.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A failure before the first write throws. Once a profile is on disk, retrying the same file would duplicate it,
/// so the caller needs a report even if the next file or the profile list couldn't be saved.
struct ProfileImportResult: Codable, Equatable {
    var added = 0
    /// Fresh IDs in export order. Older settings replies omit this field.
    var profileIDs: [UUID]?
    var skippedShortcuts = 0
    var profileFailure: String?
    var manifestFailure: String?

    var stopped: Bool {
        profileFailure != nil || manifestFailure != nil
    }

    var note: String? {
        var notes = [profileFailure, manifestFailure].compactMap { $0 }
        if skippedShortcuts > 0 {
            let text = AttributedString(localized: "Rebrab couldn’t set ^[\(skippedShortcuts) profile shortcut](inflect: true).")
            notes.append(String(text.characters))
        }
        return notes.isEmpty ? nil : notes.joined(separator: "\n")
    }
}

extension ProfileManager {
    /// Imports the profiles in a file, read no further than the cap.
    @discardableResult
    func importProfile(from url: URL) throws -> ProfileImportResult {
        try requireWritableManifest()
        return try importChecked(ProfileImportPolicy.read(url))
    }

    /// Imports the profiles in a file's contents: what the page hands over, in the app or from the settings process.
    @discardableResult
    func importProfile(fromContents data: Data) throws -> ProfileImportResult {
        try requireWritableManifest()
        return try importChecked(data)
    }

    /// Profiles are staged in memory and published once, so the hotkey rebuild and the manifest write run once per file.
    private func importChecked(_ data: Data) throws -> ProfileImportResult {
        guard data.count <= ProfileImportPolicy.maxBytes else { throw ProfileImportPolicy.ImportError.tooLarge }
        try ProfileImportPolicy.checkFormat(data)
        let bundle = try decoder.decode(ProfileExportBundle.self, from: data)
        try ProfileImportPolicy.validate(bundle)
        if let appState {
            try SettingsBackups.before(.beforeImport, settings: appState.settings)
            LayoutBackups.makeBefore(.beforeImport, appState: appState)
        }

        var staged = profiles
        var result = ProfileImportResult(profileIDs: [])
        for entry in bundle.entries {
            do {
                let imported = try writeImportedProfile(entry, into: &staged)
                result.added += 1
                result.profileIDs?.append(imported)
                if let shortcut = entry.applyShortcut, !ProfileApplyShortcuts().adopt(shortcut, for: imported) {
                    result.skippedShortcuts += 1
                }
            } catch {
                guard result.added > 0 else { throw error }
                result.profileFailure = String(localized: "Import stopped after \(result.added) of \(bundle.entries.count) profiles. \(error.localizedDescription)")
                break
            }
        }

        profiles = staged
        do {
            try saveManifest()
        } catch {
            guard result.added > 0 else { throw error }
            result.manifestFailure = String(localized: "Rebrab couldn’t save the profile list. The added profiles may disappear when you reopen Rebrab. \(error.localizedDescription)")
        }
        return result
    }

    #if DEBUG
        /// Lets a test interrupt one import between atomic writes without disturbing other tasks or the profile list.
        @TaskLocal static var beforeImportWrite: (@MainActor @Sendable (String) throws -> Void)?
    #endif

    private func writeImportedProfile(_ entry: ProfileExportEntry, into staged: inout [ProfileMetadata]) throws -> UUID {
        let imported = Profile(
            name: entry.profile.name,
            content: ProfileImportPolicy.sanitized(entry.profile.content)
        )
        #if DEBUG
            try Self.beforeImportWrite?(imported.name)
        #endif
        try encoder.encode(imported).write(to: profileURL(for: imported.id), options: .atomic)

        var metadata = imported.metadata
        metadata.keepsLayoutChangesSetting = entry.keepsLayoutChanges
        metadata.reappliesAtLaunchSetting = entry.reappliesAtLaunch
        staged.append(metadata)

        // Any existing profile that owns this display or Space gives it up; foreign-Mac Space keys stay inert.
        if let displayUUID = entry.associatedDisplayUUID {
            ProfileAssociations.assignDisplay(displayUUID, name: entry.associatedDisplayName, to: imported.id, in: &staged)
        }
        if let set = entry.associatedDisplaySet {
            ProfileAssociations.assignDisplaySet(set, to: imported.id, in: &staged)
        }
        if let spaceKey = entry.associatedSpaceKey {
            ProfileAssociations.assignSpace(spaceKey, name: entry.associatedSpaceName, to: imported.id, in: &staged)
        }
        return imported.id
    }
}
