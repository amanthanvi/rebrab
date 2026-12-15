//
//  ModuleHost+StopSchedule.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

extension ModuleHost {
    func armStopSchedule(for stopping: StoppingState, identifier: String) -> Task<Void, Never> {
        let stopToken = stopping.stopToken
        let phaseTag = stopping.phase.tag
        let phaseDeadline = stopping.phase.deadline
        let identity = stopping.instance.identity
        let waitRetry = environment.waitForStopRetry
        let baseDelays = environment.stopRetryDelays
        let postSettle = environment.retryPostForceSettleSeconds
        switch stopping.phase {
        case .automatic, .retryAwaitingPoliteQuit:
            return Task { @MainActor [weak self] in
                await Self.runBoundedStopSchedule(
                    host: { self },
                    identifier: identifier,
                    stopToken: stopToken,
                    phase: phaseTag,
                    deadline: phaseDeadline,
                    identity: identity,
                    delays: baseDelays,
                    waitRetry: waitRetry
                )
            }
        case let .retryGrace(_, forceAt):
            return Task { @MainActor [weak self] in
                await Self.runRetryGraceSchedule(
                    host: { self },
                    identifier: identifier,
                    stopToken: stopToken,
                    identity: identity,
                    forceAt: forceAt,
                    pollDelays: baseDelays,
                    waitRetry: waitRetry
                )
            }
        case .retryPostForce:
            let settleSlices = postSettle > 0.25 ? [0.25, postSettle - 0.25] : [max(postSettle, 0.01)]
            return Task { @MainActor [weak self] in
                await Self.runBoundedStopSchedule(
                    host: { self },
                    identifier: identifier,
                    stopToken: stopToken,
                    phase: phaseTag,
                    deadline: phaseDeadline,
                    identity: identity,
                    delays: settleSlices,
                    waitRetry: waitRetry
                )
            }
        }
    }

    private static func runBoundedStopSchedule(
        host: @escaping @MainActor () -> ModuleHost?,
        identifier: String,
        stopToken: UInt64,
        phase: StopPhaseTag,
        deadline: ContinuousClock.Instant,
        identity: ProcessIdentity,
        delays: [TimeInterval],
        waitRetry: @escaping @MainActor (TimeInterval) async -> Void
    ) async {
        for delay in delays {
            guard !Task.isCancelled, let currentHost = host(), currentHost.isStopActive(identifier: identifier, stopToken: stopToken, phase: phase) else { return }
            let remaining = ModuleHost.remainingSeconds(until: deadline, from: currentHost.environment.monotonicNow())
            if remaining <= 0 { break }
            await waitRetry(min(delay, remaining))
            guard !Task.isCancelled, let activeHost = host() else { return }
            activeHost.transition(identifier, on: .stopTick(stopToken: stopToken, phase: phase, identity: identity))
            guard activeHost.isStopActive(identifier: identifier, stopToken: stopToken, phase: phase) else { return }
        }
        guard !Task.isCancelled, let currentHost = host(), currentHost.isStopActive(identifier: identifier, stopToken: stopToken, phase: phase) else { return }
        currentHost.transition(identifier, on: .stopTimedOut(stopToken: stopToken, phase: phase, identity: identity))
    }

    private static func runRetryGraceSchedule(
        host: @escaping @MainActor () -> ModuleHost?,
        identifier: String,
        stopToken: UInt64,
        identity: ProcessIdentity,
        forceAt: ContinuousClock.Instant,
        pollDelays: [TimeInterval],
        waitRetry: @escaping @MainActor (TimeInterval) async -> Void
    ) async {
        for delay in pollDelays {
            guard !Task.isCancelled, let currentHost = host(), currentHost.isStopActive(identifier: identifier, stopToken: stopToken, phase: .retryGrace) else { return }
            let remaining = ModuleHost.remainingSeconds(until: forceAt, from: currentHost.environment.monotonicNow())
            if remaining <= 0 { break }
            await waitRetry(min(delay, remaining))
            guard !Task.isCancelled, let activeHost = host() else { return }
            activeHost.transition(identifier, on: .stopTick(stopToken: stopToken, phase: .retryGrace, identity: identity))
            guard activeHost.isStopActive(identifier: identifier, stopToken: stopToken, phase: .retryGrace) else { return }
        }
        for _ in 0 ..< 16 {
            guard !Task.isCancelled, let currentHost = host(), currentHost.isStopActive(identifier: identifier, stopToken: stopToken, phase: .retryGrace) else { return }
            let remaining = ModuleHost.remainingSeconds(until: forceAt, from: currentHost.environment.monotonicNow())
            if remaining > 0 {
                await waitRetry(remaining + 0.01)
                guard !Task.isCancelled, let activeHost = host() else { return }
                activeHost.transition(identifier, on: .stopTick(stopToken: stopToken, phase: .retryGrace, identity: identity))
            } else {
                currentHost.transition(identifier, on: .stopTick(stopToken: stopToken, phase: .retryGrace, identity: identity))
                break
            }
        }
        guard !Task.isCancelled, let currentHost = host(), currentHost.isStopActive(identifier: identifier, stopToken: stopToken, phase: .retryGrace) else { return }
        currentHost.transition(identifier, on: .stopTimedOut(stopToken: stopToken, phase: .retryGrace, identity: identity))
    }

    private func isStopActive(identifier: String, stopToken: UInt64, phase: StopPhaseTag) -> Bool {
        guard case let .stopping(stopping) = slots[identifier]?.slot else { return false }
        return stopping.stopToken == stopToken && stopping.phase.tag == phase
    }

    func advanceStopPhaseTick(
        identifier: String,
        stopToken: UInt64,
        identity: ProcessIdentity,
        currentLiveness: ProcessLiveness,
        stopping: inout StoppingState
    ) -> Bool {
        let now = environment.monotonicNow()
        switch stopping.phase {
        case let .automatic(deadline):
            if now >= deadline {
                reduceStopTimedOut(identifier: identifier, stopToken: stopToken, phase: .automatic, identity: identity)
                return true
            }
            if currentLiveness == .alive, stopping.quitSentAt == nil, stopping.instance.process.requestTermination() {
                stopping.quitSentAt = environment.now()
            }
            return false
        case let .retryAwaitingPoliteQuit(quitWaitDeadline):
            return handleRetryAwaitingPoliteQuitTick(
                identifier: identifier,
                stopToken: stopToken,
                identity: identity,
                quitWaitDeadline: quitWaitDeadline,
                now: now,
                currentLiveness: currentLiveness,
                stopping: &stopping
            )
        case let .retryGrace(_, forceAt):
            if now >= forceAt {
                performRetryForceDecision(
                    identifier: identifier,
                    stopToken: stopToken,
                    identity: identity,
                    stopping: &stopping
                )
            }
            return false
        case let .retryPostForce(deadline):
            if now >= deadline {
                reduceStopTimedOut(identifier: identifier, stopToken: stopToken, phase: .retryPostForce, identity: identity)
                return true
            }
            return false
        }
    }

    private func handleRetryAwaitingPoliteQuitTick(
        identifier: String,
        stopToken: UInt64,
        identity: ProcessIdentity,
        quitWaitDeadline: ContinuousClock.Instant,
        now: ContinuousClock.Instant,
        currentLiveness: ProcessLiveness,
        stopping: inout StoppingState
    ) -> Bool {
        if now >= quitWaitDeadline {
            reduceStopTimedOut(identifier: identifier, stopToken: stopToken, phase: .retryAwaitingPoliteQuit, identity: identity)
            return true
        }
        guard currentLiveness == .alive, stopping.instance.process.requestTermination() else {
            return false
        }
        let acceptedAt = environment.monotonicNow()
        stopping.quitSentAt = stopping.quitSentAt ?? environment.now()
        stopping.retryAcceptedQuitAt = acceptedAt
        if stopping.instance.process.liveness() == .exited {
            finishStoppingAsExited(identifier: identifier, stopping: stopping)
            return true
        }
        // Sol B3 / S1 / Carbon 1 & nit 5: rotate stopToken and schedule force decision on this accepted quit's 5 s grace clock.
        stopping.stopToken = nextOpToken()
        stopping.phase = .retryGrace(acceptedAt: acceptedAt, forceAt: acceptedAt + .seconds(environment.retryForceGraceSeconds))
        stopping.retryTask?.cancel()
        stopping.retryTask = armStopSchedule(for: stopping, identifier: identifier)
        return false
    }

    /// Re-verifies identity, retry token, ownership, liveness, accepted quit, and host phase at force dispatch (Sol B3).
    private func performRetryForceDecision(
        identifier: String,
        stopToken: UInt64,
        identity: ProcessIdentity,
        stopping: inout StoppingState
    ) {
        if hostPhase == .active,
           stopping.isExplicitRetry,
           stopping.stopToken == stopToken,
           stopping.instance.identity == identity,
           stopping.retryAcceptedQuitAt != nil,
           !stopping.escalationSent,
           stopping.instance.process.hasOwnedAttribution,
           stopping.instance.process.liveness() == .alive
        {
            if stopping.instance.process.requestForceTermination() {
                stopping.escalationSent = true
            }
        }
        let settleDeadline = environment.monotonicNow() + .seconds(environment.retryPostForceSettleSeconds)
        stopping.stopToken = nextOpToken()
        stopping.phase = .retryPostForce(deadline: settleDeadline)
        stopping.retryTask?.cancel()
        stopping.retryTask = armStopSchedule(for: stopping, identifier: identifier)
    }
}
