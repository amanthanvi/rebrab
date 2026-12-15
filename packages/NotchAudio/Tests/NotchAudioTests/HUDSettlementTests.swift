//
//  HUDSettlementTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreAudio
import CoreGraphics
import Foundation
@testable import NotchAudio
import Testing

/// One output whose every call can be held or scripted, recording what was set.
final class ScriptedOutput: AudioOutputSystem, @unchecked Sendable {
    let queue = DispatchQueue(label: "test.hud-scripted")
    let lock = NSLock()
    var level: Float? = 0.5
    var muted = false
    var source: UInt32? = 1
    var volumeSets: [Float] = []
    var muteSets: [Bool] = []
    var setVolumeSucceeds = true
    /// Holds the next `setMuted`, the next `setVolume`, or the next `volumeState`, after signalling
    /// `entered`, until `release` is signalled.
    var holdSetMuted = false
    var holdSetVolume = false
    var holdVolumeState = false
    /// What the held `volumeState` returns for its level, once released.
    var heldLevel: Float?? = .none
    let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    /// Whether a held call is waiting now, for a test on the main actor to poll.
    var waiting = false
    var volumeStateCalls = 0
    /// Holds this `volumeState` call (1-based), as `holdVolumeState` holds the next.
    var holdVolumeStateAt: Int?
    private var onChange: (@Sendable (AudioOutputChange) -> Void)?

    func configure(_ change: (ScriptedOutput) -> Void) {
        lock.withLock { change(self) }
    }

    private func hold(_ flag: ReferenceWritableKeyPath<ScriptedOutput, Bool>, or call: Int? = nil) {
        let holds = lock.withLock {
            defer { self[keyPath: flag] = false }
            let holds = self[keyPath: flag] || (call != nil && call == holdVolumeStateAt)
            if holds { waiting = true }
            return holds
        }
        guard holds else { return }
        entered.signal()
        release.wait()
        lock.withLock { waiting = false }
    }

    func state() -> AudioOutputState {
        let device = AudioOutputDevice(id: 1, name: "Test Speakers", kind: .builtInSpeakers)
        return AudioOutputState(outputs: [device], current: device, volume: volumeState(of: 1))
    }

    func defaultOutput() -> AudioObjectID? {
        1
    }

    func dataSource(of _: AudioObjectID) -> UInt32? {
        lock.withLock { source }
    }

    func volumeState(of _: AudioObjectID) -> AudioOutputVolumeState {
        let (held, call) = lock.withLock { () -> (Bool, Int) in
            volumeStateCalls += 1
            return (holdVolumeState, volumeStateCalls)
        }
        hold(\.holdVolumeState, or: call)
        return lock.withLock {
            let level: Float? = if held, case let .some(scripted) = heldLevel { scripted } else { self.level }
            return AudioOutputVolumeState(level: level, canSet: true, isMuted: muted, canSetMute: true)
        }
    }

    func setDefaultOutput(_: AudioObjectID) -> Bool {
        false
    }

    func setVolume(_ volume: Float, of _: AudioObjectID) -> Bool {
        hold(\.holdSetVolume)
        return lock.withLock {
            volumeSets.append(volume)
            if setVolumeSucceeds { level = volume }
            return setVolumeSucceeds
        }
    }

    func setMuted(_ value: Bool, of _: AudioObjectID) -> Bool {
        hold(\.holdSetMuted)
        return lock.withLock {
            muteSets.append(value)
            muted = value
            return true
        }
    }

    func observe(onChange: @escaping @Sendable (AudioOutputChange) -> Void) {
        lock.withLock { self.onChange = onChange }
    }

    func watch(device _: AudioObjectID?) { /* Nothing to watch. */ }

    func stopObserving() {
        lock.withLock { onChange = nil }
    }

    /// Queues a change notification on the output's queue, as CoreAudio's listener would.
    func send(_ change: AudioOutputChange) {
        queue.async { self.lock.withLock { self.onChange }?(change) }
    }
}

/// The writer and the tap core against round 3's settlement (council r3).
@Suite("HUD settlement: writer and core", .serialized)
struct HUDSettlementTests {
    private static let start = ContinuousClock.now
    nonisolated(unsafe) private static var serial = 1000

    private static func store() -> HUDSnapshotStore {
        let store = HUDSnapshotStore()
        store.update {
            $0.admission = HUDAdmissionSnapshot(display: 1, surface: "notch-1", generation: 1, validUntil: start + .seconds(30), displayIsBuiltIn: true)
            $0.permissionsGranted = true
            $0.enabled = [.volume, .brightness]
            $0.volume = HUDVolumeCapability(canSet: true, canSetMute: true, isMuted: false)
            $0.volumeFeedbackOn = false
            $0.brightnessReady = true
        }
        return store
    }

    private static func request(_ press: HUDPressID, first: Bool = true, at time: ContinuousClock.Instant = start) -> HUDWriteRequest {
        serial += 1
        return HUDWriteRequest(id: serial, press: press, step: .plain, eventTime: time, display: 1, surface: "notch-1", generation: 1, isFirst: first, lastKnown: HUDLevel(value: 0.5))
    }

    private let up = HUDPressID(serial: 1, key: .soundUp)

    @Test("A held press's up while its own step waits for its acknowledgement is taken, and the step commits; a new down waits")
    func heldPressDuringItsOwnAcknowledgement() {
        let store = Self.store(), log = HostLog(), control = FakeControl()
        log.set { $0.clock = Self.start }
        let pending = DispatchSemaphore(value: 0), answer = DispatchSemaphore(value: 0)
        log.answer = { presentation in
            // The presenter is asked: its own request is unanswered while the tap sees the next keys.
            store.update { $0.liveness.presenterPending = (presentation.request, Self.start) }
            pending.signal()
            answer.wait()
            store.update { $0.liveness.presenterPending = nil }
            return .placed(request: presentation.request, surface: presentation.surface, generation: presentation.generation)
        }
        let writer = makeWriter([.volume: control], log)
        let core = HUDTapCore(store: store, writer: writer, secureInput: { false })
        #expect(core.handle(HUDKeyEvent(keyType: 0, phase: .down, time: Self.start)))
        pending.wait()
        #expect(!core.handle(HUDKeyEvent(keyType: 1, phase: .down, time: Self.start + .milliseconds(20))), "A new down waits for the acknowledgement")
        #expect(core.handle(HUDKeyEvent(keyType: 0, phase: .up, time: Self.start + .milliseconds(30))), "Its own up is taken")
        answer.signal()
        writer.waitUntilIdle()
        #expect(control.writes == [1], "The step committed")
        #expect(log.failures.isEmpty)
    }

    @Test("An abandonment while the final route lookup is blocked: the Set is never claimed")
    func gateInsideTheFinalRouteLookup() {
        let log = HostLog(), control = FakeControl()
        log.set { $0.clock = Self.start }
        // The first isCurrent is the final route check; route() resolves at a first step.
        control.holdsIsCurrent = 1
        let writer = makeWriter([.volume: control], log)
        writer.enqueue(Self.request(up))
        control.entered.wait()
        // The tap passes the rest of the press while CoreAudio is blocked.
        writer.abandon(up)
        control.gate.signal()
        writer.waitUntilIdle()
        #expect(control.writes.isEmpty)
        #expect(control.refusedClaims == 1, "Refused at the claim, after the route lookup returned")
    }

    @Test("A cancellation while the unmute is blocked: no volume Set, and the unmute stands as what was applied")
    func gateInsideTheUnmute() {
        let log = HostLog(), output = ScriptedOutput()
        log.set { $0.clock = Self.start }
        output.configure {
            $0.muted = true
            $0.holdSetMuted = true
        }
        let writer = makeWriter([.volume: HUDVolumeControl(system: output)], log)
        writer.enqueue(Self.request(up))
        output.entered.wait()
        log.set { $0.commits = false }
        output.release.signal()
        writer.waitUntilIdle()
        #expect(output.lock.withLock { output.volumeSets }.isEmpty, "No Set after the cancellation")
        #expect(output.lock.withLock { output.muteSets } == [false])
        #expect(log.lastShown?.level == HUDLevel(value: 0.5, isMuted: false), "The unmute is shown as applied")
        #expect(log.lastShown?.failed == false)
        #expect(log.passed == [up])
    }

    @Test("Another data source on the same device and capability, through the real volume control: no Set on it")
    func dataSourceThroughTheRealControl() {
        let log = HostLog(), output = ScriptedOutput()
        log.set {
            $0.clock = Self.start
            // Headphones plugged in while the HUD is placed: same device, same capability.
            $0.duringPresent = { output.configure { $0.source = 2 } }
        }
        let writer = makeWriter([.volume: HUDVolumeControl(system: output)], log)
        writer.enqueue(Self.request(up))
        writer.waitUntilIdle()
        #expect(output.lock.withLock { output.volumeSets }.isEmpty)
        #expect(log.suspendedParts == [.volume], "The route went: suspended, not failed")
    }

    @Test("A presenter that never answers abandons the press: a fresh repeat and its up pass, and nothing is kept")
    func presenterNeverAnswersThroughTheCore() {
        let store = Self.store(), log = HostLog(), coreRef = HUDCoreRef()
        log.set { $0.clock = Self.start }
        log.answer = { _ in .noAnswer }
        let writer = makeWriter([.volume: FakeControl()], log, passRest: { coreRef.core?.passRestFromWriter($0) })
        let core = HUDTapCore(store: store, writer: writer, secureInput: { false })
        coreRef.set(core)
        #expect(core.handle(HUDKeyEvent(keyType: 0, phase: .down, time: Self.start)))
        writer.waitUntilIdle()
        #expect(!core.handle(HUDKeyEvent(keyType: 0, phase: .repeat, time: Self.start + .milliseconds(100))), "No resume once main is back")
        #expect(!core.handle(HUDKeyEvent(keyType: 0, phase: .up, time: Self.start + .milliseconds(120))))
        writer.waitUntilIdle()
        #expect(writer.trackedPresses == 0)
        #expect(core.heldAdmissions == 0)
    }

    @Test("A first-step retarget that lands after the press's up recreates nothing, and nothing is set after the deadline")
    func retargetAfterTheUp() {
        let store = Self.store(), log = HostLog(), coreRef = HUDCoreRef(), control = FakeControl()
        let gate = DispatchSemaphore(value: 0)
        log.set {
            $0.clock = Self.start
            $0.active = 2
            $0.retarget = HUDTarget(display: 2, surface: "notch-2", generation: 1)
            $0.retargetGate = gate
        }
        let writer = makeWriter([.volume: control], log, passRest: { coreRef.core?.passRestFromWriter($0) }, retargeted: { press, target in
            coreRef.core?.retarget(press, to: target)
        })
        let core = HUDTapCore(store: store, writer: writer, secureInput: { false })
        coreRef.set(core)
        #expect(core.handle(HUDKeyEvent(keyType: 0, phase: .down, time: Self.start)))
        log.retargetEntered.wait()
        _ = core.handle(HUDKeyEvent(keyType: 0, phase: .up, time: Self.start + .milliseconds(10)))
        log.set { $0.clock = Self.start + .milliseconds(300) }
        gate.signal()
        writer.waitUntilIdle()
        #expect(control.writes.isEmpty, "Past its deadline")
        #expect(core.heldAdmissions == 0, "The late retarget didn't recreate the released press")
        #expect(writer.trackedPresses == 0)
    }

    @Test("The tap passing a press while its final read is held: nothing commits once the same admission is back, and its up passes")
    func tapPassAbandonsInFlight() {
        let store = Self.store(), log = HostLog(), coreRef = HUDCoreRef(), control = FakeControl()
        log.set { $0.clock = Self.start }
        control.holdsRead = 2
        let writer = makeWriter([.volume: control], log, passRest: { coreRef.core?.passRestFromWriter($0) })
        let core = HUDTapCore(store: store, writer: writer, secureInput: { false })
        coreRef.set(core)
        #expect(core.handle(HUDKeyEvent(keyType: 0, phase: .down, time: Self.start)))
        while control.lock.withLock({ control.reads }) < 2 {
            Thread.sleep(forTimeInterval: 0.002)
        }
        store.update { $0.admission.validUntil = nil }
        #expect(!core.handle(HUDKeyEvent(keyType: 0, phase: .repeat, time: Self.start + .milliseconds(20))), "Passed")
        store.update { $0.admission.validUntil = Self.start + .seconds(30) }
        control.gate.signal()
        writer.waitUntilIdle()
        #expect(control.writes.isEmpty)
        #expect(!core.handle(HUDKeyEvent(keyType: 0, phase: .up, time: Self.start + .milliseconds(40))))
    }

    @Test("A read that fails because its route went away (the lid closing, the output changing) suspends the part; it doesn't fail it")
    func readFailureWithTheRouteGone() {
        let log = HostLog(), control = FakeControl()
        log.set {
            $0.clock = Self.start
            $0.duringPresent = {
                control.lock.withLock {
                    control.current = 2
                    control.readFails = true
                }
            }
        }
        let writer = makeWriter([.volume: control], log)
        writer.enqueue(Self.request(up))
        writer.waitUntilIdle()
        #expect(log.failedParts.isEmpty)
        #expect(log.suspendedParts == [.volume])
        #expect(control.writes.isEmpty)
    }

    @Test("An absent lock field is unlocked, as on macOS 27.2 unlocked; a malformed one is unknown")
    func lockField() {
        #expect(HUDSessionState.lockField(nil) == false)
        #expect(HUDSessionState.lockField(true) == true)
        #expect(HUDSessionState.lockField(false) == false)
        #expect(HUDSessionState.lockField("yes") == nil)
    }
}
