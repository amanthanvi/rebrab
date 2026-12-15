//
//  ProfileLaunchGate.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// ProfileLaunchApply for one launch: the profile active at quit is read
/// once, and only the startup switch can find it still in place.
@MainActor
final class ProfileLaunchGate {
    /// Nil for managers pointed at a test directory, which must not write the user's defaults.
    let record: ProfileLaunchApply.Record?
    private var activeAtQuit: UUID?
    /// Whether the launch's own apply is still under way: from the app's start until close(). Managers without a
    /// record (tests) never launch. A switch started meanwhile doesn't confirm itself (ProfileSwitchConfirmation).
    private(set) var isLaunching: Bool
    private var didBegin = false
    /// Changes only after a successful picker edit. Undo must also respect a newer explicit choice of None.
    var choiceRevision = UUID()

    init(record: ProfileLaunchApply.Record?) {
        self.record = record
        activeAtQuit = record?.lastActiveProfileID
        isLaunching = record != nil
    }

    /// Claim the startup decision before its asynchronous Focus read so a second setup cannot race it.
    func begin() -> Bool {
        guard !didBegin else { return false }
        didBegin = true
        return true
    }

    /// Whether the profile becomes active without its layout being applied.
    /// A kept profile is marked settled too.
    func keepsLiveLayout(_ meta: ProfileMetadata, activeProfileID: UUID?) -> Bool {
        defer { activeAtQuit = nil }
        let keeps = !ProfileLaunchApply.applies(
            profileID: meta.id,
            activeProfileID: activeProfileID,
            lastActiveProfileID: activeAtQuit,
            reappliesAtLaunch: meta.reappliesAtLaunch
        )
        if keeps {
            record?.keep(meta.id)
        }
        return keeps
    }

    /// Ends the launch, so every later switch applies its profile.
    func close() {
        activeAtQuit = nil
        isLaunching = false
    }
}
