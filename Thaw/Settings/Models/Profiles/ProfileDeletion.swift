//
//  ProfileDeletion.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// Missing profile content must not prevent removal of a stale manifest entry.
enum ProfileDeletion {
    /// Save the shorter list before removing the only copy of the profile. A failed list write leaves both intact.
    static func delete(_ id: UUID, from manager: ProfileManager) throws {
        try manager.requireWritableManifest()
        // Once admitted, an apply must finish and can still mark this profile active.
        guard manager.applyCoordinator.admittedProfileID != id else {
            throw ProfilePageFailure(message: String(localized: "Wait for this profile to finish applying before you delete it."))
        }
        let remaining = manager.profiles.filter { $0.id != id }
        guard remaining.count < manager.profiles.count else { throw CocoaError(.fileNoSuchFile) }
        try manager.saveManifest(remaining)
        do {
            try FileManager.default.removeItem(at: manager.profileURL(for: id))
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Only the stale manifest entry remained.
        } catch {
            try manager.saveManifest()
            throw error
        }
        if manager.applyCoordinator.episodes.condition(from: .startup)?.profileID == id {
            StartupProfile.cancelPending(on: manager)
        }
        manager.profiles = remaining
    }

    /// Undo reclaims the old bindings, but a startup selection made since deletion takes precedence.
    static func restoring(_ metadata: ProfileMetadata, at index: Int, in profiles: [ProfileMetadata]) -> [ProfileMetadata] {
        var staged = profiles
        var restored = metadata
        if profiles.contains(where: { $0.id != metadata.id && $0.isStartupProfile == true }) {
            restored.isStartupProfile = nil
        }
        if let existing = staged.firstIndex(where: { $0.id == metadata.id }) {
            staged[existing] = restored
        } else {
            staged.insert(restored, at: min(max(index, 0), staged.count))
        }
        if let uuid = metadata.associatedDisplayUUID {
            ProfileAssociations.assignDisplay(uuid, name: metadata.associatedDisplayName, to: metadata.id, in: &staged)
        }
        if let set = metadata.associatedDisplaySet {
            ProfileAssociations.assignDisplaySet(set, to: metadata.id, in: &staged)
        }
        if let key = metadata.associatedSpaceKey {
            ProfileAssociations.assignSpace(key, name: metadata.associatedSpaceName, to: metadata.id, in: &staged)
        }
        return staged
    }

    /// Keeps undo available for readable profiles and propagates every error except missing content.
    static func snapshotForUndo(load: () throws -> Profile) throws -> Profile? {
        do {
            return try load()
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }
}
