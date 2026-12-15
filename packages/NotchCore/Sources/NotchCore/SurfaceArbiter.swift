//
//  SurfaceArbiter.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Everything the arbiter decides from. It reads no global state: the clock, "Quiet
/// the notch" and the user's module order all arrive here.
public struct ArbitrationInputs: Sendable {
    public var now: Date
    /// "Quiet the notch": only critical activities are placed.
    public var isQuiet: Bool
    /// The user's module order, first wins. Modules not listed rank after every listed one.
    public var moduleOrder: [ModuleID]
    /// The modules that may publish a HUD (S10): the HUDs module only.
    public var hudModules: Set<ModuleID>

    public init(now: Date, isQuiet: Bool = false, moduleOrder: [ModuleID] = [], hudModules: Set<ModuleID> = ["huds"]) {
        self.now = now
        self.isQuiet = isQuiet
        self.moduleOrder = moduleOrder
        self.hudModules = hudModules
    }
}

/// Where an activity was placed.
public struct Placement: Hashable, Codable, Sendable {
    public var activity: ActivityID
    public var surface: String
    public var lane: ActivityLane

    public init(activity: ActivityID, surface: String, lane: ActivityLane) {
        self.activity = activity
        self.surface = surface
        self.lane = lane
    }
}

/// Why an activity was not placed.
public enum UnplacedReason: String, Codable, Sendable {
    case expired
    case quieted
    case noSurface
    case laneFull
    case excluded
    /// A HUD from a module that may not publish one.
    case notPermitted
}

/// The arbiter's answer: placements in rank order, and the rest with a reason.
public struct Arbitration: Hashable, Codable, Sendable {
    public var placements: [Placement]
    public var unplaced: [ActivityID: UnplacedReason]

    public init(placements: [Placement] = [], unplaced: [ActivityID: UnplacedReason] = [:]) {
        self.placements = placements
        self.unplaced = unplaced
    }

    public static let empty = Arbitration()

    /// The activities placed in one lane of one Surface, in rank order.
    public func activities(in lane: ActivityLane, on surface: String) -> [ActivityID] {
        placements.filter { $0.surface == surface && $0.lane == lane }.map(\.activity)
    }
}

/// Places live activities on Surfaces, deterministically: the same inputs always give
/// the same answer, whatever order the activities arrive in.
public enum SurfaceArbiter {
    public static func arbitrate(
        _ activities: [Activity],
        on surfaces: [SurfaceSlots],
        inputs: ArbitrationInputs
    ) -> Arbitration {
        var occupancy = Occupancy(surfaces: surfaces.sorted { $0.id < $1.id })
        var result = Arbitration()
        // HUDs first, newest first, each only on its own Surface: a HUD whose key was taken
        // always wins that Surface's overlay slot, and a newer one replaces an older one there.
        for hud in activities.filter(\.isHUD).sorted(by: newestFirst) {
            if let expiresAt = hud.expiresAt, expiresAt <= inputs.now {
                result.unplaced[hud.id] = .expired
            } else if !inputs.hudModules.contains(hud.id.module) {
                result.unplaced[hud.id] = .notPermitted
            } else {
                switch occupancy.placeHUD(hud) {
                case let .success(placement): result.placements.append(placement)
                case let .failure(reason): result.unplaced[hud.id] = reason.reason
                }
            }
        }
        for activity in rank(activities.filter { !$0.isHUD }, inputs: inputs) {
            if let expiresAt = activity.expiresAt, expiresAt <= inputs.now {
                result.unplaced[activity.id] = .expired
            } else if inputs.isQuiet, activity.interruption != .critical {
                result.unplaced[activity.id] = .quieted
            } else {
                switch occupancy.place(activity) {
                case let .success(placement): result.placements.append(placement)
                case let .failure(reason): result.unplaced[activity.id] = reason.reason
                }
            }
        }
        return result
    }

    private static func newestFirst(_ lhs: Activity, _ rhs: Activity) -> Bool {
        lhs.createdAt != rhs.createdAt ? lhs.createdAt > rhs.createdAt : lhs.id < rhs.id
    }

    /// The order activities are considered in: the user's module order, then priority,
    /// then interruption level, then age (older first), then identity.
    public static func rank(_ activities: [Activity], inputs: ArbitrationInputs) -> [Activity] {
        var moduleRank: [ModuleID: Int] = [:]
        for (index, module) in inputs.moduleOrder.enumerated() where moduleRank[module] == nil {
            moduleRank[module] = index
        }
        return activities.sorted { lhs, rhs in
            let lhsRank = moduleRank[lhs.id.module] ?? Int.max
            let rhsRank = moduleRank[rhs.id.module] ?? Int.max
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            if lhs.interruption != rhs.interruption { return lhs.interruption > rhs.interruption }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhs.id < rhs.id
        }
    }
}

/// What the arbiter has placed so far, and which lanes and Surfaces exclusive activities closed.
private struct Occupancy {
    struct Refusal: Error {
        var reason: UnplacedReason
    }

    let surfaces: [SurfaceSlots]
    private var used: [String: [ActivityLane: Int]] = [:]
    private var closedSurfaces = Set<String>()
    private var closedLanes: [String: Set<ActivityLane>] = [:]

    init(surfaces: [SurfaceSlots]) {
        self.surfaces = surfaces
    }

    /// Tries each Surface in ID order and, on each, the activity's lanes best first.
    mutating func place(_ activity: Activity) -> Result<Placement, Refusal> {
        let lanes = activity.lanes.isEmpty ? [.trailing] : activity.lanes
        let candidates = surfaces.filter { surface in lanes.contains { surface.capacity(for: $0) > 0 } }
        guard !candidates.isEmpty else { return .failure(Refusal(reason: .noSurface)) }
        var excluded = false
        for surface in candidates {
            let surfaceUse = used[surface.id, default: [:]]
            if closedSurfaces.contains(surface.id)
                || activity.coexistence == .exclusiveSurface && surfaceUse.values.contains(where: { $0 > 0 })
            {
                excluded = true
                continue
            }
            for lane in lanes {
                let count = surfaceUse[lane, default: 0]
                if closedLanes[surface.id, default: []].contains(lane) || activity.coexistence == .exclusiveLane && count > 0 {
                    excluded = true
                    continue
                }
                guard count < surface.capacity(for: lane) else { continue }
                claim(lane, on: surface.id, count: count, coexistence: activity.coexistence)
                return .success(Placement(activity: activity.id, surface: surface.id, lane: lane))
            }
        }
        return .failure(Refusal(reason: excluded ? .excluded : .laneFull))
    }

    /// A HUD goes only to its own Surface's overlay lane, ahead of everything but a newer HUD.
    mutating func placeHUD(_ hud: Activity) -> Result<Placement, Refusal> {
        guard let surface = surfaces.first(where: { $0.id == hud.hudSurface }), surface.capacity(for: .overlay) > 0 else {
            return .failure(Refusal(reason: .noSurface))
        }
        let count = used[surface.id, default: [:]][.overlay, default: 0]
        guard count < surface.capacity(for: .overlay) else { return .failure(Refusal(reason: .laneFull)) }
        claim(.overlay, on: surface.id, count: count, coexistence: .cooperative)
        return .success(Placement(activity: hud.id, surface: surface.id, lane: .overlay))
    }

    private mutating func claim(_ lane: ActivityLane, on surface: String, count: Int, coexistence: ActivityCoexistence) {
        used[surface, default: [:]][lane] = count + 1
        switch coexistence {
        case .cooperative: break
        case .exclusiveLane: closedLanes[surface, default: []].insert(lane)
        case .exclusiveSurface: closedSurfaces.insert(surface)
        }
    }
}
