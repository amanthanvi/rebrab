//
//  ActivityStore.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The live set of activities. Every change reruns the arbiter, so `arbitration` always
/// matches the set. The owner schedules one timer for `nextExpiry` instead of polling.
public struct ActivityStore: Sendable {
    public private(set) var activities: [ActivityID: Activity] = [:]
    /// Modules whose activities are kept but not placed, such as one being stopped.
    public private(set) var suspendedModules: Set<ModuleID> = []
    public private(set) var arbitration = Arbitration.empty
    /// Banners a HUD has pushed out of their Surface's overlay slot, with when that happened and
    /// where. Their time is paused: they don't expire while displaced, and their expiry moves on
    /// by the time they spent displaced once the HUD goes (S10).
    public private(set) var displaced: [ActivityID: Displacement] = [:]

    public struct Displacement: Hashable, Sendable {
        public var since: Date
        public var surface: String
    }

    public private(set) var surfaces: [SurfaceSlots]

    public init(surfaces: [SurfaceSlots] = []) {
        self.surfaces = surfaces
    }

    /// Replaces the Surfaces, as when the left ear gains or loses room or a display changes.
    public mutating func setSurfaces(_ surfaces: [SurfaceSlots], inputs: ArbitrationInputs) {
        guard surfaces != self.surfaces else { return }
        self.surfaces = surfaces
        rearbitrate(inputs: inputs)
    }

    /// Adds or replaces an activity.
    public mutating func upsert(_ activity: Activity, inputs: ArbitrationInputs) {
        activities[activity.id] = activity
        // A displaced banner published again starts its new time now; the pause counts from here.
        displaced[activity.id]?.since = inputs.now
        rearbitrate(inputs: inputs)
    }

    /// Ends one activity. Ending one that isn't live changes nothing.
    public mutating func end(_ id: ActivityID, inputs: ArbitrationInputs) {
        guard activities.removeValue(forKey: id) != nil else { return }
        displaced[id] = nil
        rearbitrate(inputs: inputs)
    }

    /// Ends every activity of a module, as when it stops.
    public mutating func endAll(of module: ModuleID, inputs: ArbitrationInputs) {
        let before = activities.count
        activities = activities.filter { $0.key.module != module }
        displaced = displaced.filter { $0.key.module != module }
        suspendedModules.remove(module)
        guard activities.count != before else { return }
        rearbitrate(inputs: inputs)
    }

    /// Removes activities whose expiry has passed. A displaced banner's time is paused, so it stays.
    public mutating func expire(inputs: ArbitrationInputs) {
        activities = activities.filter { displaced[$0.key] != nil || ($0.value.expiresAt.map { $0 > inputs.now } ?? true) }
        rearbitrate(inputs: inputs)
    }

    public mutating func suspend(_ module: ModuleID, inputs: ArbitrationInputs) {
        guard suspendedModules.insert(module).inserted else { return }
        rearbitrate(inputs: inputs)
    }

    public mutating func resume(_ module: ModuleID, inputs: ArbitrationInputs) {
        guard suspendedModules.remove(module) != nil else { return }
        rearbitrate(inputs: inputs)
    }

    /// Reruns the arbiter, as when the inputs change on their own (Quiet, module order).
    public mutating func rearbitrate(inputs: ArbitrationInputs) {
        let previous = arbitration
        arbitration = arbitrate(inputs: inputs)
        // A banner a HUD pushed out pauses; one whose HUD has gone resumes, its expiry moved on by
        // the time it was out, and is placed again with that expiry.
        if resumeDisplaced(inputs: inputs) {
            arbitration = arbitrate(inputs: inputs)
        }
        pauseDisplaced(previous: previous, now: inputs.now)
    }

    private func arbitrate(inputs: ArbitrationInputs) -> Arbitration {
        let placeable = activities.values.filter { !suspendedModules.contains($0.id.module) }
        return SurfaceArbiter.arbitrate(placeable, on: surfaces, inputs: inputs)
    }

    private func hasHUD(on surface: String, in arbitration: Arbitration) -> Bool {
        arbitration.activities(in: .overlay, on: surface).contains { activities[$0]?.isHUD == true }
    }

    private mutating func pauseDisplaced(previous: Arbitration, now: Date) {
        for placement in previous.placements where placement.lane == .overlay && displaced[placement.activity] == nil {
            guard let activity = activities[placement.activity], !activity.isHUD, activity.expiresAt != nil,
                  arbitration.unplaced[placement.activity] != nil,
                  hasHUD(on: placement.surface, in: arbitration)
            else { continue }
            displaced[placement.activity] = Displacement(since: now, surface: placement.surface)
        }
    }

    /// Returns whether any banner resumed.
    private mutating func resumeDisplaced(inputs: ArbitrationInputs) -> Bool {
        var resumed = false
        for (id, displacement) in displaced where !hasHUD(on: displacement.surface, in: arbitration) {
            displaced[id] = nil
            if var activity = activities[id], let expiresAt = activity.expiresAt {
                activity.expiresAt = expiresAt.addingTimeInterval(max(0, inputs.now.timeIntervalSince(displacement.since)))
                activities[id] = activity
            }
            resumed = true
        }
        return resumed
    }

    /// The earliest expiry among live activities, for the owner's one timer. A displaced banner's
    /// time is paused, so it has none until it resumes.
    public var nextExpiry: Date? {
        activities.values.filter { displaced[$0.id] == nil }.compactMap(\.expiresAt).min()
    }

    /// Whether anything is placed in an ear or the pill, which keeps the Island drawn.
    public var hasCompactActivity: Bool {
        arbitration.placements.contains { $0.lane != .overlay }
    }

    /// Whether a banner is placed.
    public var hasBanner: Bool {
        arbitration.placements.contains { $0.lane == .overlay }
    }
}
