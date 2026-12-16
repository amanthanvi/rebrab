//
//  HUDRouting.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What the tap does with one event.
enum HUDDecision: Sendable, Equatable {
    /// macOS gets it, unchanged.
    case pass
    /// Rebrab takes it: the event is swallowed and the writer applies it.
    case take(HUDPressID, HUDStep)
}

/// One taken press: a down and the repeats and up that follow it.
struct HUDPressID: Hashable, Sendable {
    var serial: Int
    var key: HUDKey
}

/// The answer on a key down holds for that key's repeats and its up (S10 plan §7). A press keeps its
/// ID until its up or a memory clear, even once it passes, so the writer is always told.
struct HUDPressMemory: Sendable {
    private struct Entry: Sendable {
        var press: HUDPressID?
        var answer: HUDDecision
    }

    private var entries: [Int: Entry] = [:]
    private var nextSerial = 0

    /// Decides an event. A down asks `decideDown`; a repeat or up gets the down's answer, and one
    /// with no remembered down passes. A second down while one is held gets the held answer.
    mutating func route(_ event: HUDKeyEvent, decideDown: (HUDKey) -> HUDStep?) -> HUDDecision {
        switch event.phase {
        case .down:
            if let held = entries[event.keyType] { return held.answer }
            guard let key = event.key, let step = decideDown(key) else {
                entries[event.keyType] = Entry(press: nil, answer: .pass)
                return .pass
            }
            nextSerial += 1
            let press = HUDPressID(serial: nextSerial, key: key)
            let answer = HUDDecision.take(press, step)
            entries[event.keyType] = Entry(press: press, answer: answer)
            return answer
        case .repeat:
            return entries[event.keyType]?.answer ?? .pass
        case .up:
            return entries.removeValue(forKey: event.keyType)?.answer ?? .pass
        }
    }

    /// The press a key's events belong to, taken or passing, if one is held.
    func press(of keyType: Int) -> HUDPressID? {
        entries[keyType]?.press
    }

    /// Whether `press` is held now with a take answer: not released, cleared or passing.
    func isTaking(_ press: HUDPressID) -> Bool {
        entries.values.contains { $0.press == press && $0.answer.press == press }
    }

    /// The rest of this press passes, as after a write that failed or admission lost mid-press. It
    /// keeps its ID.
    mutating func passRest(of press: HUDPressID) {
        for (keyType, entry) in entries where entry.press == press {
            entries[keyType]?.answer = .pass
        }
    }

    /// Forget every taken press. Keep only its pass decision until release, so a duplicate
    /// down after Secure Input shuts off cannot start replacement mid-press.
    mutating func passAll(during event: HUDKeyEvent?) {
        entries = entries.mapValues { _ in Entry(press: nil, answer: .pass) }
        if let event, event.key != nil {
            _ = route(event) { _ in nil }
        }
    }

    /// On any tap disable, tap removal, session switch or module stop. Returns the presses it forgot.
    @discardableResult
    mutating func clear() -> [HUDPressID] {
        defer { entries.removeAll() }
        return entries.values.compactMap(\.press)
    }
}

extension HUDDecision {
    var press: HUDPressID? {
        if case let .take(press, _) = self { press } else { nil }
    }
}

/// Whether a key down may be taken now (S10 plan §3 and §6). Pure: it reads the snapshot only.
enum HUDTakeRule {
    static func step(
        for key: HUDKey,
        flags: UInt64,
        snapshot: HUDSnapshot,
        secureInput: Bool,
        now: ContinuousClock.Instant
    ) -> HUDStep? {
        guard let step = HUDStep.forFlags(flags),
              !secureInput,
              snapshot.permissionsGranted,
              snapshot.enabled.contains(key.part),
              !snapshot.failed.contains(key.part),
              snapshot.admission.admits(at: now),
              snapshot.liveness.isLive(at: now)
        else { return nil }
        if let guide = snapshot.guides[key.part] {
            guard step == .plain, let display = snapshot.admission.display,
                  guide.allows(key, level: snapshot.lastKnown[key.part], display: display) else { return nil }
        }
        switch key.part {
        case .volume:
            // ⇧ is believed to invert the feedback sound, so ⇧⌥ volume keys pass even with
            // feedback off: macOS would play the sound for them.
            guard step == .plain, !snapshot.volumeFeedbackOn else { return nil }
            let volume = snapshot.volume
            if key == .mute { return volume.canSetMute ? step : nil }
            // Up and down unmute, as the system's do.
            return volume.canSet && (!volume.isMuted || volume.canSetMute) ? step : nil
        case .keyboard: return nil
        case .brightness:
            return snapshot.brightnessReady && snapshot.admission.displayIsBuiltIn ? step : nil
        }
    }
}
