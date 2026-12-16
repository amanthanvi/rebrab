//
//  ProfileApplyResult.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

nonisolated enum ProfileApplyOrigin: Equatable, Sendable {
    enum ManualEntry: Equatable, Sendable {
        case profilesPage
        case shortcuts
        case uri
        case search
        case hotkey
        case menu
        case controlItemMenu
        case rebrabBar
        case swapBar
    }

    case manual(ManualEntry)
    case automatic(ProfileApplyEpisode.Key)

    var isMaintenance: Bool {
        guard case let .automatic(key) = self else { return false }
        return key.source == .spacing || key.source == .settle
    }
}

nonisolated struct ProfileSettingsOwnership: Codable, Equatable, Sendable {
    let profileID: UUID
    let attemptID: UUID
}

/// The observed result of this request. Each waiter gets the value from its own task.
nonisolated struct ProfileApplyResult: Equatable, Sendable {
    enum Settings: Equatable, Sendable {
        case untouched
        case applied(notchWarnings: [String])

        var wereApplied: Bool {
            if case .applied = self { return true }
            return false
        }
    }

    enum Refusal: Equatable, Sendable {
        case invalidSettings
        case controllerUnavailable
        case accessibilityUnavailable
        case missingGrant
        case stoodDown
        case journalUnreadable
        case backupUnavailable
        case barUnreadableBeforeBackup
        case barUnreadableInLane
        case layoutRefused
        /// The saved section layout can't be read, so no profile's layout lands until it's set aside (#474).
        case layoutUnreadable(newer: Bool)
    }

    /// Recovery concerns only the arrangement. The request itself still failed and its settings stay applied.
    enum Recovery: Equatable, Sendable {
        case none
        case skipped
        case restored
        case incomplete
    }

    enum Failure: Equatable, Sendable {
        case requiredWriteRefused
        case arrangementMismatch
    }

    /// Policy exclusions that the verifier proved for this request.
    enum Limit: Hashable, Sendable {
        case testingWriteScope
        case rebrabOverflow
        case macOSOverflow
        case presentationOrRevealLock
        case perAppExclusion
        case ungovernedOrSwitchedOff
        case anchoredOrUnlistedAppleItem
        case appSiblingsHideTogether
        case closedOrUnpairable
        case tooFewComparableItems
        case manualVisible
        case shownSection
    }

    enum LayoutVerdict: Equatable, Sendable {
        case notRequested
        case applied(limits: Set<Limit>)
        case refused(Refusal)
        case failed(Failure, limits: Set<Limit>)
        case unverified(limits: Set<Limit>)
        case interrupted
        case superseded

        var letsProfileBecomeActive: Bool {
            switch self {
            case .notRequested, .applied: true
            case .refused, .failed, .unverified, .interrupted, .superseded: false
            }
        }
    }

    let attemptID: UUID
    let profileID: UUID
    let origin: ProfileApplyOrigin
    let settings: Settings
    let layout: LayoutVerdict
    /// The verified file for this request, held separately by the coordinator while the notice uses it.
    let backupURL: URL?
    var retryPending = false
    var recovery: Recovery = .none

    var fullyApplied: Bool { settings.wereApplied && layout.letsProfileBecomeActive }
}
