//
//  RevealGate+Screening.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Observation

/// The gate's screening revision (MB-SEC-056; 01#5, 06#1, 06#3, 02#2): it moves whenever what a list leaves out may have
/// changed, so a view, a label or the settings link that keys on it screens again.
///
/// A switch, a section grant and a relock bump it at once, taking in a bump still waiting; a committed layout change
/// bumps it once on the next main-actor turn, however many commits that turn made, and only while a lock is on.
@MainActor
@Observable
final class RevealLockScreening {
    private(set) var revision = 0
    @ObservationIgnored private var isBumpPending = false
    @ObservationIgnored private var isReloadPending = false

    /// Bumps now, taking in a bump still waiting for its turn.
    func bump() {
        isBumpPending = false
        revision &+= 1
        scheduleSnippetReload()
    }

    /// A Hidden items card the system shows is built again once on the next turn, however many bumps this turn made, so
    /// it stops listing what a lock now screens (04#1.3). Intents run in the app, not the settings process.
    private func scheduleSnippetReload() {
        guard !isReloadPending, !SettingsProcessApp.isRequested else { return }
        isReloadPending = true
        let reload = HiddenItemsSnippetReload.current
        Task { @MainActor [weak self] in
            self?.isReloadPending = false
            reload()
        }
    }

    /// Bumps once on the next main-actor turn.
    func scheduleBump() {
        guard !isBumpPending else { return }
        isBumpPending = true
        Task { @MainActor [weak self] in
            guard let self, isBumpPending else { return }
            bump()
        }
    }
}

extension RevealGate {
    /// Read by `lockedSections` and its presentation form, so every list that screens follows it.
    var screeningRevision: Int {
        screening.revision
    }

    /// The installed controller committed a layout change: lists screen again on the next turn, if a lock is on (a list
    /// with no lock on screens nothing, and the lock turning on bumps the revision itself).
    func scheduleScreeningBump() {
        guard isAnyLockOn else { return }
        screening.scheduleBump()
    }
}
