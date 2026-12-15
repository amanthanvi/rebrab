//
//  TriggerEngine+Holds.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

enum TriggerHoldKey: Hashable, Comparable {
    case item(String)
    case section

    init(_ key: TriggerHoldDescriptor.Key) {
        switch key {
        case let .item(id): self = .item(id)
        case .hiddenSection: self = .section
        }
    }

    func descriptor(_ lifetime: TriggerHoldLifetime) -> TriggerHoldDescriptor {
        let key: TriggerHoldDescriptor.Key = switch self {
        case let .item(id): .item(id)
        case .section: .hiddenSection
        }
        let deadline: UInt64? = switch lifetime {
        case let .until(time): time
        case .indefinite: nil
        }
        return TriggerHoldDescriptor(key: key, expiresAtNanoseconds: deadline)
    }
}

enum TriggerHoldLifetime: Comparable {
    case until(UInt64)
    case indefinite
}

typealias TriggerHoldSet = [TriggerHoldKey: TriggerHoldLifetime]

/// A local identity for one desired set. The host may only intersect existing registrations with
/// this set. An increase in lifetime, like a new key, still requires a separate authorized hold.
struct EngineHoldSnapshot {
    let id = UUID()
    /// The only array to send. A failed selection has no wire value and cannot be acknowledged.
    let wire: TriggerHoldSnapshot?
    let desired: TriggerHoldSet
    /// Freshly true conditions that allow presentation, including for keys already retained.
    /// Apply only to an acknowledged snapshot and within each authorized registration's lifetime.
    let eligible: TriggerHoldSet

    init(wire: TriggerHoldSnapshot? = nil, eligible: TriggerHoldSet = [:]) {
        self.wire = wire
        var selected: TriggerHoldSet = [:]
        var fresh: TriggerHoldSet = [:]
        for hold in wire?.holds ?? [] {
            // Offer the exact canonical ID selected for the wire, with only its freshly earned lifetime.
            let key = TriggerHoldKey(hold.key)
            selected[key] = hold.expiresAtNanoseconds.map(TriggerHoldLifetime.until) ?? .indefinite
            fresh[key] = eligible[key]
        }
        desired = selected
        self.eligible = fresh
    }
}

extension TriggerPause {
    func updateSnapshot(candidatesChanged: Bool, eligible: TriggerHoldSet, now: UInt64) {
        // Re-ranking on a partial acknowledgment alone could displace a selected key before
        // we can offer its missing registration. Expiry of a priority registration does require a new ranking.
        let reselect = needsSnapshot || candidatesChanged || snapshot.wire == nil
        let wire = reselect ? selectHolds(at: now) : snapshot.wire
        let next = EngineHoldSnapshot(wire: wire, eligible: eligible)
        guard needsSnapshot || wire != snapshot.wire || next.eligible != snapshot.eligible else { return }
        snapshot = next
        needsSnapshot = false
        acknowledged = false
        pendingAdditions.removeAll()
        if !hasSample { synchronized = false }
    }

    private func selectHolds(at now: UInt64) -> TriggerHoldSnapshot? {
        do {
            let selection = try TriggerHoldSnapshot.select(
                contributions.values.flatMap { holds in holds.map { $0.key.descriptor($0.value) } },
                retaining: TriggerHoldSnapshot(retained.map { $0.key.descriptor($0.value) }),
                at: now
            )
            omitted = selection.omitted.map(TriggerHoldKey.init)
            return selection.snapshot
        } catch {
            omitted = Set(contributions.values.flatMap(\.keys)).sorted()
            return nil
        }
    }
}

extension TriggerEngine {
    /// An app's items changed. A synchronized engine needs the generation from when the list was requested.
    public func itemsDidChange(generation: UUID? = nil) {
        if let pause {
            guard pause.canSample, pause.generation == generation else { return }
            pause.hasItemList = true
            guard canAct else { return }
        }
        reconcileHolds()
        if pause != nil { onChange?() }
    }

    /// The caller verifies the connection, epoch and revision before returning this snapshot's ID.
    /// Replacing the mirror is silent, including on a paused or empty acknowledgment.
    @discardableResult
    func acknowledgeHolds(_ id: UUID, retained: TriggerHoldSet) -> Bool {
        guard let pause, pause.session != nil, pause.snapshot.id == id, pause.snapshot.wire != nil, !pause.acknowledged else { return false }
        refreshSnapshot()
        // Collecting app items can take us across a deadline. Recheck the old mirror at the
        // acknowledgment cutoff before a partial reply can erase its expired registrations.
        let now = clock.continuousNanoseconds()
        if let deadline = pause.retainedExpiry?.deadline, deadline <= now {
            refreshSnapshot(at: now)
        }
        guard pause.snapshot.id == id else {
            onChange?()
            return false
        }
        guard !pause.zen || retained.isEmpty else { return false }
        for (key, lifetime) in retained {
            guard let desired = pause.snapshot.desired[key], lifetime <= desired, lifetime > .until(now) else { return false }
        }
        replaceRetained(retained)
        pause.acknowledged = true
        if !pause.synchronized {
            pause.synchronized = true
            // Even a reading queued just before this acknowledgment is stale.
            pause.generation = UUID()
        }
        refreshSnapshot()
        onChange?()
        return true
    }

    func replaceRetained(_ retained: TriggerHoldSet) {
        pause?.retained = retained
        heldSection = retained[.section] != nil
        heldItems = Set(retained.keys.compactMap {
            if case let .item(item) = $0 { return item }
            return nil
        })
    }

    /// Only a successful result for a current addition counts as a retained registration.
    func confirmHold(_ key: TriggerHoldKey, snapshot: UUID) {
        guard let pause, canAct, pause.snapshot.id == snapshot, pause.pendingAdditions.remove(key) != nil,
              let lifetime = pause.snapshot.desired[key] else { return }
        if case let .until(deadline) = lifetime, deadline <= clock.continuousNanoseconds() {
            refreshSnapshot()
            onChange?()
            return
        }
        pause.retained[key] = lifetime
        replaceRetained(pause.retained)
    }

    /// While inhibited use only the last known keys, subtracting expired and retired rules.
    /// Unknown readings prune registrations without ending the logical condition.
    func refreshSnapshot() {
        refreshSnapshot(at: clock.continuousNanoseconds())
    }

    private func refreshSnapshot(at now: UInt64) {
        guard let pause else { return }
        for (id, deadline) in pause.deadlines where deadline <= now {
            expireHold(id)
        }
        // Registration priority ends at the host deadline even if an edit cancelled the
        // original rule timer. Check here too in case an acknowledgment beats the timer on wake.
        let live = pause.retained.filter { $0.value > .until(now) }
        var candidatesChanged = live.count != pause.retained.count
        if candidatesChanged { replaceRetained(live) }
        var nextExpiry: UInt64?
        if case let .until(deadline) = live.values.min() { nextExpiry = deadline }
        var eligible: TriggerHoldSet = [:]
        for rule in triggers where holds.contains(rule.id) {
            let lifetime = pause.deadlines[rule.id].map(TriggerHoldLifetime.until) ?? .indefinite
            let previous = pause.contributions[rule.id]
            let mayAdd = refreshContributions(rule, pause: pause, lifetime: lifetime, now: now)
            if previous != pause.contributions[rule.id] { candidatesChanged = true }
            for (key, contribution) in pause.contributions[rule.id] ?? [:] {
                if mayAdd { eligible[key] = max(eligible[key] ?? contribution, contribution) }
                if contribution < lifetime, case let .until(deadline) = contribution {
                    nextExpiry = min(nextExpiry ?? deadline, deadline)
                }
            }
        }
        scheduleRetainedExpiry(nextExpiry, pause: pause, now: now)
        pause.updateSnapshot(candidatesChanged: candidatesChanged, eligible: eligible, now: now)
        offerHolds()
    }

    private func refreshContributions(_ rule: Trigger, pause: TriggerPause, lifetime: TriggerHoldLifetime, now: UInt64) -> Bool {
        let id = rule.id
        let truth = canAct ? rule.condition.evaluate(in: environment, isActive: active.contains(id)) : nil
        if truth == .yes, active.contains(id) {
            pause.contributions[id] = Dictionary(uniqueKeysWithValues: holdKeys(rule).map { ($0, lifetime) })
            return true
        }
        if truth == .unknown {
            pause.contributions[id] = [:]
            if !active.contains(id) { endHold(id) }
            return false
        }
        // Once false, a rule can keep only the time already granted to each key. A later
        // renewal by another rule cannot extend this rule's share of the registration.
        var remaining = pause.contributions[id] ?? [:]
        let hadKeys = !remaining.isEmpty
        for (key, previous) in remaining {
            let limit = canAct ? pause.retained[key].map { min(previous, $0) } : previous
            remaining[key] = limit.flatMap { $0 > .until(now) ? $0 : nil }
        }
        pause.contributions[id] = remaining
        if remaining.isEmpty, !active.contains(id), hadKeys || canAct { endHold(id) }
        return false
    }

    /// A retained deadline can precede the rule's own timer and outlive the rule that set it.
    private func scheduleRetainedExpiry(_ deadline: UInt64?, pause: TriggerPause, now: UInt64) {
        guard pause.retainedExpiry?.deadline != deadline else { return }
        pause.retainedExpiry?.cancel()
        pause.retainedExpiry = nil
        guard let deadline else { return }
        let cancel = clock.after(Double(deadline - now) / 1e9) { [weak self] in
            guard let self, self.pause?.retainedExpiry?.deadline == deadline else { return }
            self.pause?.retainedExpiry = nil
            self.refreshSnapshot()
            self.onChange?()
        }
        pause.retainedExpiry = (deadline, cancel)
    }

    private func holdKeys(_ rule: Trigger) -> Set<TriggerHoldKey> {
        var keys = Set<TriggerHoldKey>()
        for action in rule.actions {
            switch action {
            case .showHiddenSection: keys.insert(.section)
            case let .showItems(targets): keys.formUnion(targets.map { .item($0.id) })
            case let .showApp(bundleID, _):
                if pause?.hasItemList == true { keys.formUnion(outputs.itemIDs(bundleID).map(TriggerHoldKey.item)) }
            case .switchProfile: break
            }
        }
        return keys
    }

    private func offerHolds() {
        guard let pause, canAct, pause.acknowledged else { return }
        let snapshot = pause.snapshot
        for key in snapshot.eligible.keys.sorted() {
            guard canAct, pause.snapshot.id == snapshot.id else { return }
            guard let lifetime = snapshot.eligible[key], snapshot.desired[key] == lifetime, pause.retained[key] != lifetime,
                  pause.pendingAdditions.insert(key).inserted else { continue }
            if case let .until(deadline) = lifetime, deadline <= clock.continuousNanoseconds() { continue }
            switch key {
            case let .item(id): outputs.holdItem(id)
            case .section: outputs.holdHiddenSection()
            }
        }
    }

    func scheduleExpiry(_ id: UUID, seconds: TimeInterval) {
        guard let pause else { return }
        let now = clock.continuousNanoseconds()
        let duration = UInt64(exactly: (seconds * 1e9).rounded(.down)) ?? 0
        let deadline = now + min(duration, UInt64.max - now)
        pause.deadlines[id] = deadline
        waitForExpiry(id, deadline: deadline, now: now)
    }

    private func waitForExpiry(_ id: UUID, deadline: UInt64, now: UInt64) {
        guard now < deadline else {
            expireHold(id)
            return
        }
        holdTimers[id] = clock.after(Double(deadline - now) / 1e9) { [weak self] in
            guard let self, self.pause?.deadlines[id] == deadline else { return }
            let current = self.clock.continuousNanoseconds()
            if current < deadline {
                self.waitForExpiry(id, deadline: deadline, now: current)
            } else {
                self.holdTimeUp(id)
            }
        }
    }
}
