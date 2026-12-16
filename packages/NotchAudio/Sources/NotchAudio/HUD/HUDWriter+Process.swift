//
//  HUDWriter+Process.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation

extension HUDWriter {
    // MARK: One request

    func process(_ request: HUDWriteRequest) {
        let press = request.press
        guard !isAbandoned(press), !inputInterrupted() else { return }
        let deadline = request.eventTime + HUDLiveness.window
        let control = lock.withLock { controls[press.key.part] }
        // A request older than the window when the writer reaches it applies nothing late. A first
        // step that expires, or has no control, abandons its press: the rest passes, and the part
        // stays on; the loss is one press.
        guard host.now() < deadline, let control else {
            if request.isFirst { abandon(passing: press) }
            return
        }
        guard let target = target(for: request, deadline: deadline) else { return }
        guard let route = route(for: request, control: control, target: target) else { return }
        guard let sampled = control.sample(route, for: press.key), sampled.canApply else {
            stop(request, level: request.lastKnown, target: target, effect: failureEffect(request, control, route, target))
            return
        }
        guard !inputInterrupted() else { return }
        host.noteLevel(press.key.part, sampled.level)
        let presentation = HUDPresentation(
            request: request.id,
            part: press.key.part,
            level: Self.expected(after: press.key, step: request.step, from: sampled.level),
            surface: target.surface,
            generation: target.generation
        )
        guard placed(presentation, request: request, sampled: sampled.level, target: target, deadline: deadline) else { return }
        // The last check: one fresh sample of level, mute and capability, then the device and its data
        // source. The step comes from this sample, never the earlier one; each Set is claimed under the
        // writer's lock, against abandonment, the snapshot and the clock, immediately before it runs.
        guard let current = control.sample(route, for: press.key), current.canApply else {
            stop(request, level: sampled.level, target: target, effect: failureEffect(request, control, route, target))
            return
        }
        guard control.isCurrent(route, on: target.display) else {
            stop(request, level: current.level, target: target, effect: .suspend)
            return
        }
        write(request, control: control, route: route, from: current.level, target: target, deadline: deadline)
    }

    func isAbandoned(_ press: HUDPressID) -> Bool {
        lock.withLock { abandoned.contains(press) }
    }

    /// The presenter must reject a pending request even if Secure Input has already ended.
    func inputInterrupted() -> Bool {
        if lock.withLock({ interrupted }) { return true }
        guard host.secureInput() else { return false }
        host.onSecureInput()
        return true
    }

    /// Whether a Set may run now: Secure Input off, the press not abandoned, the snapshot still admitting its exact
    /// target with its part on and not failed, and the clock inside its deadline. Decided under the
    /// writer's lock, so an abandonment after this can't stop a Set already claimed, and one before
    /// it always does (council r3 #2).
    func claim(_ request: HUDWriteRequest, target: HUDTarget, deadline: ContinuousClock.Instant) -> Bool {
        let allowed: Bool? = lock.withLock {
            guard !host.secureInput() else { return nil }
            return !abandoned.contains(request.press) && host.mayCommit(target, request.press.key.part) && host.now() < deadline
        }
        // Never call back into the tap under the writer's lock.
        guard let allowed else { host.onSecureInput(); return false }
        return allowed
    }

    /// What a failed read or write does to its part: nothing if the press was cancelled, suspended if
    /// its route went away (the lid closing, the output changing), and failed only otherwise.
    func failureEffect(_ request: HUDWriteRequest, _ control: any HUDLevelControl, _ route: HUDRoute, _ target: HUDTarget) -> HUDPartEffect {
        guard !isAbandoned(request.press), host.mayCommit(target, request.press.key.part) else { return .none }
        return control.isCurrent(route, on: target.display) ? .fail : .suspend
    }

    /// The press's route: resolved once at its first step, and still current for every later one.
    private func route(for request: HUDWriteRequest, control: any HUDLevelControl, target: HUDTarget) -> HUDRoute? {
        let press = request.press
        if !request.isFirst {
            // A later step with no stored route abandons the press; it never switches the part off.
            guard let route = lock.withLock({ routes[press] }) else {
                abandon(passing: press)
                return nil
            }
            guard control.isCurrent(route, on: target.display) else {
                // The output or display changed under the press: nothing more applies.
                stop(request, level: request.lastKnown, target: target, effect: .suspend)
                return nil
            }
            return route
        }
        guard let route = control.resolve(on: target.display) else {
            stop(request, level: request.lastKnown, target: target, effect: .suspend)
            return nil
        }
        lock.withLock { routes[press] = route }
        return route
    }

    /// The HUD must be placed for this request, on its Surface and under its generation, before
    /// anything changes, and in time to commit.
    private func placed(_ presentation: HUDPresentation, request: HUDWriteRequest, sampled: HUDLevel, target: HUDTarget, deadline: ContinuousClock.Instant) -> Bool {
        switch host.present(presentation, deadline) {
        case .noAnswer:
            // Nothing showed and nothing applies: a stall right after a take. The press passes from
            // here, so it can't resume once the main actor is back (council r3 #6).
            abandon(passing: request.press)
            return false
        case .late:
            stop(request, level: sampled, target: target, effect: .none)
            return false
        case .unplaced:
            abandon(passing: request.press)
            return false
        case let .placed(id, surface, generation):
            guard id == presentation.request, surface == presentation.surface, generation == presentation.generation else {
                stop(request, level: sampled, target: target, effect: .none)
                return false
            }
            return true
        }
    }

    private func write(_ request: HUDWriteRequest, control: any HUDLevelControl, route: HUDRoute, from current: HUDLevel, target: HUDTarget, deadline: ContinuousClock.Instant) {
        let press = request.press
        let result = control.apply(press.key, step: request.step, from: current, to: route) {
            self.claim(request, target: target, deadline: deadline)
        }
        guard !inputInterrupted() else { return }
        switch result {
        case let .applied(level):
            host.noteLevel(press.key.part, level)
            host.show(HUDPresentation(request: request.id, part: press.key.part, level: level, surface: target.surface, generation: target.generation))
        case let .partial(level):
            // Not undone: the HUD shows what was applied, and the part goes unavailable.
            host.noteLevel(press.key.part, level)
            stop(request, level: level, target: target, effect: .fail)
        case .failed:
            stop(request, level: current, target: target, effect: failureEffect(request, control, route, target))
        case let .cancelled(applied?):
            // An unmute ran before the claim for the level was refused: it stands, and the HUD says so.
            host.noteLevel(press.key.part, applied)
            host.show(HUDPresentation(request: request.id, part: press.key.part, level: applied, surface: target.surface, generation: target.generation))
            abandon(passing: press)
        case .cancelled(nil):
            stop(request, level: current, target: target, effect: .none)
        }
    }

    /// The display and Surface this request applies to, re-reading the active display before a
    /// press's first step. Nil when nothing may apply.
    private func target(for request: HUDWriteRequest, deadline: ContinuousClock.Instant) -> HUDTarget? {
        let press = request.press
        let taken = HUDTarget(display: request.display, surface: request.surface, generation: request.generation)
        if !request.isFirst {
            return lock.withLock { retargeted[press] } ?? taken
        }
        let active = host.activeDisplay()
        if active == request.display {
            return taken
        }
        // The active bar moved with no signal. Another display that passes admission takes the HUD,
        // the press's one deliberate retarget; otherwise nothing applies and later keys pass.
        if let active, let moved = host.retarget(active, deadline) {
            lock.withLock { retargeted[press] = moved }
            host.retargeted(press, moved)
            return moved
        }
        host.admissionStale()
        abandon(passing: press)
        return nil
    }

    /// The press passes from here, silently, and is forgotten once nothing of it is queued.
    func abandon(passing press: HUDPressID) {
        abandon(press)
        host.passRest(press)
    }

    /// The press stops: it passes from here, its own HUD says "couldn't change" with `level` if one
    /// is known (an indeterminate bar if not), and the part leaves the snapshot as `effect` says.
    func stop(_ request: HUDWriteRequest, level: HUDLevel?, target: HUDTarget, effect: HUDPartEffect, silently: Bool = false) {
        guard !inputInterrupted() else { return }
        abandon(passing: request.press)
        let part = request.press.key.part
        if effect != .none { host.partStopped(part, effect) }
        guard !silently else { return }
        host.showFailure(HUDPresentation(request: request.id, part: part, level: level, failed: true, surface: target.surface, generation: target.generation))
    }
}
