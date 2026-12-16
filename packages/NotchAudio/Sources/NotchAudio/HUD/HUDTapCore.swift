//
//  HUDTapCore.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What the tap's callback does with one media-key event, apart from the tap itself, so it can be
/// tested without one (S10 plan §3, §7). It reads only the snapshot and the press memory, both
/// behind their own locks, and never waits on the main actor or the writer.
final class HUDTapCore: @unchecked Sendable {
    let listenOnly: Bool
    private let systemKey: @Sendable (HUDSystemKey) -> Void
    private let store: HUDSnapshotStore
    private let writer: HUDWriter
    private let secureInput: @Sendable () -> Bool
    private let onSecureInput: @Sendable () -> Void
    /// A brightness key went to macOS, on the tap's thread, with its key type: the probe's token
    /// moves here, at once; only the probe's scheduling goes to the main actor (S10 plan §10).
    private let brightnessKeyPassed: @Sendable (Int, HUDKeyEvent.Phase) -> Void
    private let lock = NSLock()
    private var memory = HUDPressMemory()
    /// Each held press's admission, from its down (or the writer's retarget at its first step).
    private var admissions: [HUDPressID: HUDTarget] = [:]
    /// Names each request, for the presenter's acknowledgement. Only the tap's thread uses it.
    private var serial = 0

    init(
        store: HUDSnapshotStore,
        writer: HUDWriter,
        listenOnly: Bool = false,
        systemKey: @escaping @Sendable (HUDSystemKey) -> Void = { _ in /* Not observing. */ },
        onSecureInput: @escaping @Sendable () -> Void = { /* No probe or HUD. */ },
        secureInput: @escaping @Sendable () -> Bool,
        brightnessKeyPassed: @escaping @Sendable (Int, HUDKeyEvent.Phase) -> Void = { _, _ in /* No probe. */ }
    ) {
        self.listenOnly = listenOnly
        self.systemKey = systemKey
        self.store = store
        self.writer = writer
        self.secureInput = secureInput
        self.onSecureInput = onSecureInput
        self.brightnessKeyPassed = brightnessKeyPassed
    }

    /// What the locked half of `handle` decided.
    private enum Routed {
        /// Not taken: the press it belonged to, if one was held.
        case passed(held: HUDPressID?)
        /// A new press, registered and queued.
        case queued
        /// A held press's event, with the admission it was taken under.
        case held(HUDPressID, HUDStep, HUDTarget?)
    }

    /// Whether to swallow the event. Anything not taken goes to macOS unchanged.
    func handle(_ event: HUDKeyEvent) -> Bool {
        // This applies to every phase, including held repeats, duplicate downs and releases.
        // Another media key can also be the first signal that Secure Input began.
        let secure = secureInput()
        if secure {
            interruptForSecureInput(event)
            return false
        }
        let snapshot = store.snapshot
        if let key = event.key, snapshot.observed.contains(key.part) {
            if let request = HUDSystemKey(event, snapshot: snapshot, secureInput: secure) { systemKey(request) }
            return false
        }
        guard !listenOnly else { return false }
        let taken = handleActive(event, snapshot: snapshot, secure: secure)
        if !taken, event.key?.part == .brightness, event.phase != .up,
           snapshot.guides[.brightness] != nil, snapshot.brightnessReady
        {
            // macOS owns this step. Never use the previous level to take a key near the floor.
            store.update { $0.lastKnown[.brightness] = nil }
            if let request = HUDSystemKey(event, snapshot: snapshot, secureInput: secure) { systemKey(request) }
        }
        return taken
    }

    /// The writer can notice the transition before another event reaches the tap. Use the
    /// same tap → writer lock order as enqueue. No event is posted or replayed.
    func interruptForSecureInput(_ event: HUDKeyEvent? = nil) {
        lock.withLock {
            memory.passAll(during: event)
            admissions.removeAll()
            writer.interruptForSecureInput()
        }
        if event?.key?.part == .brightness, event?.phase != .up {
            store.update { $0.lastKnown[.brightness] = nil }
        }
        onSecureInput()
    }

    private func handleActive(_ event: HUDKeyEvent, snapshot: HUDSnapshot, secure: Bool) -> Bool {
        // Deciding, registering a new press and queueing its first request are one transaction, so a
        // memory clear can't come between them (council r3 #6). The writer never calls into the tap
        // while it holds its own lock.
        let routed: Routed = lock.withLock {
            let held = memory.press(of: event.keyType)
            let decision = memory.route(event) { key in
                HUDTakeRule.step(for: key, flags: event.flags, snapshot: snapshot, secureInput: secure, now: event.time)
            }
            guard case let .take(press, step) = decision else { return .passed(held: held) }
            guard event.phase == .down, held == nil else { return .held(press, step, admissions[press]) }
            guard let display = snapshot.admission.display, let surface = snapshot.admission.surface else {
                // Unreachable: the take rule needs admission. It never swallows a key.
                memory.passRest(of: press)
                return .passed(held: press)
            }
            let target = HUDTarget(display: display, surface: surface, generation: snapshot.admission.generation)
            admissions[press] = target
            serial += 1
            writer.enqueue(request(press, step, event, target, snapshot, first: true))
            return .queued
        }
        switch routed {
        case let .passed(held):
            if event.key?.part == .brightness { brightnessKeyPassed(event.keyType, event.phase) }
            // A passing press the writer knows is forgotten on its up.
            if event.phase == .up, let held { release(held) }
            return false
        case .queued:
            return true
        case let .held(press, step, admission):
            // A held press is taken only under the admission it was taken with: a repeat or an up after
            // that changed (admission lost or re-admitted elsewhere, a permission gone, its part off, the
            // writer or main actor stalled) passes, and the writer abandons the rest.
            guard let admission, Self.stillValid(press, admission, snapshot, for: event) else {
                passRest(of: press)
                if event.phase == .up { release(press) }
                return false
            }
            handleHeld(press, step, event, admission, snapshot)
            return true
        }
    }

    /// A held press's repeat queues one step (mute repeats are taken and ignored); its up releases
    /// it; a second down while it's held gets the held answer and adds nothing.
    private func handleHeld(_ press: HUDPressID, _ step: HUDStep, _ event: HUDKeyEvent, _ admission: HUDTarget, _ snapshot: HUDSnapshot) {
        switch event.phase {
        case .repeat where press.key != .mute:
            // Queued only while the press is still held as taken, in the same transaction.
            lock.withLock {
                guard memory.isTaking(press) else { return }
                serial += 1
                writer.enqueue(request(press, step, event, admission, snapshot, first: false))
            }
        case .up:
            release(press)
        case .down, .repeat:
            break
        }
    }

    private func request(_ press: HUDPressID, _ step: HUDStep, _ event: HUDKeyEvent, _ target: HUDTarget, _ snapshot: HUDSnapshot, first: Bool) -> HUDWriteRequest {
        HUDWriteRequest(
            id: serial,
            press: press,
            step: step,
            eventTime: event.time,
            display: target.display,
            surface: target.surface,
            generation: target.generation,
            isFirst: first,
            lastKnown: snapshot.lastKnown[press.key.part]
        )
    }

    static func stillValid(_ press: HUDPressID, _ admission: HUDTarget, _ snapshot: HUDSnapshot, for event: HUDKeyEvent) -> Bool {
        let now = event.time
        let current = snapshot.admission
        guard current.admits(at: now), current.display == admission.display, current.surface == admission.surface,
              current.generation == admission.generation,
              snapshot.permissionsGranted, snapshot.enabled.contains(press.key.part), !snapshot.failed.contains(press.key.part),
              snapshot.liveness.isRunning(at: now)
        else { return false }
        // Only a repeat needs room for another step. A release still belongs to the down.
        if event.phase == .repeat, let guide = snapshot.guides[press.key.part] {
            guard guide.allows(press.key, level: snapshot.lastKnown[press.key.part], display: admission.display) else { return false }
        }
        // Brightness only on the built-in display, the press's own.
        return press.key.part != .brightness || current.displayIsBuiltIn
    }

    /// The writer's one deliberate retarget, at a press's first step: the rest of the press is taken
    /// under the new admission, if that exact press is still held with a take answer. A retarget that
    /// lands after the press's up or a memory clear recreates nothing.
    func retarget(_ press: HUDPressID, to target: HUDTarget) {
        lock.withLock {
            guard memory.isTaking(press) else { return }
            admissions[press] = target
        }
    }

    /// How many held presses keep an admission; for tests.
    var heldAdmissions: Int {
        lock.withLock { admissions.count }
    }

    private func release(_ press: HUDPressID) {
        lock.withLock { admissions[press] = nil }
        writer.release(press)
    }

    /// The rest of a press passes: its repeats and its up go to macOS, and the writer abandons what's
    /// queued of it, so nothing commits over macOS's own step.
    func passRest(of press: HUDPressID) {
        lock.withLock { memory.passRest(of: press) }
        writer.abandon(press)
    }

    /// From the writer, which has abandoned the press already.
    func passRestFromWriter(_ press: HUDPressID) {
        lock.withLock { memory.passRest(of: press) }
    }

    /// On any tap disable, tap removal, session switch or module stop: every held press is forgotten,
    /// and the writer too.
    func clearMemory() {
        let forgotten = lock.withLock {
            admissions.removeAll()
            return memory.clear()
        }
        for press in forgotten {
            writer.abandon(press)
            writer.release(press)
        }
    }
}
