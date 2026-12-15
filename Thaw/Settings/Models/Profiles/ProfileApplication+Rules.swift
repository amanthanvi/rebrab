//
//  ProfileApplication+Rules.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The rules an apply decides by that need no apply to run: whether a retry's condition holds, whether the bar can be
/// read, and whether a notice keeps its backup.
extension ProfileApplication {
    /// Whether a retry's own condition still holds at the settle. Only a Space's or a display's condition is part of the
    /// place; every other source ends its own episode when its condition goes (A-B1), and a newer admission ends the
    /// ones that yield to another profile (ProfileApplyCoordinator, B1).
    static func conditionHolds(
        _ source: ProfileApplyEpisode.Source,
        startingPlace: (spaceKey: String?, displayUUID: String?),
        now: (spaceKey: String?, displayUUID: String?)
    ) -> Bool {
        switch source {
        case .space: now.spaceKey == startingPlace.spaceKey
        case .display: now.displayUUID == startingPlace.displayUUID
        case .focus, .focusRestore, .trigger, .startup, .settle, .spacing: true
        }
    }

    /// In the lane nothing may wait on another app (item 6), so the drawn check asks none, and only a bar known to be
    /// hidden refuses there. An unknown answer, as a stale full-screen cache gives, goes ahead, as it does for
    /// HiddenBarGate.decision and the verifier, and the writes in the lane check the bar themselves (B2). Outside the
    /// lane the drawn check may ask.
    static func barIsUnreadable(inLane: Bool, readability: BarReadability, mechanism: MenuBarMechanism = .shared) -> Bool {
        guard readability == .readable else { return true }
        let drawn = inLane ? HiddenBarGate.isBarDrawnWithoutAsking(mechanism) : HiddenBarGate.isBarDrawn(mechanism)
        return drawn == false
    }

    /// Whether the notice holds the before-apply backup for Repair. A fully applied result's notice (notch warnings)
    /// points at no backup, so its lease goes at once (A nit).
    static func noticeKeepsBackup(_ result: ProfileApplyResult) -> Bool {
        result.notice != nil && !result.fullyApplied
    }
}
