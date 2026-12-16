//
//  TriggerEngine+Pause.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Local state for engines that require a verified host. The transport owns authentication, ordering
/// and wire epochs. These identities fence work already handed to the engine on the main actor.
@MainActor
final class TriggerPause {
    var session: UUID?
    var zen = false
    private var lastFocus: Bool?
    private(set) var focus = false
    /// A source must capture this at start, before any asynchronous work.
    var generation = UUID()
    /// The current connection and pause causes have been acknowledged. Ordinary changes to
    /// the hold set need their own acknowledgment, without restarting all condition sources.
    var synchronized = false
    var hasSample = false
    var hasItemList = false

    var canSample: Bool { synchronized && !zen && !focus }
    var canAct: Bool { canSample && hasSample }

    var snapshot = EngineHoldSnapshot()
    /// Local editor feedback. Omitted keys remain in their rules' contributions for reconsideration.
    var omitted: [TriggerHoldKey] = []
    var needsSnapshot = false
    var acknowledged = false
    var retained: TriggerHoldSet = [:]
    var pendingAdditions = Set<TriggerHoldKey>()
    var contributions: [UUID: TriggerHoldSet] = [:]
    var retainedExpiry: (deadline: UInt64, cancel: @MainActor () -> Void)?
    var deadlines: [UUID: UInt64] = [:]
    var retired = Set<UUID>()

    // A new challenger can be pending while the host still owes a result for the settings in force.
    var provisionalOwner: TriggerEngine.SentProfile?
    var cancelObservationWait: (@MainActor () -> Void)?

    var waitingForObservation: Bool { cancelObservationWait != nil }

    func endObservationWait() {
        cancelObservationWait?()
        cancelObservationWait = nil
    }

    func waitsForClear(_ id: UUID, wanted: Bool) -> Bool {
        if !wanted { retired.remove(id) }
        return retired.contains(id)
    }

    /// Missing readings retain a known value only while access and the preference are continuous.
    func updateFocus(_ reading: TriggerEnvironment, enabled: Bool) -> Bool {
        let previous = focus
        if enabled && reading.permission(.focus).isGranted {
            switch reading.focus {
            case .on: lastFocus = true
            case .off: lastFocus = false
            case .unknown: break
            }
            focus = lastFocus ?? true
        } else {
            lastFocus = nil
            focus = false
        }
        return previous != focus
    }
}

extension TriggerEngine {
    var canAct: Bool { pause?.canAct ?? true }

    func acceptsHostSession(_ session: UUID?) -> Bool {
        guard let pause else { return true }
        return session != nil && session == pause.session
    }

    /// Called once per verified connection, including a replacement without an intervening EOF.
    @discardableResult
    func beginHostSession(zen: Bool) -> UUID {
        let session = UUID()
        resetSession(session, zen: zen)
        return session
    }

    func resetSession(_ session: UUID?, zen: Bool) {
        guard let pause else { return }
        pause.session = session
        pause.zen = zen
        awaitingProfileReport = true
        currentProfileID = nil
        pause.endObservationWait()
        lastSent = nil
        profile = nil
        isCurrentSessionConfirmed = false
        // Keep the winning condition and any manual override. Reconnecting is not a new episode.
        invalidateReadings(clearMirror: true)
    }

    /// A new verified host epoch needs a new acknowledgment even if Zen has the same value.
    func setZen(_ zen: Bool, session: UUID) {
        guard let pause, acceptsHostSession(session) else { return }
        pause.zen = zen
        invalidateReadings(clearMirror: zen)
    }

    private func invalidateReadings(clearMirror: Bool) {
        guard let pause else { return }
        retireRuns()
        pause.synchronized = false
        pause.hasSample = false
        pause.hasItemList = false
        pause.generation = UUID()
        environment = TriggerEnvironment()
        pending.values.forEach { $0.cancel() }
        pending.removeAll()
        expected?.cancel()
        expected = nil
        if clearMirror { replaceRetained([:]) }
        pause.needsSnapshot = true
        refreshSnapshot()
        onChange?()
    }

    /// Capture the generation when starting a source. On resume supply a new environment, leaving
    /// asynchronous values unknown until those sources themselves have reported in this generation.
    func update(_ reading: TriggerEnvironment, generation: UUID?, pauseDuringFocus: Bool) {
        guard let pause, generation == pause.generation else { return }
        if pause.updateFocus(reading, enabled: pauseDuringFocus) {
            invalidateReadings(clearMirror: false)
            return
        }
        guard pause.canSample else { return }
        pause.hasSample = true
        environment = reading
        evaluate()
    }

    /// An edit retires its old episode even when it keeps the rule ID. A live timed reveal must not
    /// start a new duration on resume just because the user edited it while it was paused.
    func retireChanges(to updated: [Trigger]) {
        guard let pause else { return }
        let byID = Dictionary(updated.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for old in triggers where byID[old.id] != old {
            pause.needsSnapshot = true
            let id = old.id
            cancelPending(id)
            let enabled = byID[id]?.isEnabled == true
            if active.remove(id) != nil, enabled, !canAct || expiredHolds.contains(id) {
                pause.retired.insert(id)
            }
            if !enabled { pause.retired.remove(id) }
            endHold(id)
            if conditionWinner?.owner == id {
                conditionWinner = nil
                conditionWasOverridden = false
            }
            retireProfileRequest(of: id)
            if profile?.owner == id, !canAct || enabled || !hasRestoreAuthority || old.condition.evaluate(in: currentReading, isActive: true) == .unknown {
                profile = nil
                isCurrentSessionConfirmed = false
            }
        }
    }

    /// Until the result arrives, another switch could capture the profile from before an admitted
    /// apply. Wait at most one confirmation window, without storing any action to run afterwards.
    private func retireProfileRequest(of id: UUID) {
        guard let pause, let sent = lastSent, sent.candidate?.owner == id, sent.state.mayOwn else { return }
        expected?.cancel()
        expected = nil
        lastSent?.state = .observationOnly
        pause.cancelObservationWait = clock.after(Self.confirmationWindow) { [weak self] in
            guard let self, self.lastSent?.request == sent.request, self.pause?.waitingForObservation == true else { return }
            self.pause?.cancelObservationWait = nil
            // Leave the request observable until replaced. With no answer there is no
            // trustworthy profile to restore if the next switch goes ahead now.
            self.currentProfileID = nil
            self.profile = nil
            self.isCurrentSessionConfirmed = false
            self.reconcileProfile()
            self.onChange?()
        }
    }
}
