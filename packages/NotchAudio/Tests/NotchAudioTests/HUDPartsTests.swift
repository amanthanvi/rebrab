//
//  HUDPartsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
@testable import NotchAudio
import NotchCoreUI
import NotchModuleTestSupport
import Testing

@Suite("HUD tap core and probe", .serialized)
struct HUDPartsTests {
    private static let start = ContinuousClock.now

    private static func store(validFor seconds: Int = 30) -> HUDSnapshotStore {
        let store = HUDSnapshotStore()
        store.update {
            $0.admission = HUDAdmissionSnapshot(display: 1, surface: "notch-1", generation: 1, validUntil: start + .seconds(seconds), displayIsBuiltIn: true)
            $0.permissionsGranted = true
            $0.enabled = [.volume, .brightness]
            $0.volume = HUDVolumeCapability(canSet: true, canSetMute: true, isMuted: false)
            $0.volumeFeedbackOn = false
            $0.brightnessReady = true
        }
        return store
    }

    /// A writer whose requests go nowhere: its control never answers placement.
    private static func idleWriter(_ log: HostLog = HostLog()) -> HUDWriter {
        log.answer = { _ in .noAnswer }
        return makeWriter([.volume: FakeControl()], log)
    }

    @Test("A taken down is swallowed and queued; its up is swallowed; a passing key isn't")
    func takesAndQueues() {
        let log = HostLog()
        let core = HUDTapCore(store: Self.store(), writer: Self.idleWriter(log), secureInput: { false })
        #expect(core.handle(HUDKeyEvent(keyType: 0, phase: .down, time: Self.start)))
        #expect(core.handle(HUDKeyEvent(keyType: 0, phase: .up, time: Self.start)))
        #expect(!core.handle(HUDKeyEvent(keyType: 16, phase: .down, time: Self.start)), "Play is never taken")
        #expect(!core.handle(HUDKeyEvent(keyType: 0, phase: .down, flags: HUDStep.command, time: Self.start)), "⌘ passes")
        #expect(log.lock.withLock { log.unanswered.compactMap(\.self) }.contains(Self.start), "The down reached the writer")
    }

    @Test("Mute repeats are taken and ignored")
    func muteRepeats() {
        let log = HostLog()
        log.set { $0.clock = Self.start }
        // A writer that places and commits, so a queued repeat would be accepted and reported.
        let writer = makeWriter([.volume: FakeControl()], log)
        let core = HUDTapCore(store: Self.store(), writer: writer, secureInput: { false })
        #expect(core.handle(HUDKeyEvent(keyType: 7, phase: .down, time: Self.start)))
        writer.waitUntilIdle()
        let queued = log.lock.withLock { log.unanswered.count }
        #expect(core.handle(HUDKeyEvent(keyType: 7, phase: .repeat, time: Self.start)))
        writer.waitUntilIdle()
        #expect(log.lock.withLock { log.unanswered.count } == queued, "Nothing queued for the repeat")
    }

    @Test("A held press is rechecked on each repeat and on the up: admission lost, or its part gone, passes the rest")
    func heldPressRechecked() {
        let store = Self.store()
        let core = HUDTapCore(store: store, writer: Self.idleWriter(), secureInput: { false })
        #expect(core.handle(HUDKeyEvent(keyType: 0, phase: .down, time: Self.start)))
        store.update { $0.admission.validUntil = nil }
        #expect(!core.handle(HUDKeyEvent(keyType: 0, phase: .repeat, time: Self.start)))
        store.update { $0.admission.validUntil = Self.start + .seconds(30) }
        #expect(!core.handle(HUDKeyEvent(keyType: 0, phase: .repeat, time: Self.start)), "Still passing")
        #expect(!core.handle(HUDKeyEvent(keyType: 0, phase: .up, time: Self.start)))
        #expect(core.handle(HUDKeyEvent(keyType: 1, phase: .down, time: Self.start)))
        store.update { $0.enabled.remove(.volume) }
        #expect(!core.handle(HUDKeyEvent(keyType: 1, phase: .repeat, time: Self.start)))
    }

    @Test("An up straight after an invalidation passes")
    func upAfterInvalidation() {
        let store = Self.store()
        let core = HUDTapCore(store: store, writer: Self.idleWriter(), secureInput: { false })
        #expect(core.handle(HUDKeyEvent(keyType: 0, phase: .down, time: Self.start)))
        store.update { $0.admission.validUntil = nil }
        #expect(!core.handle(HUDKeyEvent(keyType: 0, phase: .up, time: Self.start)))
    }

    @Test("A failed write takes the part out of the snapshot before the next down, with no main-actor hop")
    func failureStopsTakingAtOnce() {
        let store = Self.store(), log = HostLog()
        let control = FakeControl()
        control.failFrom = 1
        let writer = makeWriter([.volume: control], log, partStopped: { part, effect in
            store.update { if effect == .fail { $0.failed.insert(part) } else { $0.enabled.remove(part) } }
        })
        let core = HUDTapCore(store: store, writer: writer, secureInput: { false })
        log.set { $0.clock = Self.start }
        #expect(core.handle(HUDKeyEvent(keyType: 0, phase: .down, time: Self.start)))
        writer.waitUntilIdle()
        #expect(core.handle(HUDKeyEvent(keyType: 0, phase: .up, time: Self.start)) == false, "The failed press's up passes")
        #expect(!core.handle(HUDKeyEvent(keyType: 1, phase: .down, time: Self.start)), "The next down passes: volume is off")
    }

    @Test("A down handled after its deadline: its repeat in its own window passes, and the part stays on")
    func expiredDownPassesItsRepeat() {
        let store = Self.store(), log = HostLog()
        let coreRef = HUDCoreRef()
        let writer = makeWriter([.volume: FakeControl()], log, passRest: { coreRef.core?.passRestFromWriter($0) })
        let core = HUDTapCore(store: store, writer: writer, secureInput: { false })
        coreRef.set(core)
        // The writer reaches the down 300 ms late.
        log.set { $0.clock = Self.start + .milliseconds(300) }
        #expect(core.handle(HUDKeyEvent(keyType: 0, phase: .down, time: Self.start)))
        writer.waitUntilIdle()
        #expect(!core.handle(HUDKeyEvent(keyType: 0, phase: .repeat, time: Self.start + .milliseconds(280))))
        #expect(log.failedParts.isEmpty && log.suspendedParts.isEmpty)
        #expect(store.snapshot.enabled.contains(.volume))
    }

    @Test("An invalidation, then re-admission between repeats: the rest passes, with no resume and no move")
    func noResumeAfterReadmission() {
        let store = Self.store()
        let core = HUDTapCore(store: store, writer: Self.idleWriter(), secureInput: { false })
        #expect(core.handle(HUDKeyEvent(keyType: 0, phase: .down, time: Self.start)))
        store.update { $0.admission.validUntil = nil }
        #expect(!core.handle(HUDKeyEvent(keyType: 0, phase: .repeat, time: Self.start)))
        store.update { $0.admission.validUntil = Self.start + .seconds(30) }
        #expect(!core.handle(HUDKeyEvent(keyType: 0, phase: .repeat, time: Self.start)), "Re-admitted, same Surface: no resume")
        store.update { $0.admission.surface = "notch-2" }
        #expect(!core.handle(HUDKeyEvent(keyType: 0, phase: .repeat, time: Self.start)), "Elsewhere: no move")
    }

    @Test("A press taken under one admission isn't taken under another, even an admitting one")
    func oneAdmissionPerPress() {
        let store = Self.store()
        let core = HUDTapCore(store: store, writer: Self.idleWriter(), secureInput: { false })
        #expect(core.handle(HUDKeyEvent(keyType: 0, phase: .down, time: Self.start)))
        store.update { $0.admission.generation = 7 }
        #expect(!core.handle(HUDKeyEvent(keyType: 0, phase: .repeat, time: Self.start)))
    }

    @Test("A press is forgotten by the writer after a failure and its up, and after a memory clear")
    func releasedAfterFailureAndClear() {
        let store = Self.store(), log = HostLog()
        let control = FakeControl()
        control.failFrom = 1
        let coreRef = HUDCoreRef()
        let writer = makeWriter([.volume: control], log, passRest: { coreRef.core?.passRestFromWriter($0) })
        let core = HUDTapCore(store: store, writer: writer, secureInput: { false })
        coreRef.set(core)
        log.set { $0.clock = Self.start }
        #expect(core.handle(HUDKeyEvent(keyType: 0, phase: .down, time: Self.start)))
        writer.waitUntilIdle()
        #expect(!core.handle(HUDKeyEvent(keyType: 0, phase: .up, time: Self.start)), "The failed press's up passes")
        #expect(writer.trackedPresses == 0)
        log.answer = { _ in .noAnswer }
        #expect(core.handle(HUDKeyEvent(keyType: 1, phase: .down, time: Self.start)))
        core.clearMemory()
        writer.waitUntilIdle()
        #expect(writer.trackedPresses == 0)
    }

    @Test("A brightness key that passes is reported, for the probe")
    func brightnessKeysReported() {
        let store = Self.store()
        store.update { $0.brightnessReady = false }
        let seen = HostLog()
        let core = HUDTapCore(store: store, writer: Self.idleWriter(), secureInput: { false }) { _, _ in
            seen.lock.withLock { seen.unanswered.append(nil) }
        }
        #expect(!core.handle(HUDKeyEvent(keyType: 2, phase: .down, time: Self.start)))
        #expect(!core.handle(HUDKeyEvent(keyType: 2, phase: .up, time: Self.start)))
        #expect(seen.lock.withLock { seen.unanswered.count } == 2)
    }

    @Test("An event's own time comes from its uptime; a future or implausible one is now")
    func eventTime() {
        let now = ContinuousClock.now
        #expect(MediaKeyTap.time(uptime: 100, systemUptime: 100.25, now: now) == now - .milliseconds(250))
        #expect(MediaKeyTap.time(uptime: 101, systemUptime: 100, now: now) == now)
        #expect(MediaKeyTap.time(uptime: 0, systemUptime: 100, now: now) == now)
        #expect(MediaKeyTap.time(uptime: 1, systemUptime: 100, now: now) == now)
    }

    // MARK: The brightness probe

    private final class Brightness: @unchecked Sendable {
        let lock = NSLock()
        var value: Float = 0.4
        var sets: [Float] = []
        var setFails = false
        var duringRead: () -> Void = { /* Nothing. */ }
        var duringSet: () -> Void = { /* Nothing. */ }

        var interface: DisplayBrightness {
            DisplayBrightness(
                get: { _ in
                    self.duringRead()
                    return self.lock.withLock { self.value }
                },
                set: { _, value in
                    self.duringSet()
                    return self.lock.withLock {
                        self.sets.append(value)
                        return !self.setFails
                    }
                }
            )
        }
    }

    @MainActor
    private func probe(_ brightness: Brightness, _ recorder: ContextRecorder, builtIn: CGDirectDisplayID? = 1) -> HUDBrightnessProbe {
        HUDBrightnessProbe(brightness: brightness.interface, marker: recorder.context.callMarker("brightness"), builtInDisplay: { builtIn })
    }

    @MainActor
    @Test("Only the matched up arms the probe; it writes back the value it read, inside the marker, and leaves no marker after")
    func probeSucceeds() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let brightness = Brightness()
        let probe = probe(brightness, recorder)
        #expect(probe.noteKey(2, .up) == nil, "An orphan up never arms it")
        #expect(probe.noteKey(2, .down) == nil)
        let token = try #require(probe.noteKey(2, .up))
        brightness.duringSet = { #expect(recorder.markers.open == ["brightness"], "Only the Set is marked") }
        #expect(probe.run(token: token) == .succeeded)
        #expect(brightness.sets == [0.4], "A no-op Set")
        #expect(recorder.markers.open.isEmpty, "A clean quit after a successful probe leaves no marker")
    }

    @MainActor
    @Test("A brightness key queued before the probe's read, or between its read and write-back, cancels it")
    func keyCancelsTheProbe() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let brightness = Brightness()
        let probe = probe(brightness, recorder)
        _ = probe.noteKey(2, .down)
        let first = try #require(probe.noteKey(2, .up))
        _ = probe.noteKey(2, .down)
        #expect(probe.run(token: first) == .waiting, "Queued before the read")
        let second = try #require(probe.noteKey(2, .up))
        brightness.duringRead = { _ = probe.noteKey(2, .down) }
        #expect(probe.run(token: second) == .waiting, "Between the read and the write-back")
        #expect(brightness.sets.isEmpty)
        #expect(recorder.markers.open.isEmpty, "The marker around the read closed, with nothing set")
    }

    @MainActor
    @Test("A stop after the probe was queued, or a permission loss, invalidates its token")
    func stopInvalidates() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let brightness = Brightness()
        let probe = probe(brightness, recorder)
        _ = probe.noteKey(2, .down)
        let token = try #require(probe.noteKey(2, .up))
        probe.invalidate()
        #expect(probe.run(token: token) == .waiting)
        #expect(brightness.sets.isEmpty)
    }

    @MainActor
    @Test("A refused probe makes brightness unavailable until restart; its marker closes")
    func probeFails() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let brightness = Brightness()
        brightness.setFails = true
        let probe = probe(brightness, recorder)
        _ = probe.noteKey(2, .down)
        let token = try #require(probe.noteKey(2, .up))
        #expect(probe.run(token: token) == .failed)
        #expect(recorder.markers.open.isEmpty)
        _ = probe.noteKey(2, .down)
        let again = try #require(probe.noteKey(2, .up))
        #expect(probe.run(token: again) == .failed, "Not tried again")
        #expect(brightness.sets.count == 1)
    }

    @MainActor
    @Test("With no built-in display (clamshell), the probe writes nothing")
    func probeWithoutBuiltIn() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let brightness = Brightness()
        let probe = probe(brightness, recorder, builtIn: nil)
        _ = probe.noteKey(2, .down)
        #expect(probe.noteKey(2, .up) == nil, "Nothing arms with no built-in target")
        #expect(brightness.sets.isEmpty)
    }

    @MainActor
    @Test("The probe writes only to the target its key was pressed on: another key's up, a key on another target, or a target change before the run arm nothing")
    func probeKeepsItsTarget() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let brightness = Brightness()
        let target = LockedDisplay(1)
        let probe = HUDBrightnessProbe(brightness: brightness.interface, marker: recorder.context.callMarker("brightness"), builtInDisplay: { target.value })
        _ = probe.noteKey(2, .down)
        #expect(probe.noteKey(3, .up) == nil, "The other key's up")
        _ = probe.noteKey(2, .down)
        target.value = 2
        #expect(probe.noteKey(2, .up) == nil, "Pressed on one target, released on another")
        _ = probe.noteKey(2, .down)
        let token = try #require(probe.noteKey(2, .up))
        target.value = 3
        #expect(probe.run(token: token) == .waiting, "The target changed with no signal")
        #expect(brightness.sets.isEmpty)
    }

    @MainActor
    @Test("A brightness key through the core while the probe's marker is still being stored stops the write-back")
    func keyWhileTheMarkerBegins() throws {
        let brightness = Brightness()
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let marker = NotchCallMarker(begin: {
            entered.signal()
            release.wait()
        }, end: { /* Nothing stored. */ })
        let probe = HUDBrightnessProbe(brightness: brightness.interface, marker: marker, builtInDisplay: { 1 })
        let store = Self.store()
        store.update { $0.enabled = [.volume] }
        let core = HUDTapCore(store: store, writer: Self.idleWriter(), secureInput: { false }) { keyType, phase in
            _ = probe.noteKey(keyType, phase)
        }
        #expect(!core.handle(HUDKeyEvent(keyType: 2, phase: .down, time: Self.start)))
        #expect(!core.handle(HUDKeyEvent(keyType: 2, phase: .up, time: Self.start)))
        // The core already noted the press; arm the probe the way the controller's token does.
        _ = probe.noteKey(2, .down)
        let token = try #require(probe.noteKey(2, .up))
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            _ = probe.run(token: token)
            done.signal()
        }
        entered.wait()
        // The marker's store is synchronizing; a newer brightness key arrives on the tap's thread.
        #expect(!core.handle(HUDKeyEvent(keyType: 3, phase: .down, time: Self.start)))
        release.signal()
        done.wait()
        #expect(brightness.sets.isEmpty, "No Set after a newer key")
        #expect(probe.current == .waiting)
    }

    @MainActor
    @Test("The first changing Set is marked and closes its marker whether it wrote or failed; later Sets aren't marked")
    func firstChangeMarker() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let marker = HUDFirstChangeMarker(marker: recorder.context.callMarker("brightness"))
        let unchanged = marker.around(changes: false) { (true, true) }
        #expect(unchanged)
        #expect(recorder.markers.events.isEmpty, "A Set that changes nothing isn't the first change")
        let failed = marker.around(changes: true) {
            #expect(recorder.markers.open == ["brightness"])
            return (false, true)
        }
        #expect(!failed)
        #expect(recorder.markers.open.isEmpty, "Closed though it failed")
        _ = marker.around(changes: true) { (true, true) }
        #expect(recorder.markers.events.count == 2, "Only the first was marked")
    }

    @MainActor
    @Test("A Set in flight keeps its marker until it returns")
    func markerHeldThroughTheSet() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let marker = HUDFirstChangeMarker(marker: recorder.context.callMarker("brightness"))
        let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            _ = marker.around(changes: true) {
                started.signal()
                release.wait()
                return (true, true)
            }
            done.signal()
        }
        started.wait()
        // Nothing closes a marker around a Set in flight.
        #expect(recorder.markers.open == ["brightness"])
        release.signal()
        done.wait()
        #expect(recorder.markers.open.isEmpty)
    }
}

/// A display ID set on one thread and read on another.
final class LockedDisplay: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: CGDirectDisplayID?

    init(_ value: CGDirectDisplayID?) {
        stored = value
    }

    var value: CGDirectDisplayID? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
