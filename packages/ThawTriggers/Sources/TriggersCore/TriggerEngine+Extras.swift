//
//  TriggerEngine+Extras.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Switching every trigger off, the test run and log, how long a hold lasts and the cooldown.
extension TriggerEngine {
    /// Lets go of every trigger at once, as when they are all switched off. A profile a trigger switched to
    /// is switched back, unless `offProfile` is given, which takes its place.
    public func suspend(applying offProfile: UUID?) {
        if offProfile != nil {
            profile = nil
            if pause != nil { isCurrentSessionConfirmed = false }
        }
        setTriggers([])
        note(.allOff)
        if let offProfile, effectiveProfileID != offProfile {
            requestProfile(offProfile)
        }
    }

    /// Switches to the profile chosen for when all triggers are off, if it isn't the one in force.
    public func applyOffProfile(_ id: UUID) {
        if effectiveProfileID != id {
            requestProfile(id)
        }
    }

    /// Adds a line to the log: a test run, or a change to the switch above all the triggers.
    public func record(_ kind: TriggerEvent.Kind, trigger: UUID? = nil) {
        note(kind, trigger: trigger)
        onChange?()
    }

    public func clearLog() {
        log.clear()
    }

    func note(_ kind: TriggerEvent.Kind, trigger: UUID? = nil) {
        log.append(TriggerEvent(date: clock.now(), triggerID: trigger, kind: kind))
    }

    /// What a trigger would do if the conditions were as they are now, without doing it.
    public func testRun(of trigger: Trigger) -> TriggerTestRun {
        let run = trigger.testRun(in: currentReading)
        record(.testRun(run.overall), trigger: triggers.contains { $0.id == trigger.id } ? trigger.id : nil)
        return run
    }

    /// How much of a trigger's cooldown is left, counted from when it last started.
    func cooldownRemaining(_ trigger: Trigger) -> TimeInterval {
        guard trigger.cooldownSeconds > 0, let last = lastStart[trigger.id] else { return 0 }
        return max(0, last.addingTimeInterval(trigger.cooldownSeconds).timeIntervalSince(clock.now()))
    }

    // MARK: Reveal time

    func beginHold(_ trigger: Trigger) {
        guard trigger.holdsItems else { return }
        holds.insert(trigger.id)
        timeHold(trigger)
    }

    /// Sets the timer a hold's reveal duration asks for, replacing any earlier one.
    private func timeHold(_ trigger: Trigger) {
        let id = trigger.id
        holdTimers[id]?()
        holdTimers[id] = nil
        holdDurations[id] = trigger.revealDuration
        if case let .forTime(seconds) = trigger.revealDuration {
            if pause != nil {
                scheduleExpiry(id, seconds: seconds)
            } else {
                holdTimers[id] = clock.after(seconds) { [weak self] in self?.holdTimeUp(id) }
            }
        }
    }

    func endHold(_ id: UUID) {
        if holds.remove(id) != nil { pause?.needsSnapshot = true }
        holdTimers[id]?()
        holdTimers[id] = nil
        holdDurations[id] = nil
        pause?.deadlines[id] = nil
        pause?.contributions[id] = nil
    }

    func holdTimeUp(_ id: UUID) {
        guard holds.contains(id) else { return }
        expireHold(id)
        reconcileHolds()
        onChange?()
    }

    func expireHold(_ id: UUID) {
        endHold(id)
        if active.contains(id) {
            expiredHolds.insert(id)
        }
        note(.holdEnded, trigger: id)
    }

    /// Brings the holds in line with an edited list: what no longer applies is let go, and a trigger already
    /// acting that now shows something starts to.
    func refreshHolds() {
        let byID = Dictionary(triggers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for id in holds {
            guard let trigger = byID[id], trigger.isEnabled, trigger.holdsItems else {
                endHold(id)
                continue
            }
            if trigger.revealDuration == .untilClears, !active.contains(id) {
                endHold(id)
            } else if holdDurations[id] != trigger.revealDuration {
                // An edited reveal time takes over from the time the hold was started with.
                timeHold(trigger)
            }
        }
        for id in active where !holds.contains(id) && !expiredHolds.contains(id) {
            if let trigger = byID[id], trigger.isEnabled { beginHold(trigger) }
        }
    }

    func cancelPending(_ id: UUID) {
        pending[id]?.cancel()
        pending[id] = nil
    }
}

extension TriggerEngine {
    public func status(of trigger: Trigger) -> TriggerStatus {
        guard trigger.isEnabled else { return .disabled }
        // A trigger that is still acting says so first, even with its permission gone, until it stops.
        if active.contains(trigger.id) {
            let yielded = (profile?.owner == trigger.id && profile?.overridden == true)
                || (conditionWinner?.owner == trigger.id && conditionWasOverridden)
            return yielded ? .yieldedToYou : .active
        }
        if holds.contains(trigger.id) { return .holding }
        for permission in trigger.requiredPermissions.sorted(by: { $0.rawValue < $1.rawValue })
            where !environment.permission(permission).isGranted {
            return .needsPermission(permission, environment.permission(permission))
        }
        let cooling = cooldownRemaining(trigger) > 0
        if let wanted = pending[trigger.id]?.wantsActive, wanted { return cooling ? .coolingDown : .starting }
        switch trigger.condition.evaluate(in: currentReading) {
        case .yes: return cooling ? .coolingDown : .starting
        case .no: return .notMet
        case .unknown:
            let failed = trigger.condition.scripts.contains { environment.scripts[$0.readingKey] == .failed }
            return failed ? .scriptFailed : .unknown
        }
    }
}
