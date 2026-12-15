//
//  ModuleHost+Channel.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

extension ModuleHost {
    /// Starts the authenticated module event socket and arms the initial Scripts backlog enable state.
    /// Call before `profileManager.performSetup` so startup switches never race ahead of the server.
    func startEventServer() {
        guard remote() == nil, !isEventServerStarted else { return }
        isEventServerStarted = true
        applyScriptsBacklog(hostPhase == .active && isEnabled(.scripts))
        environment.startEventServer()
    }

    // MARK: Peer Enrollment (one rule for the snapshot and for authentication)

    /// The enrollment generation a peer for `identifier` may hold, read from its slot alone, or `nil` when no
    /// peer may enroll. Ignores the host phase; callers decide between `.active` and `.quittingDrain`.
    ///
    /// - `running`: the verified instance, even if a refused reopen downgraded the disk verdict (Opus N-e).
    /// - `idle`: a hand-launched peer at the bundled URL, while the bundle on disk launches and the slot
    ///   isn't refused.
    /// - `launching`, `stopping`, `stopUnresolved`: nobody, so a stopped or unverified instance can't enroll.
    func enrollmentGeneration(for identifier: String) -> ModuleEnrollmentGeneration? {
        guard isEnabled(identifier), let record = slots[identifier] else { return nil }
        switch record.slot {
        case let .running(running):
            return ModuleEnrollmentGeneration(
                roleGeneration: record.roleGeneration,
                trackedPID: running.instance.identity.pid,
                trackedStartTime: running.instance.identity.startTime
            )
        case let .idle(outcome, _, notice):
            guard installed[identifier]?.verdict == .launch else { return nil }
            if case .refused = outcome { return nil }
            // Defense in depth: the launch path that sets this notice also sets `.refused`.
            if case .unownedLaunchReturned? = notice { return nil }
            return ModuleEnrollmentGeneration(roleGeneration: record.roleGeneration)
        case .launching, .stopping, .stopUnresolved:
            return nil
        }
    }

    /// A bundle that moved to another URL while its slot is idle gets a fresh enrollment generation, so a peer
    /// enrolled against the departed bundle is closed at its next check (#423 Sol B2). An active slot keeps its
    /// frozen URL and is stopped by `refresh` when that URL departs.
    func advanceGenerationsForMovedIdleBundles(previous: [String: InstalledBundle]) {
        for (identifier, old) in previous {
            guard var record = slots[identifier], record.slot.isIdle,
                  let current = installed[identifier],
                  !Self.sameCanonicalPlace(current.canonicalURL, old.canonicalURL)
            else { continue }
            record.roleGeneration = nextGeneration()
            slots[identifier] = record
        }
    }

    /// Snapshots live peer enrollment for `role` after awaiting any in-flight launch, so a connecting
    /// module can't bypass post-launch verification through the hand-launched branch.
    func resolvePeerEnrollment(for role: ModuleIdentifier) async -> HostPeerEnrollment {
        let identifier = role.rawValue
        await awaitLaunchSettlement(of: identifier)
        let refused = HostPeerEnrollment(isEnabled: false, trackedProcess: nil, bundledModuleURL: nil)
        guard hostPhase == .active, let generation = enrollmentGeneration(for: identifier) else { return refused }
        if let instance = runningInstance(for: identifier) {
            let tracked = HostPeerEnrollment.TrackedProcess(
                pid: instance.identity.pid,
                startTime: instance.identity.startTime,
                bundleURL: instance.canonicalURL,
                enrollmentGeneration: generation
            )
            return HostPeerEnrollment(
                isEnabled: true,
                trackedProcess: tracked,
                bundledModuleURL: instance.canonicalURL,
                enrollmentGeneration: generation
            )
        }
        guard let bundledURL = installed[identifier]?.canonicalURL else { return refused }
        return HostPeerEnrollment(
            isEnabled: true,
            trackedProcess: nil,
            bundledModuleURL: bundledURL,
            enrollmentGeneration: generation
        )
    }

    /// Waits, at most until the launch's own caller deadline, for an in-flight launch of `identifier` to settle.
    /// The waiter joins the attempt's caller waiters, which every exit from `launching` resumes; it changes no
    /// lifecycle state. A launch already past its caller deadline (a reserved `.spawning`) isn't waited on.
    private func awaitLaunchSettlement(of identifier: String) async {
        guard var record = slots[identifier],
              case var .launching(attempt) = record.slot,
              !attempt.cancelRequested,
              !attempt.timedOutForCallers,
              environment.monotonicNow() < attempt.callerDeadline
        else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            attempt.waiters.append(OnceWaiter(continuation, deadline: attempt.callerDeadline))
            record.slot = .launching(attempt)
            slots[identifier] = record
        }
    }

    /// Publishes the eligible role -> enrollment status map for `ModuleEventServer`'s non-blocking checks at
    /// authentication, `ready`, every send, and resumed socket writes. Called from `syncDerivedState()` after
    /// every transition. Once quit draining begins the map is frozen at what `prepareForHostQuit()` published,
    /// so the queued quit broadcast reaches every live peer (Opus S-1).
    func syncEnrollmentSnapshot() {
        guard hostPhase == .active else { return }
        publishEnrollmentSnapshot(draining: false)
    }

    func publishEnrollmentSnapshot(draining: Bool) {
        var snapshot: [ModuleIdentifier: RoleEnrollmentStatus] = [:]
        for role in ModuleIdentifier.allCases {
            guard let generation = enrollmentGeneration(for: role.rawValue) else { continue }
            snapshot[role] = draining ? .quittingDrain(generation) : .active(generation)
        }
        let published = snapshot
        enrollmentStatusLock.withLock { $0 = published }
    }

    /// Publishes the empty enrollment map once `broadcastHostQuitting` has been queued on `ioQueue`.
    nonisolated func clearEnrollmentAfterQuitBroadcast() {
        enrollmentStatusLock.withLock { $0 = [:] }
    }

    /// Non-blocking enrollment status lookup for `ModuleEventServer`'s I/O queue.
    nonisolated func currentEnrollmentStatus(for role: ModuleIdentifier) -> RoleEnrollmentStatus {
        enrollmentStatusLock.withLock { $0[role] ?? .unavailable }
    }

    /// Returns the active enrollment generation for `role`, or `nil` when disabled, draining, or unavailable.
    nonisolated func currentActiveGeneration(for role: ModuleIdentifier) -> ModuleEnrollmentGeneration? {
        guard case let .active(generation) = currentEnrollmentStatus(for: role) else { return nil }
        return generation
    }

    /// After a stop the host asked for, publishes the new snapshot and closes the stopped role's socket, unless the host
    /// is quitting (Opus S-1). The role is the slot's frozen identifier, never the manifest on disk (#423 R-1).
    func syncAndDisconnectIfNotQuitting(identifier: String) {
        guard hostPhase == .active else { return }
        syncEnrollmentSnapshot()
        if let role = ModuleIdentifier(rawValue: identifier) {
            environment.disconnectModule(role)
        }
    }
}
