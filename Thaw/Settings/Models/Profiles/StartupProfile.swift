//
//  StartupProfile.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CryptoKit
import Foundation

/// A local fallback for the launch decision. The profile's own reapply switch still controls the layout.
@MainActor
enum StartupProfile {
    static let condition = "startup profile"

    /// The exact file loaded for this launch. An edit within the same second can preserve both ID and date.
    struct Snapshot {
        let profile: Profile
        private let digest: SHA256.Digest

        init(_ id: UUID, from manager: ProfileManager) throws {
            let data = try Data(contentsOf: manager.profileURL(for: id))
            profile = try manager.decoder.decode(Profile.self, from: data)
            guard profile.id == id else { throw CocoaError(.fileReadCorruptFile) }
            digest = SHA256.hash(data: data)
        }

        /// Check again after waiting for the bar and after every backup, before changing settings.
        func isCurrent(on manager: ProfileManager) -> Bool {
            guard manager.activeProfileID == nil, eligible(profile.id, at: manager.place(), on: manager),
                  let data = try? Data(contentsOf: manager.profileURL(for: profile.id))
            else { return false }
            return SHA256.hash(data: data) == digest
        }
    }

    /// An ambiguous manifest must never pick an arbitrary profile at launch.
    nonisolated static func selected(in profiles: [ProfileMetadata]) -> ProfileMetadata? {
        let choices = profiles.filter { $0.isStartupProfile == true }
        guard choices.count == 1, let selected = choices.first,
              profiles.filter({ $0.id == selected.id }).count == 1 else { return nil }
        return selected
    }

    /// Only publish the choice after the atomic write succeeds. Clearing it never needs the old profile file.
    static func select(_ id: UUID?, on manager: ProfileManager) throws {
        try manager.requireWritableManifest()
        var staged = manager.profiles
        if let id {
            guard staged.filter({ $0.id == id }).count == 1 else { throw CocoaError(.fileNoSuchFile) }
            _ = try Snapshot(id, from: manager)
        }
        for index in staged.indices {
            staged[index].isStartupProfile = staged[index].id == id ? true : nil
        }
        guard staged != manager.profiles else { return }
        try manager.saveManifest(staged)
        manager.launchGate.choiceRevision = UUID()
        manager.profiles = staged
        cancelPending(on: manager)
    }

    /// A pending backup or readable-settle retry must not bring back a choice that was cleared or deleted.
    static func cancelPending(on manager: ProfileManager) {
        guard manager.applyCoordinator.episodes.condition(from: .startup)?.condition == condition else { return }
        manager.applyCoordinator.endCondition(.startup)
    }

    /// Both the app's list and the saved list must still allow the fallback. A binding to an unknown place
    /// could have priority, so wait for that place's regular switch instead.
    private static func eligible(_ id: UUID, at place: (spaceKey: String?, displayUUID: String?), on manager: ProfileManager) -> Bool {
        guard !Task.isCancelled, ProfilesFeature.isOnInDefaults, !manager.focusFilterActive,
              !manager.applyCoordinator.episodes.hasCondition(from: .focus), manager.manifestLoadError == nil,
              let data = try? Data(contentsOf: manager.manifestURL),
              let saved = try? manager.decoder.decode([ProfileMetadata].self, from: data)
        else { return false }
        let connected = manager.connectedDisplaySet()?.identifiers
        return [manager.profiles, saved].allSatisfy { list in
            selected(in: list)?.id == id && !list.contains { meta in
                if let key = meta.associatedSpaceKey, place.spaceKey == nil || key == place.spaceKey { return true }
                if let set = meta.associatedDisplaySet {
                    guard let connected, let owner = place.displayUUID, connected.contains(owner) else { return true }
                    if set.identifiers == connected { return true }
                }
                if let uuid = meta.associatedDisplayUUID, place.displayUUID == nil || uuid == place.displayUUID { return true }
                return false
            }
        }
    }

    static func apply(_ id: UUID, at place: (spaceKey: String?, displayUUID: String?), on manager: ProfileManager) {
        guard !manager.applyCoordinator.hasStarted, manager.activeProfileID == nil,
              eligible(id, at: place, on: manager), let app = manager.appState, let profile = selected(in: manager.profiles)
        else { return }
        manager.switchAutomatically(to: profile, on: app, trigger: condition, source: .startup, relaunchesApps: false)
    }
}
