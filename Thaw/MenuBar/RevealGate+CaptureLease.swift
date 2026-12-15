//
//  RevealGate+CaptureLease.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// The capture lease (#499): lets Capture Hidden Items show, one batch at a time, the items the pressing Layout or preview
/// host's own Unlock opens, and nothing else. It reaches the plan's two reveal-lock filters and its own batch's `admit` and
/// `commit`, never a global read, a press, a move, a swap or a list. It hangs from the host grants in
/// `RevealLockPresentations`, so any change to them ends it.
extension RevealGate {
    /// The host a capture was pressed in, and the opening it was pressed in.
    nonisolated struct CaptureHost: Equatable, Sendable {
        let id: UUID
        /// The host's opening serial at the press; 0, which no opening ever has (serials start at 1), when it had none.
        let opening: UInt64

        /// What a press in presentation id carries: nil without an id, and opening 0 for an id with no opening, which every
        /// check refuses.
        @MainActor
        static func pressing(_ id: UUID?, in gate: RevealGate) -> CaptureHost? {
            id.map { CaptureHost(id: $0, opening: gate.presentations.opening(of: $0) ?? 0) }
        }
    }

    /// One batch's lease: its id (the grant id source), the host, the canonical keys it lets show, and its deadline.
    nonisolated struct CaptureLease: Equatable, Sendable {
        let id: UInt64
        let host: UUID
        let keys: Set<String>
        let deadline: ContinuousClock.Instant
    }

    /// Whether host is still the opening a capture was pressed in. True with no host.
    func isPressing(_ host: CaptureHost?) -> Bool {
        host.map { presentations.opening(of: $0.id) == $0.opening } ?? true
    }

    /// The host's grants that open the item for a capture lease: a current grant of host for each section that puts it or
    /// its app behind the lock (`RevealLockOwners.coveringLockSections`, the plan's own rule). Empty when nothing is locked
    /// or the item needs no lease; nil when any lock is on and the record is held or missing, or when host lacks a current
    /// grant a covering section needs.
    func captureCoverage(of identifier: String, in host: UUID) -> [MenuBarSectionName: Grant]? {
        let locked = lockedSections
        guard !locked.isEmpty else { return [:] }
        guard let assignment = unheldAssignment else { return nil }
        var grants: [MenuBarSectionName: Grant] = [:]
        for section in RevealLockOwners.coveringLockSections(of: SectionLayoutRecord.key(identifier), in: assignment, locked: locked) {
            guard let grant = presentations.grant(section, in: host), isCurrent(grant) else { return nil }
            grants[section] = grant
        }
        return grants
    }

    /// Whether a capture in host may reveal the item: host's lists show it, and a lease could cover it.
    func isCapturable(_ identifier: String, in host: UUID) -> Bool {
        !isScreened(identifier, for: host) && captureCoverage(of: identifier, in: host) != nil
    }

    /// Stores the one capture lease, for the items of a batch that need one and host's grants cover, re-plans and wakes at
    /// its deadline. Nil, storing nothing, in the settings process, while terminating, while a lease is stored, when host
    /// isn't the opening pressed, or when no item needs one.
    func beginCaptureLease(_ identifiers: [String], for host: CaptureHost, isSettingsProcess: Bool = SettingsProcessApp.isRequested) -> CaptureLease? {
        guard !isSettingsProcess, !isTerminating, presentations.captureLease == nil, isPressing(host) else { return nil }
        let keys = Set(identifiers.filter { captureCoverage(of: $0, in: host.id)?.isEmpty == false }.map(SectionLayoutRecord.key))
        guard !keys.isEmpty else { return nil }
        let deadline = currentUptime() + Constants.MenuBarTuning.revealCaptureLeaseCap
        let id = grant(exactDeadline: deadline, epoch: settings.epoch, isAuthenticated: false).id
        let lease = CaptureLease(id: id, host: host.id, keys: keys, deadline: deadline)
        // Set at the first lease: the gate's init is in a file at its length limit. Weak, and read when it fires.
        if presentations.onLeasesChanged == nil {
            presentations.onLeasesChanged = { [weak self] in self?.menuBarManager?.sectionController.refresh() }
        }
        presentations.store(lease)
        scheduleWakeUp()
        return lease
    }

    /// Ends the lease id names while it is the one stored; a stale or second end does nothing.
    func endCaptureLease(_ id: UInt64) {
        presentations.endCaptureLease(id)
    }

    /// Whether the stored lease lets the plan show the item now: before its deadline, not terminating, the item among its
    /// keys, and every section covering it, by the current record and lock, open in its host.
    func isCaptureLeased(_ identifier: String) -> Bool {
        guard let lease = presentations.captureLease, currentUptime() < lease.deadline, !isTerminating,
              lease.keys.contains(SectionLayoutRecord.key(identifier))
        else { return false }
        return captureCoverage(of: identifier, in: lease.host)?.isEmpty == false
    }

    /// The same, for the lease that admitted a capture's pair: false once another, or none, is stored.
    func isCaptureLeased(_ identifier: String, by lease: CaptureLease) -> Bool {
        presentations.captureLease?.id == lease.id && isCaptureLeased(identifier)
    }
}
