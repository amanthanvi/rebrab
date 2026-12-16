//
//  HUDLevelControls.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreAudio
import CoreGraphics
import Foundation
import NotchCoreUI

/// Volume through the HUD's own output system (S10 plan §3): `observe` replaces an earlier
/// observation, so the Audio output module's instance can't be shared. A press's route is the
/// default output at its first step; only the default output's ID is read after that, never the
/// device list.
struct HUDVolumeControl: HUDLevelControl {
    let system: any AudioOutputSystem
    var guide: HUDGuide?
    var feedbackOn: @Sendable () -> Bool = { true }

    func resolve(on _: CGDirectDisplayID) -> HUDRoute? {
        guard let id = system.defaultOutput() else { return nil }
        let route = HUDRoute(part: .volume, id: id, dataSource: system.dataSource(of: id))
        if let guide, guide.route != route { return nil }
        return route
    }

    func isCurrent(_ route: HUDRoute, on _: CGDirectDisplayID) -> Bool {
        (guide == nil || guide?.route == route) && route.part == .volume && system.defaultOutput() == route.id && system.dataSource(of: route.id) == route.dataSource
    }

    /// Level, mute and capability from one `volumeState` sample.
    func sample(_ route: HUDRoute, for key: HUDKey) -> HUDSample? {
        let state = system.volumeState(of: route.id)
        guard let level = state.level else { return nil }
        let canApply = key == .mute ? state.canSetMute : state.canSet && (!state.isMuted || state.canSetMute)
        return HUDSample(level: HUDLevel(value: level, isMuted: state.isMuted), canApply: canApply)
    }

    func apply(_ key: HUDKey, step: HUDStep, from current: HUDLevel, to route: HUDRoute, claim: () -> Bool) -> HUDWriteResult {
        if let guide {
            guard step == .plain, guide.route == route, !feedbackOn(), isCurrent(route, on: 0),
                  guide.allows(key, level: current, display: 0) else { return .cancelled(nil) }
        }
        guard let direction = key.direction else {
            guard claim() else { return .cancelled(nil) }
            return system.setMuted(!current.isMuted, of: route.id) ? .applied(HUDLevel(value: current.value, isMuted: !current.isMuted)) : .failed
        }
        var from = current
        var unmuted: HUDLevel?
        if current.isMuted {
            switch unmute(current, key: key, route: route, claim: claim) {
            case let .fresh(level):
                from = level
                unmuted = HUDLevel(value: current.value, isMuted: false)
            case let .stopped(result):
                return result
            }
        }
        guard claim() else { return .cancelled(unmuted) }
        let target = HUDLevelMath.stepped(from.value, direction: direction, step: step)
        guard system.setVolume(target, of: route.id) else { return unmuted.map { .partial($0) } ?? .failed }
        return .applied(HUDLevel(value: target, isMuted: false))
    }

    private enum Unmuted {
        /// Unmuted, and the level read again for the second Set.
        case fresh(HUDLevel)
        case stopped(HUDWriteResult)
    }

    /// Up and down unmute first, as the system's keys do. The level is read and the route checked again
    /// before the second Set; a cancellation between the two leaves the unmute standing.
    private func unmute(_ current: HUDLevel, key: HUDKey, route: HUDRoute, claim: () -> Bool) -> Unmuted {
        guard claim() else { return .stopped(.cancelled(nil)) }
        guard system.setMuted(false, of: route.id) else { return .stopped(.failed) }
        let unmuted = HUDLevel(value: current.value, isMuted: false)
        guard isCurrent(route, on: 0) else { return .stopped(.cancelled(unmuted)) }
        guard let fresh = sample(route, for: key), fresh.canApply else { return .stopped(.partial(unmuted)) }
        return .fresh(fresh.level)
    }
}

/// The built-in display's brightness, through DisplayServices (S10 plan §10). The first Set that
/// changes the level runs inside the call marker.
struct HUDBrightnessControl: HUDLevelControl {
    let brightness: DisplayBrightness
    let firstChange: HUDFirstChangeMarker
    /// Whether a display is the built-in one; the only display brightness is taken for.
    var isBuiltIn: @Sendable (CGDirectDisplayID) -> Bool = { CGDisplayIsBuiltin($0) != 0 }

    var guide: HUDGuide?

    func resolve(on display: CGDirectDisplayID) -> HUDRoute? {
        guard isBuiltIn(display), guide == nil || guide?.route.id == display else { return nil }
        return HUDRoute(part: .brightness, id: display)
    }

    func isCurrent(_ route: HUDRoute, on display: CGDirectDisplayID) -> Bool {
        route.part == .brightness && route.id == display && isBuiltIn(display)
    }

    func sample(_ route: HUDRoute, for key: HUDKey) -> HUDSample? {
        brightness.get(route.id).map { HUDSample(level: HUDLevel(value: $0), canApply: key.part == .brightness && isBuiltIn(route.id)) }
    }

    /// Inside the first changing Set's marker: the target verified, its level read again, then the
    /// claim, immediately before the Set (council r3 #3).
    func apply(_ key: HUDKey, step: HUDStep, from current: HUDLevel, to route: HUDRoute, claim: () -> Bool) -> HUDWriteResult {
        guard let direction = key.direction else { return .failed }
        let changes = HUDLevelMath.stepped(current.value, direction: direction, step: step) != current.value
        return firstChange.around(changes: changes) {
            guard isBuiltIn(route.id), let value = brightness.get(route.id) else { return (.failed, false) }
            if let guide {
                guard step == .plain, guide.route == route,
                      guide.allows(key, level: HUDLevel(value: value), display: route.id) else { return (.cancelled(nil), false) }
            }
            let target = HUDLevelMath.stepped(value, direction: direction, step: step)
            guard claim() else { return (.cancelled(nil), false) }
            guard brightness.set(route.id, target) else { return (.failed, true) }
            if guide != nil {
                guard let actual = brightness.get(route.id), (0 ... 1).contains(actual) else { return (.failed, true) }
                if abs(actual - target) > 0.015 { return (.partial(HUDLevel(value: actual)), true) }
            }
            return (.applied(HUDLevel(value: target)), true)
        }
    }
}

/// The call marker around the first brightness Set that changes the level (S10 plan §10). Only that
/// one call is marked, closed when it returns whether it wrote or not; later Sets aren't.
final class HUDFirstChangeMarker: @unchecked Sendable {
    private let marker: NotchCallMarker
    private let lock = NSLock()
    private var done = false

    init(marker: NotchCallMarker) {
        self.marker = marker
    }

    /// Runs `body`, inside the marker if it's the first that changes the level. `body` says whether
    /// it ran the Set; a first change cancelled before its Set leaves the next one to be marked.
    func around<T>(changes: Bool, _ body: () -> (result: T, setRan: Bool)) -> T {
        let marks = changes && lock.withLock {
            guard !done else { return false }
            done = true
            return true
        }
        guard marks else { return body().result }
        let (result, setRan) = marker.around(body)
        if !setRan { lock.withLock { done = false } }
        return result
    }
}
