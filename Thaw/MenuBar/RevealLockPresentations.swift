//
//  RevealLockPresentations.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Observation

/// The open Layout and preview hosts, and each one's own Unlock (MB-SEC-056, wringer 06#8).
///
/// A presentation grant unlocks its own presentation's reads and Layout edits, and nothing else: the gate's global
/// reads (`isLocked(_:)`, `lockedSections`, Search, presses, swaps) never consult this store, and the hiding plan asks
/// it only for the one capture lease (#499), which lets a Capture pressed in a host show what that host's grants open.
/// Each opening has a serial, so an answer for a host that closed, or closed and opened again, while its dialog was up
/// grants nothing. Only the gate writes here; observed, so a placeholder follows its own unlock.
@MainActor
@Observable
final class RevealLockPresentations {
    /// Each open host's own grants, by section.
    private(set) var grants: [UUID: [MenuBarSectionName: RevealGate.Grant]] = [:] {
        didSet {
            guard grants != oldValue else { return }
            // A capture lease lives exactly as long as its host's grants stay as they were at its mint (#499).
            if let host = captureLease?.host, grants[host] != oldValue[host] { endCaptureLease() }
            onGrantsChange?()
        }
    }
    /// Called at once whenever a host's grants change (an Unlock, its lapse, a relock or a close), so the gate's screening
    /// revision moves with them as it does for section grants (MB-SEC-056, 06#1).
    @ObservationIgnored var onGrantsChange: (@MainActor () -> Void)?
    /// The open hosts, each with the serial of its opening.
    private(set) var openings: [UUID: UInt64] = [:]
    @ObservationIgnored private var lastSerial: UInt64 = 0
    /// The one capture lease (#499); any change to its host's grants ends it.
    @ObservationIgnored private(set) var captureLease: RevealGate.CaptureLease?
    /// Called once after a lease is stored and once after it ends, so the plan follows it.
    @ObservationIgnored var onLeasesChanged: (@MainActor () -> Void)?

    /// Registers a host as open. Opening one that is open keeps its serial, so a repeated appear can't end a dialog.
    func open(_ id: UUID) {
        guard openings[id] == nil else { return }
        lastSerial &+= 1
        openings[id] = lastSerial
    }

    /// The host closed: its grants end, and no other host's. Answers whether it held any.
    @discardableResult
    func close(_ id: UUID) -> Bool {
        openings[id] = nil
        return grants.removeValue(forKey: id) != nil
    }

    /// The serial of the host's current opening; nil while it is closed.
    func opening(of id: UUID) -> UInt64? {
        openings[id]
    }

    /// Whether id is an open host; false without one.
    func isOpen(_ id: UUID?) -> Bool {
        id.flatMap { openings[$0] } != nil
    }

    /// Gives id's opening serial the grant for sections, while that opening is still the one open. Answers whether it did.
    @discardableResult
    func install(_ grant: RevealGate.Grant, for sections: [MenuBarSectionName], in id: UUID, opening serial: UInt64) -> Bool {
        guard openings[id] == serial, !sections.isEmpty else { return false }
        for section in sections {
            grants[id, default: [:]][section] = grant
        }
        return true
    }

    /// The grant id holds for section, current or not; nil without an id.
    func grant(_ section: MenuBarSectionName, in id: UUID?) -> RevealGate.Grant? {
        id.flatMap { grants[$0]?[section] }
    }

    /// A benign relock: every host's grant for a section not kept ends. Answers whether any did.
    @discardableResult
    func end(keeping kept: [MenuBarSectionName]) -> Bool {
        prune { kept.contains($0.key) }
    }

    /// Drops the grants whose deadline has passed, and a capture lease past its own. Answers whether any grant did.
    @discardableResult
    func expire(at now: ContinuousClock.Instant) -> Bool {
        if let lease = captureLease, lease.deadline <= now { endCaptureLease(lease.id) }
        return prune { $0.value.deadline > now }
    }

    /// A hard relock or Zen's start: every host's grants end, and the capture lease with them. The hosts stay open.
    func clear() {
        endCaptureLease()
        guard !grants.isEmpty else { return }
        grants = [:]
    }

    /// Stores the capture lease, then calls `onLeasesChanged`. The gate stores only when none is.
    func store(_ lease: RevealGate.CaptureLease) {
        captureLease = lease
        onLeasesChanged?()
    }

    /// Ends the capture lease, or only the one id names, and calls `onLeasesChanged` once if one ended. Answers whether it did.
    @discardableResult
    func endCaptureLease(_ id: UInt64? = nil) -> Bool {
        guard let lease = captureLease, id.map({ $0 == lease.id }) ?? true else { return false }
        captureLease = nil
        onLeasesChanged?()
        return true
    }

    /// Every deadline held, the capture lease's included, for the gate's wake-up.
    var deadlines: [ContinuousClock.Instant] {
        grants.values.flatMap { $0.values.map(\.deadline) } + (captureLease.map { [$0.deadline] } ?? [])
    }

    private func prune(keeping keeps: ((key: MenuBarSectionName, value: RevealGate.Grant)) -> Bool) -> Bool {
        let pruned = grants.compactMapValues { held -> [MenuBarSectionName: RevealGate.Grant]? in
            let left = held.filter(keeps)
            return left.isEmpty ? nil : left
        }
        guard pruned != grants else { return false }
        grants = pruned
        return true
    }
}
