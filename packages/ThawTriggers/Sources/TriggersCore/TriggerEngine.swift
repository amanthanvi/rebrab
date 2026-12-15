//
//  TriggerEngine.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

/// Decides when each trigger starts and stops, and carries out what it asks for. It never reads the
/// system: the environment is handed to it, and everything it does goes out through ``TriggerOutputs``.
///
/// - A condition has to keep holding for a moment before it acts, and keep failing for a moment before
///   it stops, so a flapping condition does nothing.
/// - A reading that can't be taken (unknown) changes nothing at first. If a trigger that is acting stays
///   unknown for a grace period, such as when Location is taken away, it stops.
/// - A profile you switch to yourself wins: while the condition that switched it holds, the trigger
///   doesn't switch again, and when it ends it doesn't restore the older profile over yours.
@MainActor
public final class TriggerEngine {
    public static let defaultDebounce: TimeInterval = 1
    public static let defaultUnknownGrace: TimeInterval = 15
    /// How long a profile switch this engine asked for may stay unconfirmed before it is forgotten. The host drops a
    /// trigger's waiting retry at the same window (TriggerProfileWindow, PRF-019).
    static let confirmationWindow: TimeInterval = TriggerProfileWindow.seconds
    /// A Wi-Fi condition has to stay unmet this long before it stops, so a Mac rejoining its network after
    /// wake doesn't end it and start it again.
    static let wifiStopDelay: TimeInterval = 10
    /// How soon after a stop that asked for the switch back the next start still tries again, as when Rebrab
    /// quit before it could. Later than this, the switch is taken to have been undone, or left on purpose.
    static let restoreRetryWindow: TimeInterval = 60

    public internal(set) var triggers: [Trigger] = []
    public internal(set) var environment: TriggerEnvironment
    public internal(set) var currentProfileID: UUID?
    /// Called after anything a status shows may have changed.
    public var onChange: (() -> Void)?
    /// Called when the profile switch to undo changes, to keep it for the next launch.
    public var onSessionChange: ((TriggerProfileSession?) -> Void)?

    let outputs: TriggerOutputs
    let clock: TriggerClock
    let pause: TriggerPause?
    let debounce: TimeInterval
    let unknownGrace: TimeInterval
    var active: Set<UUID> = []
    var evaluated: Set<UUID> = []
    var pending: [UUID: (wantsActive: Bool, isGrace: Bool, token: UUID?, cancel: @MainActor () -> Void)] = [:]
    var heldItems: Set<String> = []
    var heldSection = false
    /// Triggers whose items or hidden section are held now. For "until the condition clears" that is while the
    /// trigger acts; a fixed time and "forever" hold on after it stops.
    var holds: Set<UUID> = []
    var holdTimers: [UUID: @MainActor () -> Void] = [:]
    /// The reveal duration each hold was timed for, so an edit to it retimes the hold.
    var holdDurations: [UUID: RevealDuration] = [:]
    /// Triggers whose fixed reveal time ran out while they were still acting, so an edit doesn't hold again.
    var expiredHolds: Set<UUID> = []
    /// When each trigger last started, for its cooldown.
    var lastStart: [UUID: Date] = [:]
    /// The last few things that happened, newest first.
    public internal(set) var log = TriggerLog()
    var profile: TriggerProfileSession? {
        didSet {
            pause?.provisionalOwner = nil
            if pause == nil, profile != oldValue {
                onSessionChange?(profile)
            }
        }
    }

    /// Profile switches asked for and not yet confirmed, oldest first.
    /// How many profile switches have been asked for, so a stop can tell whether it asked for one.
    var profileRequests = 0
    struct ExpectedProfile {
        let request: TriggerProfileRequest
        let candidate: TriggerProfileSession?
        let cancel: @MainActor () -> Void
        var conditionEnded = false
    }

    var expected: ExpectedProfile?
    /// The last profile switch this engine asked for. Its reply or its tagged commit confirms it even after expected
    /// expired or a change you made cleared it, until it is settled or replaced (B-1).
    struct SentProfile {
        let request: TriggerProfileRequest
        let candidate: TriggerProfileSession?
        var state = ProfileRequestState.pending
        var conditionEnded = false
    }

    var lastSent: SentProfile?
    var conditionWinner: (owner: UUID, target: UUID)?
    var conditionWasOverridden = false
    /// True until the active profile is known, so a trigger that is already acting at start doesn't
    /// switch profile without knowing which one to switch back to.
    var awaitingProfileReport: Bool
    /// Confirmation belongs to the settings in force, even while a challenger is pending.
    /// Synchronized engines require a terminal result before a settings retry can earn it.
    var isCurrentSessionConfirmed = false
    var savedSession: TriggerProfileSession?
    /// A session taken up at the first profile report, kept while its trigger may still start.
    var isHoldingAdoptedSession = false
    var adoptionTimer: (@MainActor () -> Void)?

    public init(
        outputs: TriggerOutputs,
        clock: TriggerClock = .live,
        debounce: TimeInterval = TriggerEngine.defaultDebounce,
        unknownGrace: TimeInterval = TriggerEngine.defaultUnknownGrace,
        environment: TriggerEnvironment = TriggerEnvironment(),
        awaitingProfileReport: Bool = false,
        savedSession: TriggerProfileSession? = nil,
        requiresPauseSync: Bool = false
    ) {
        self.outputs = outputs
        self.clock = clock
        self.debounce = debounce
        self.unknownGrace = unknownGrace
        pause = requiresPauseSync ? TriggerPause() : nil
        self.environment = requiresPauseSync ? TriggerEnvironment() : environment
        self.awaitingProfileReport = requiresPauseSync || awaitingProfileReport
        self.savedSession = requiresPauseSync ? nil : savedSession
    }

    public func isActive(_ id: UUID) -> Bool {
        active.contains(id)
    }

    public func setTriggers(_ triggers: [Trigger]) {
        retireChanges(to: triggers)
        self.triggers = triggers
        let ids = Set(triggers.map(\.id))
        for id in pending.keys where !ids.contains(id) {
            pending[id]?.cancel()
            pending[id] = nil
        }
        active.formIntersection(ids)
        evaluated.formIntersection(ids)
        lastStart = lastStart.filter { ids.contains($0.key) }
        expiredHolds.formIntersection(ids)
        if pause == nil { refreshHolds() }
        evaluate()
    }

    public func update(_ environment: TriggerEnvironment) {
        guard pause == nil else { return }
        self.environment = environment
        evaluate()
    }

    /// Lets go of everything held. A profile a trigger switched to is switched back when it asked to be,
    /// unless `restoreProfile` is false, as when Rebrab isn't running to switch it.
    ///
    /// Returns whether it asked Rebrab to switch a profile back.
    @discardableResult
    public func stop(restoreProfile: Bool = true) -> Bool {
        let requestsBefore = profileRequests
        pending.values.forEach { $0.cancel() }
        pending.removeAll()
        adoptionTimer?()
        adoptionTimer = nil
        isHoldingAdoptedSession = false
        active.removeAll()
        evaluated.removeAll()
        holdTimers.values.forEach { $0() }
        holdTimers.removeAll()
        holds.removeAll()
        holdDurations.removeAll()
        expiredHolds.removeAll()
        if let pause {
            pause.contributions.removeAll()
            pause.deadlines.removeAll()
            pause.retired.removeAll()
            // Orderly restoration requires separate host admission before the session ends.
            resetSession(nil, zen: false)
        } else {
            reconcileHolds()
        }
        // Only a session Rebrab confirmed (a matching reply, or its profile already in force) is switched back
        // from; after a disconnect re-arms awaitingProfileReport, restoreProfileOnStop also needs that confirmation.
        if restoreProfile {
            restoreProfileOnStop()
        }
        // Every trigger stopped, so the winning condition ended: the next start requests its profile afresh.
        conditionWinner = nil
        conditionWasOverridden = false
        expected?.cancel()
        expected = nil
        return profileRequests > requestsBefore
    }
}

extension TriggerEngine {
    // MARK: Evaluation

    func evaluate() {
        guard canAct else {
            refreshSnapshot()
            onChange?()
            return
        }
        for trigger in triggers {
            let wanted: Bool?
            if !trigger.isEnabled {
                wanted = false
            } else {
                switch trigger.condition.evaluate(in: environment, isActive: active.contains(trigger.id)) {
                case .yes: wanted = true
                case .no: wanted = false
                case .unknown: wanted = nil
                }
            }
            guard let wanted else {
                waitOutUnknown(trigger)
                continue
            }
            if pause?.waitsForClear(trigger.id, wanted: wanted) == true { continue }
            if wanted == active.contains(trigger.id) {
                cancelPending(trigger.id)
                evaluated.insert(trigger.id)
            } else if pending[trigger.id]?.wantsActive != wanted || pending[trigger.id]?.isGrace == true {
                schedule(trigger, wantsActive: wanted)
            }
        }
        reconcile()
    }

    /// A reading that can't be taken changes nothing, except that a trigger that is acting gives up after a
    /// grace period when it is because a permission was taken away or its script keeps failing.
    private func waitOutUnknown(_ trigger: Trigger) {
        if pause != nil {
            cancelPending(trigger.id)
            return
        }
        guard active.contains(trigger.id), let grace = graceForUnknown(trigger) else {
            if pending[trigger.id]?.isGrace == true || !active.contains(trigger.id) {
                cancelPending(trigger.id)
            }
            return
        }
        if pending[trigger.id] == nil {
            schedule(trigger, wantsActive: false, wait: grace)
        }
    }

    /// How long a trigger may stay unreadable before it stops, or nil when it never does: a Mac that is
    /// merely between networks, or a display list not read yet, says nothing about the condition ending.
    private func graceForUnknown(_ trigger: Trigger) -> TimeInterval? {
        if trigger.requiredPermissions.contains(where: { !environment.permission($0).isGranted }) {
            return unknownGrace
        }
        // Two failed runs in a row, however slowly the script is run.
        let failing = trigger.condition.scripts.filter { environment.scripts[$0.readingKey] == .failed }
        guard !failing.isEmpty else { return nil }
        return max(unknownGrace, failing.map { $0.clampedInterval + $0.clampedTimeout }.max() ?? 0)
    }

    private func schedule(_ trigger: Trigger, wantsActive: Bool, wait explicit: TimeInterval? = nil) {
        cancelPending(trigger.id)
        let wait: TimeInterval
        if !trigger.isEnabled {
            wait = 0
        } else if let explicit {
            wait = explicit
        } else if wantsActive {
            let base = evaluated.contains(trigger.id) ? max(trigger.delaySeconds, debounce) : trigger.delaySeconds
            wait = max(base, cooldownRemaining(trigger))
        } else {
            wait = trigger.condition.usesWiFi ? max(debounce, Self.wifiStopDelay) : debounce
        }
        evaluated.insert(trigger.id)
        if wait <= 0 {
            commit(trigger.id, wantsActive: wantsActive)
            return
        }
        let id = trigger.id
        let token = pause.map { _ in UUID() }
        let cancel = clock.after(wait) { [weak self] in
            guard let self, self.canAct, self.pending[id]?.token == token else { return }
            self.settle(id, wantsActive: wantsActive)
        }
        pending[id] = (wantsActive, explicit != nil, token, cancel)
    }

    /// A trigger's timer ran out: it starts only if the condition still holds, and stops unless it holds again.
    private func settle(_ id: UUID, wantsActive: Bool) {
        pending[id] = nil
        guard let trigger = triggers.first(where: { $0.id == id }) else { return }
        let still: Truth = trigger.isEnabled
            ? trigger.condition.evaluate(in: environment, isActive: active.contains(id))
            : .no
        guard wantsActive ? still == .yes : still != .yes else {
            // A start that didn't happen may be all a switch taken up after a restart was waiting on.
            reconcile()
            return
        }
        commit(id, wantsActive: wantsActive)
        reconcile()
    }

    private func commit(_ id: UUID, wantsActive: Bool) {
        let trigger = triggers.first { $0.id == id }
        if wantsActive {
            active.insert(id)
            lastStart[id] = clock.now()
            expiredHolds.remove(id)
            if let trigger { beginHold(trigger) }
            note(.started, trigger: id)
        } else {
            let wasActive = active.remove(id) != nil
            expiredHolds.remove(id)
            if let trigger, trigger.revealDuration == .untilClears || !trigger.isEnabled {
                endHold(id)
            }
            if wasActive {
                if let pause {
                    if lastSent?.candidate?.owner == id { lastSent?.conditionEnded = true }
                    if pause.provisionalOwner?.candidate?.owner == id { pause.provisionalOwner?.conditionEnded = true }
                }
                note(.stopped, trigger: id)
            }
        }
    }

    func reconcile() {
        reconcileHolds()
        reconcileProfile()
        onChange?()
    }
}

extension TriggerEngine {
    // MARK: Holds

    func reconcileHolds() {
        if pause != nil {
            refreshSnapshot()
        } else {
            reconcileDirectHolds()
        }
    }

    private func reconcileDirectHolds() {
        var items = Set<String>()
        var section = false
        for trigger in triggers where holds.contains(trigger.id) {
            for action in trigger.actions {
                switch action {
                case .showHiddenSection: section = true
                case let .showApp(bundleID, _): items.formUnion(outputs.itemIDs(bundleID))
                case let .showItems(targets): items.formUnion(targets.map(\.id))
                case .switchProfile: break
                }
            }
        }
        let added = items.subtracting(heldItems)
        let removed = heldItems.subtracting(items)
        heldItems = items
        // One hold per item across all active triggers; never write a saved section assignment.
        for id in added.sorted() { outputs.holdItem(id) }
        for id in removed.sorted() { outputs.releaseItem(id) }
        if section != heldSection {
            heldSection = section
            if section {
                outputs.holdHiddenSection()
            } else {
                outputs.releaseHiddenSection()
            }
        }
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
        switch trigger.condition.evaluate(in: environment) {
        case .yes: return cooling ? .coolingDown : .starting
        case .no: return .notMet
        case .unknown:
            let failed = trigger.condition.scripts.contains { environment.scripts[$0.readingKey] == .failed }
            return failed ? .scriptFailed : .unknown
        }
    }
}
