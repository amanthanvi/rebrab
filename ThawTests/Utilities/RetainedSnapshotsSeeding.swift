//
//  RetainedSnapshotsSeeding.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
@testable import Thaw

/// Tests only (#460, N2): seeding and reading the retained snapshots directly. The app saves them only through the
/// section controller (RebrabSectionController+RetainedStore), which carries the entries this build can't read and
/// saves nothing while the store is refused; a plain save here does neither.
@MainActor
extension RetainedSnapshots {
    /// The snapshots this build can read, as the section controller reads them at init.
    static func load(from defaults: UserDefaults) -> [String: MenuBarItem] {
        RetainedSnapshotStore.read(defaults.object(forKey: defaultsKey))?.readable ?? [:]
    }

    /// Seeds the store as a build before #460 saved it, with nothing carried.
    static func save(_ snapshots: [String: MenuBarItem], to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(snapshots) else { return }
        defaults.set(data, forKey: defaultsKey)
    }
}
