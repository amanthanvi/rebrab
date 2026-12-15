//
//  ProfileLayoutHold.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// Why the Profiles page didn't save a profile's layout.
nonisolated enum ProfileUpdateError: LocalizedError, Equatable {
    /// The saved section layout can't be read (#474): the layout in use is made from the saved order, which no profile
    /// may take as its own.
    case layoutUnreadable(newer: Bool)

    var errorDescription: String? {
        switch self {
        case let .layoutUnreadable(newer): HeldLayoutText.profileNotSaved(newer: newer)
        }
    }
}

/// #474: profiles while the saved section layout is held. No profile's layout is saved from the bar (the keeper's target
/// is none, and the page refuses), none is applied (ProfileLayoutPreflight), and an automatic apply's refusal is logged
/// once per launch per profile rather than shown.
@MainActor
enum ProfileLayoutHold {
    static let diagLog = DiagLog(category: "ProfileLayoutHold")
    /// The profiles whose automatic refusal was logged this launch.
    static var automaticRefusalsLogged: Set<UUID> = []

    /// The page's Save Layout and Save Profile: refused before any capture while the saved layout is held.
    static func refuseUpdate(_ scope: ProfileManager.ProfileUpdateScope, appState: AppState) throws {
        guard scope != .configurationOnly, let hold = appState.menuBarManager.layoutHold else { return }
        throw ProfileUpdateError.layoutUnreadable(newer: hold.newerVersion)
    }
}
