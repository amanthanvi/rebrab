//
//  HUDSystemLevels.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import NotchCoreUI
import Observation

/// A media key left to macOS. The display and admission must still match after macOS applies it.
struct HUDSystemKey: Sendable {
    let key: HUDKey
    let plainDown: Bool
    let target: HUDTarget
    let time: ContinuousClock.Instant

    init?(_ event: HUDKeyEvent, snapshot: HUDSnapshot, secureInput: Bool) {
        let admission = snapshot.admission
        guard let key = event.key, Self.follows(key.part, in: snapshot),
              event.phase != .up, !(key == .mute && event.phase == .repeat),
              HUDStep.forFlags(event.flags) != nil, !secureInput, snapshot.permissionsGranted,
              admission.admits(at: event.time), let display = admission.display, let surface = admission.surface,
              key.part != .brightness || admission.displayIsBuiltIn
        else { return nil }
        self.key = key
        plainDown = event.phase == .down && HUDStep.forFlags(event.flags) == .plain
        target = HUDTarget(display: display, surface: surface, generation: admission.generation)
        time = event.time
    }

    private static func follows(_ part: HUDPart, in snapshot: HUDSnapshot) -> Bool {
        snapshot.observed.contains(part) || (part == .brightness && snapshot.guides[part] != nil && snapshot.brightnessReady)
    }

    func current(in snapshot: HUDSnapshot, now: ContinuousClock.Instant) -> Bool {
        let admission = snapshot.admission
        return Self.follows(key.part, in: snapshot) && snapshot.permissionsGranted &&
            admission.generation == target.generation && admission.surface == target.surface &&
            admission.display == target.display && admission.admits(at: now) && now - time < .milliseconds(350)
    }
}

/// Shows the actual level after a key that macOS handles. Reading runs off the main actor on
/// the HUD's own audio queue. At most one read and one follow-up are pending, even on repeat.
@MainActor
@Observable
final class HUDSystemLevels {
    private(set) var unavailable: Set<HUDPart> = []
    @ObservationIgnored private(set) var pending: HUDSystemKey?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var checkedBrightness = false
    @ObservationIgnored private var checkedKeyboard = false

    func cancel() {
        task?.cancel()
        task = nil
        pending = nil
        unavailable = []
    }

    func schedule(_ request: HUDSystemKey, owner: HUDController) {
        guard request.current(in: owner.store.snapshot, now: owner.now()) else { return }
        if request.key.part == .brightness { owner.calibration.cancelAudit() }
        pending = request
        guard task == nil else { return }
        task = Task { [weak self, weak owner] in
            // The tap sees the key before the system has acted. Never delay a key in its callback.
            try? await Task.sleep(for: .milliseconds(55))
            guard !Task.isCancelled, let self, let owner, let request = self.pending else { return }
            self.pending = nil
            await read(request, owner: owner)
            guard !Task.isCancelled else { return }
            task = nil
            if let pending { schedule(pending, owner: owner) }
        }
    }

    private func read(_ request: HUDSystemKey, owner: HUDController) async {
        guard canShow(request, owner: owner) else { return }
        let sample = reader(for: request, owner: owner)
        let store = owner.store, now = owner.now
        let reading = await withCheckedContinuation { continuation in
            owner.volumeSystem.queue.async {
                continuation.resume(returning: request.current(in: store.snapshot, now: now()) ? sample() : nil)
            }
        }
        guard !Task.isCancelled, canShow(request, owner: owner) else { return }
        if let pending, pending.key.part != request.key.part { return }
        let part = request.key.part
        guard let reading, (0 ... 1).contains(reading.level.value) else {
            owner.calibration.forget(part)
            unavailable.insert(part)
            return
        }
        let level = reading.level
        if let guide = owner.calibration.active[part] {
            guard guide.route == reading.route else { return }
            owner.store.update { $0.lastKnown[part] = level }
        } else if request.plainDown, part != .keyboard {
            owner.calibration.observe(request.key, reading: reading, at: request.time)
            if part == .volume { owner.calibration.updateFeedback(owner.feedbackOn()) }
        } else { owner.calibration.forget(part) }
        unavailable.remove(part)
        if part == .brightness { checkedBrightness = true }
        if part == .keyboard { checkedKeyboard = true }
        _ = owner.presenter.present(HUDPresentation(
            request: 0, part: part, level: level, surface: request.target.surface, generation: request.target.generation
        ))
    }

    private func canShow(_ request: HUDSystemKey, owner: HUDController) -> Bool {
        guard owner.isRunning, owner.tap != nil, !owner.isPaused, !owner.parts.secureInput(),
              owner.context.permissionStatus(.accessibility) == .granted,
              owner.context.permissionStatus(.inputMonitoring) == .granted,
              owner.host.activeDisplay() == request.target.display, owner.keeper.canDraw(on: request.target.surface)
        else { return false }
        return request.current(in: owner.store.snapshot, now: owner.now())
    }

    private func reader(for request: HUDSystemKey, owner: HUDController) -> @Sendable () -> HUDReading? {
        let display = request.target.display
        switch request.key.part {
        case .volume:
            let control = HUDVolumeControl(system: owner.volumeSystem)
            return {
                guard let route = control.resolve(on: display),
                      let sample = control.sample(route, for: request.key), sample.canApply,
                      control.isCurrent(route, on: display) else { return nil }
                return HUDReading(route: route, level: sample.level)
            }
        case .keyboard:
            let marker = checkedKeyboard ? NotchCallMarker.none : owner.context.callMarker("keyboard" + owner.markerName)
            let read = owner.parts.readKeyboard
            return { marker.around(read).map { HUDReading(route: HUDRoute(part: .keyboard, id: 0), level: HUDLevel(value: $0)) } }
        case .brightness:
            // Keep the first private read inside the crash marker. No setter or write probe is involved.
            let marker = checkedBrightness ? NotchCallMarker.none : owner.context.callMarker(owner.markerName)
            let builtIn = owner.parts.builtInDisplay
            let get = owner.parts.loadBrightness()?.get
            return {
                guard builtIn() == display, let get,
                      let value = marker.around({ get(display) }), builtIn() == display else { return nil }
                return HUDReading(route: HUDRoute(part: .brightness, id: display), level: HUDLevel(value: value))
            }
        }
    }
}
