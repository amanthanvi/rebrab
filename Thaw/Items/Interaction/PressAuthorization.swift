//
//  PressAuthorization.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Synchronization

/// Why a press or click was refused before OS submission.
nonisolated enum PressRefusalReason: Equatable, Sendable {
    case authorizationRevoked
    case deputyRevoked
    case zenStarted
    case terminating
    case folded
    case identityUnverified
    case uncertainDispatch
}

/// Terminal or intermediate outcome of a single AX press or click attempt.
nonisolated enum PressDispatchOutcome: Equatable, Sendable {
    case delivered(reactionObserved: Bool)
    case notDispatched
    case refused(PressRefusalReason)
    case uncertain

    var didReact: Bool {
        if case let .delivered(reacted) = self { return reacted }
        return false
    }

    /// This outcome once the owner had time to show something. A press that got no answer counts as delivered when
    /// the owner reacts, and stays uncertain otherwise.
    func watching(_ snapshot: ClickReactionVerifier.Snapshot) async -> Self {
        switch self {
        case .refused, .notDispatched: return self
        case .delivered, .uncertain: break
        }
        let reacted = await ClickReactionVerifier.verifyAllowingLateOpen(against: snapshot).didReact
        return self == .uncertain && !reacted ? .uncertain : .delivered(reactionObserved: reacted)
    }
}

/// Distinguishes interactive UI activations (Rebrab Bar, Search, Hotkey, Item Hints)
/// from unattended/external triggers (Launcher URI, App Intent, proxy-press).
nonisolated enum ItemActivationTrigger: Equatable, Sendable {
    case interactive
    case external
}

/// Metadata for a single reveal grant copied into `PressCommitSnapshot` so off-main
/// commit checks enforce exact grant identity and read-time expiry without waiting
/// for `RevealGate`'s async `wakeUp` timer.
nonisolated struct PressCommitGrant: Equatable, Sendable {
    let id: UInt64
    let epoch: Int
    let deadline: ContinuousClock.Instant
}

/// Thread-safe snapshot of every reveal-lock and lifecycle input that decides whether
/// an in-flight press may still commit to macOS.
///
/// Updated synchronously on `@MainActor` in nanoseconds whenever `RevealGate`,
/// `AppSectionControlContext.orderDidCommit()`, or termination state changes.
/// Never held across blocking AX IPC so `@MainActor` revocations never stall.
nonisolated struct PressCommitSnapshot: Sendable {
    var securityGeneration: Int = 0
    var zenStarts: Int = 0
    var settingsEpoch: Int = 0
    /// Sections whose lock switch is turned on (`settings.locks`), backing `isAnyLockOn`.
    var lockSwitches: Set<MenuBarSectionName> = []
    /// Active section grants, with full epoch and deadline metadata.
    var sectionGrants: [MenuBarSectionName: PressCommitGrant] = [:]
    /// Active per-item grants by record key, with full epoch and deadline metadata.
    /// Multiple overlapping opens on the same key each own an independent grant entry.
    var itemGrants: [String: [PressCommitGrant]] = [:]
    /// Current layout assignment (`record.assignment`), synced on every commit so a
    /// mid-flight move into an already-locked section revokes an ungranted press.
    var assignment: [String: MenuBarSectionName] = [:]
    /// Set synchronously when termination starts (`announceQuit` / `applicationShouldTerminate`).
    var isTerminating: Bool = false

    var isAnyLockOn: Bool {
        !lockSwitches.isEmpty
    }

    func isGrantCurrent(_ grant: PressCommitGrant, now: ContinuousClock.Instant) -> Bool {
        grant.epoch == settingsEpoch && now < grant.deadline
    }

    /// Sections that are behind a lock right now (switch on and no current section grant).
    func currentlyLocked(now: ContinuousClock.Instant) -> Set<MenuBarSectionName> {
        Set(lockSwitches.filter { section in
            guard let grant = sectionGrants[section] else { return true }
            return !isGrantCurrent(grant, now: now)
        })
    }
}

/// Synchronized leaf lock carrying `PressCommitSnapshot` between `@MainActor`
/// revocations and off-main AX / main-run-loop tap commit checks.
nonisolated final class PressCommitGate: Sendable {
    private let state: Mutex<PressCommitSnapshot>
    private let uptime: @Sendable () -> ContinuousClock.Instant

    init(
        initial: PressCommitSnapshot = PressCommitSnapshot(),
        uptime: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.state = Mutex(initial)
        self.uptime = uptime
    }

    func update(_ body: (inout PressCommitSnapshot) -> Void) {
        state.withLock { body(&$0) }
    }

    func replace(with snapshot: PressCommitSnapshot) {
        state.withLock { $0 = snapshot }
    }

    func snapshot() -> PressCommitSnapshot {
        state.withLock { $0 }
    }

    func currentUptime() -> ContinuousClock.Instant {
        uptime()
    }
}

/// Route- and grant-bound authorization carried across async handoffs to every OS
/// press and synthetic mouse-down submission boundary.
nonisolated struct PressAuthorization: Sendable {
    /// Which concrete grant (or lack of lock coverage) admitted an item press.
    enum BoundGrant: Equatable, Sendable {
        /// Bound to a specific per-item grant ID (survives normal Rebrab Bar close).
        case itemGrant(id: UInt64)
        /// Bound to a specific section grant ID (relock + re-unlock cannot revive it).
        case sectionGrant(section: MenuBarSectionName, id: UInt64)
        /// Admitted without a grant; still invalidated if the item or a sibling of its
        /// app moves into an already-locked section or a lock turns on.
        case unprotected
    }

    enum Scope: Equatable, Sendable {
        case item(key: String, boundGrant: BoundGrant)
        /// Lock-free `rebrab://proxy-press?bundle=X`: requires no lock switch on.
        case processOnly(bundle: String)
    }

    let gate: PressCommitGate
    let capturedSecurityGeneration: Int
    /// Captured unconditionally at admission so any Zen Mode start after admission refuses
    /// the press regardless of whether concealment later changes.
    let capturedZenStarts: Int
    let scope: Scope
    let deputy: DeputyAdmission?

    /// Returns `nil` when submission is still authorized, or the refusal reason.
    func refusalReason() -> PressRefusalReason? {
        if let deputy, !deputy.isStillValid() {
            return .deputyRevoked
        }
        let snapshot = gate.snapshot()
        if snapshot.isTerminating {
            return .terminating
        }
        if snapshot.securityGeneration != capturedSecurityGeneration {
            return .authorizationRevoked
        }
        if snapshot.zenStarts != capturedZenStarts {
            return .zenStarted
        }
        return scopeRefusalReason(snapshot: snapshot, now: gate.currentUptime())
    }

    private func scopeRefusalReason(
        snapshot: PressCommitSnapshot,
        now: ContinuousClock.Instant
    ) -> PressRefusalReason? {
        switch scope {
        case let .item(key, boundGrant):
            return boundGrantRefusalReason(key: key, boundGrant: boundGrant, snapshot: snapshot, now: now)
        case .processOnly:
            return snapshot.isAnyLockOn ? .authorizationRevoked : nil
        }
    }

    private func boundGrantRefusalReason(
        key: String,
        boundGrant: BoundGrant,
        snapshot: PressCommitSnapshot,
        now: ContinuousClock.Instant
    ) -> PressRefusalReason? {
        switch boundGrant {
        case let .itemGrant(id):
            guard let grant = snapshot.itemGrants[key]?.first(where: { $0.id == id }),
                  snapshot.isGrantCurrent(grant, now: now)
            else {
                return .authorizationRevoked
            }
            return nil
        case let .sectionGrant(section, id):
            guard let grant = snapshot.sectionGrants[section],
                  grant.id == id,
                  snapshot.isGrantCurrent(grant, now: now)
            else {
                return .authorizationRevoked
            }
            let locked = snapshot.currentlyLocked(now: now)
            let needsGrant = !locked.isEmpty
                && RevealLockOwners.needsGrant(key, in: snapshot.assignment, locked: locked)
            return needsGrant ? .authorizationRevoked : nil
        case .unprotected:
            let locked = snapshot.currentlyLocked(now: now)
            let needsGrant = !locked.isEmpty
                && RevealLockOwners.needsGrant(key, in: snapshot.assignment, locked: locked)
            return needsGrant ? .authorizationRevoked : nil
        }
    }

    var isStillAuthorized: Bool {
        refusalReason() == nil
    }
}
