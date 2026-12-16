//
//  HUDCalibration.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import Observation

/// Keep the measurement tied to one actual display or audio endpoint and its selected data source.
struct HUDReading: Sendable, Equatable {
    var route: HUDRoute
    var level: HUDLevel
}

/// What an ordinary step confirmed on this route. No settings value can manufacture a guide.
struct HUDGuide: Sendable, Equatable {
    let route: HUDRoute
    let minimum: Float

    func allows(_ key: HUDKey, level: HUDLevel?, display: CGDirectDisplayID) -> Bool {
        guard key.part == route.part, let level, (0 ... 1).contains(level.value) else { return false }
        if key == .mute { return true }
        guard !level.isMuted, let direction = key.direction else { return false }
        if key.part == .brightness, route.id != display { return false }
        let next = HUDLevelMath.stepped(level.value, direction: direction, step: .plain)
        // Leave the zero-volume transition and its device-specific mute behavior with macOS.
        if key.part == .volume, next == 0 { return false }
        return next >= minimum && next != level.value
    }
}

/// Each approval applies only for this module session. Learn from ordinary macOS key presses
/// during opt-in listening, never from a synthetic event or a write made by Rebrab.
@MainActor
@Observable
final class HUDCalibration {
    private struct Evidence {
        let reading: HUDReading
        let time: ContinuousClock.Instant
        var direction: Int?
        var guide: HUDGuide?
    }

    private var evidence: [HUDPart: Evidence] = [:]
    private(set) var active: [HUDPart: HUDGuide] = [:]
    private(set) var feedbackBlocked = true
    @ObservationIgnored private var audit: Task<Void, Never>?

    func observe(_ key: HUDKey, reading: HUDReading, at time: ContinuousClock.Instant) {
        let part = key.part
        guard let direction = key.direction, reading.route.part == part,
              !reading.level.isMuted, (0 ... 1).contains(reading.level.value)
        else { evidence[part] = nil; return }
        var next = Evidence(reading: reading, time: time)
        defer { evidence[part] = next }
        guard let previous = evidence[part], previous.reading.route == reading.route,
              time >= previous.time, time - previous.time < .seconds(20)
        else { return }
        let old = previous.reading.level.value, new = reading.level.value
        let expected = HUDLevelMath.stepped(old, direction: direction, step: .plain)
        guard abs(new - expected) <= 0.002, abs(new - old) >= 0.05 else { return }
        next.direction = direction
        guard previous.direction == -direction || previous.guide != nil else { return }
        // Never write below a level macOS itself reached. Leave the bottom two steps with macOS
        // even when a previous native sample reported a completely dark screen.
        let floor: Float = part == .brightness ? max(0.125, min(old, new)) : 0
        next.guide = HUDGuide(route: reading.route, minimum: floor)
    }

    func candidate(_ part: HUDPart, at time: ContinuousClock.Instant) -> HUDGuide? {
        guard let sample = evidence[part], time - sample.time < .seconds(60) else { return nil }
        return sample.guide
    }

    func updateFeedback(_ blocked: Bool) {
        feedbackBlocked = blocked
        if blocked { evidence[.volume] = nil }
    }

    func forget(_ part: HUDPart) {
        evidence[part] = nil
    }

    func apply(_ guides: [HUDPart: HUDGuide]) {
        active = guides
        evidence = [:]
        cancelAudit()
    }

    func cancelAudit() {
        audit?.cancel()
        audit = nil
    }

    /// A new key supersedes this check. If automatic brightness overrides a write, abandon
    /// replacement for that display and let the system own the following keys.
    func auditBrightness(_ expected: Float, owner: HUDController) {
        guard let guide = active[.brightness], let get = owner.parts.loadBrightness()?.get else { return }
        audit?.cancel()
        let queue = owner.volumeSystem.queue
        let builtIn = owner.parts.builtInDisplay
        let display = guide.route.id
        let delays = owner.parts.auditDelays
        audit = Task { [weak owner] in
            for delay in delays {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                let result = await withCheckedContinuation { continuation in
                    queue.async { continuation.resume(returning: builtIn() == display ? get(display) : nil) }
                }
                // A passed native step invalidates the old sample on the tap thread, before
                // its main-actor callback gets a chance to cancel this audit.
                guard !Task.isCancelled, let owner, owner.isRunning, owner.calibration.active[.brightness] == guide,
                      owner.store.snapshot.lastKnown[.brightness] != nil else { return }
                guard let result, abs(result - expected) <= 0.015 else {
                    owner.setReplacement(.brightness, enabled: false)
                    return
                }
            }
        }
    }
}
