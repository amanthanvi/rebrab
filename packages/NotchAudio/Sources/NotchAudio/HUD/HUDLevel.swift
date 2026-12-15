//
//  HUDLevel.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation

/// A part's level, as the HUD shows it.
struct HUDLevel: Sendable, Equatable {
    /// 0 to 1.
    var value: Float
    var isMuted = false
}

/// What a write did.
enum HUDWriteResult: Sendable, Equatable {
    case applied(HUDLevel)
    /// Some of it applied (an unmute whose level write failed). Nothing is undone; the HUD shows this.
    case partial(HUDLevel)
    case failed
    /// The claim before a Set was refused (cancelled, admission or the clock gone): nothing more was
    /// set. The level is what an earlier Set of the step applied (an unmute), or nil if none ran.
    case cancelled(HUDLevel?)
}

/// One fresh read of a route: its level and whether the key can apply, from a single sample.
struct HUDSample: Sendable, Equatable {
    var level: HUDLevel
    var canApply: Bool
}

/// What one press applies to, resolved once at its first step: an output device, or the built-in
/// display. Every later read and write in the press uses it, or the press stops (S10 plan §3).
struct HUDRoute: Hashable, Sendable {
    var part: HUDPart
    /// The output device's ID, or the display's.
    var id: UInt32
    /// The output's selected data source, where the device exposes one (internal speakers against
    /// headphones on the same device): a change is another route.
    var dataSource: UInt32?
}

/// One part's level, read and written on the writer's queue (S10 plan §3, §6).
protocol HUDLevelControl: Sendable {
    /// What a press's keys apply to now, or nil when nothing can be.
    func resolve(on display: CGDirectDisplayID) -> HUDRoute?
    /// Whether `route` is still what keys apply to: the default output, or the target display.
    func isCurrent(_ route: HUDRoute, on display: CGDirectDisplayID) -> Bool
    /// One fresh read of the route, level and capability together, or nil when it can't be read.
    func sample(_ route: HUDRoute, for key: HUDKey) -> HUDSample?
    /// Applies one step (or a mute toggle) from `current` to the route. `claim` is called
    /// immediately before each Set; it holds the writer's lock only to decide, every Set runs outside
    /// any lock, and a refusal sets nothing more (council r3 #2).
    func apply(_ key: HUDKey, step: HUDStep, from current: HUDLevel, to route: HUDRoute, claim: () -> Bool) -> HUDWriteResult
}

enum HUDLevelMath {
    /// One step from `value` in `direction`, snapped to the step's boundaries and kept within 0 to 1,
    /// so a level between steps moves to the next boundary, as the system's keys do. The step-parity
    /// live check records the system's own rule (S10 plan §6, §13).
    static func stepped(_ value: Float, direction: Int, step: HUDStep) -> Float {
        let size = step.size
        let steps = (value / size).rounded(.toNearestOrAwayFromZero)
        let onBoundary = abs(steps * size - value) < size / 100
        let base = onBoundary ? steps : (direction > 0 ? (value / size).rounded(.down) : (value / size).rounded(.up))
        return min(1, max(0, (base + Float(direction)) * size))
    }
}
