//
//  HUDSnapshot.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation

/// The Island and the system's half of "will the HUD be seen", as the tap reads it (S10 plan §4).
struct HUDAdmissionSnapshot: Sendable, Equatable {
    /// The strict target display, or nil when there is none.
    var display: CGDirectDisplayID?
    /// The Surface a HUD for this display is published for, nil unless admitted.
    var surface: String?
    /// Moves whenever an input invalidates admission; a write or a HUD carrying an older one is
    /// rejected.
    var generation: Int
    /// Admission is unknown past this, and keys pass.
    var validUntil: ContinuousClock.Instant?
    /// Whether the target is the built-in display, the only one brightness is taken for.
    var displayIsBuiltIn = false

    static let none = HUDAdmissionSnapshot(display: nil, surface: nil, generation: 0, validUntil: nil)

    func admits(at now: ContinuousClock.Instant) -> Bool {
        guard surface != nil, display != nil, let validUntil else { return false }
        return now < validUntil
    }
}

/// What volume can do now, read from the HUD's own output system (S10 plan §6).
struct HUDVolumeCapability: Sendable, Equatable {
    var canSet: Bool
    var canSetMute: Bool
    var isMuted: Bool

    static let none = HUDVolumeCapability(canSet: false, canSetMute: false, isMuted: false)
}

/// When the writer, the main actor and the presenter last showed signs of life (S10 plan §3).
/// The tap works liveness out from these at each event's time; nothing is a flag that can go stale.
struct HUDLiveness: Sendable {
    /// The writer's oldest request in flight or pending, until `process()` returns.
    var writerOldestPending: ContinuousClock.Instant?
    /// Set when the main run loop stamps after-waiting, cleared when it stamps before-waiting.
    var mainBusySince: ContinuousClock.Instant?
    /// The HUD request the presenter hasn't answered yet, if any, and when it was asked.
    var presenterPending: (request: Int, since: ContinuousClock.Instant)?

    /// About 250 ms: the longest the writer or the main actor may be busy for a key to be taken,
    /// and each taken event's commit deadline.
    static let window: Duration = .milliseconds(250)

    /// What a new down needs: the writer and the main actor within the window, and no HUD request
    /// unanswered (council r2 #8).
    func isLive(at now: ContinuousClock.Instant) -> Bool {
        isRunning(at: now) && presenterPending == nil
    }

    /// What a held press's repeat or up needs: the writer and the main actor busy under the window, and
    /// the presenter answering inside it. The press's own step may still be waiting for its acknowledgement;
    /// that step has its own deadline and acknowledgement check (S10 plan §3, §7).
    func isRunning(at now: ContinuousClock.Instant) -> Bool {
        let writerLive = writerOldestPending.map { now - $0 < Self.window } ?? true
        let mainLive = mainBusySince.map { now - $0 < Self.window } ?? true
        let presenterLive = presenterPending.map { now - $0.since < Self.window } ?? true
        return writerLive && mainLive && presenterLive
    }
}

/// Everything the tap's callback decides from. It's copied out under a lock, and nothing in it
/// belongs to the main actor.
struct HUDSnapshot: Sendable {
    var admission = HUDAdmissionSnapshot.none
    var liveness = HUDLiveness()
    /// Accessibility trusted and listen access granted, read without prompting (S10 plan §8).
    var permissionsGranted = false
    /// The parts switched on and verified. A cancelled press takes its part out for now; the next
    /// `syncParts()` puts it back.
    var enabled: Set<HUDPart> = []
    /// Parts followed only after macOS handles their keys. Disjoint from enabled.
    var observed: Set<HUDPart> = []
    var guides: [HUDPart: HUDGuide] = [:]
    /// Parts whose real read or write failed: volume until the output changes, brightness until
    /// restart. Kept here, so a `syncParts()` already queued can't put a failed part back.
    var failed: Set<HUDPart> = []
    var volume = HUDVolumeCapability.none
    /// "Play feedback when volume is changed": while it's on, volume keys pass.
    var volumeFeedbackOn = true
    /// Brightness may be taken: the probe succeeded and the target is the built-in display.
    var brightnessReady = false
    /// The last levels the module read, for "couldn't change" before a fresh read.
    var lastKnown: [HUDPart: HUDLevel] = [:]
}

/// The lock around the snapshot, held only to copy it in or out.
final class HUDSnapshotStore: @unchecked Sendable {
    private let lock = NSLock()
    private var value = HUDSnapshot()

    var snapshot: HUDSnapshot {
        lock.withLock { value }
    }

    func update(_ change: (inout HUDSnapshot) -> Void) {
        lock.withLock { change(&value) }
    }
}
