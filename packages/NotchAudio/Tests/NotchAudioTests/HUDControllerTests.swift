//
//  HUDControllerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreAudio
import Foundation
@testable import NotchAudio
import NotchCoreUI
import NotchModuleTestSupport
import Synchronization
import Testing

/// A tap that only records what the controller asked of it.
private final class FakeTap: HUDTapping, @unchecked Sendable {
    let lock = NSLock()
    var starts = 0
    var stops = 0
    var reenables = 0

    func start(ready: @escaping @Sendable (Bool) -> Void) {
        lock.withLock { starts += 1 }
        ready(true)
    }

    func stop() {
        lock.withLock { stops += 1 }
    }

    func reenable() {
        lock.withLock { reenables += 1 }
    }
}

/// The controller's lifecycle with the system stood in for: the tap, the timer, permissions and stop.
@MainActor
@Suite("HUD controller", .serialized)
struct HUDControllerTests {
    private final class Made {
        var taps: [FakeTap] = []
        /// Kept alive as long as the controller using it.
        let fake = FakeHost()
    }

    private func controller(
        _ recorder: ContextRecorder,
        verification: HUDVerification = HUDVerification(volume: true, brightness: false),
        made: Made = Made(),
        appNotifications: NotificationCenter = NotificationCenter(),
        systemNotifications: NotificationCenter = NotificationCenter(),
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) -> HUDController {
        var parts = HUDControllerParts()
        parts.appNotifications = appNotifications
        parts.systemNotifications = systemNotifications
        parts.loadBrightness = { nil }
        parts.secureInput = { false }
        parts.feedbackOn = { false }
        parts.session = HUDSessionState { true }
        parts.makeTap = { _, _, _ in
            let tap = FakeTap()
            made.taps.append(tap)
            return tap
        }
        return HUDController(
            context: recorder.context,
            host: made.fake.host,
            settings: HUDSettings(defaults: recorder.context.defaults),
            verification: verification,
            volumeSystem: FakeOutputSystem(),
            parts: parts,
            now: now
        )
    }

    private func granted(_ permission: NotchPermission) -> NotchPermissionStatus {
        permission == .accessibility || permission == .inputMonitoring ? .granted : .notAsked
    }

    @Test("The refresh timer runs only while the tap exists: not with the parts unverified, nor without permission")
    func timerFollowsTheTap() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: granted)
        defer { recorder.tearDown() }
        let made = Made()
        let running = controller(recorder, made: made)
        running.start()
        #expect(made.taps.count == 1)
        #expect(running.keeper.isTimerRunning)
        running.stop()
        #expect(!running.keeper.isTimerRunning)
        #expect(made.taps.first?.stops == 1)
        let unverified = controller(recorder, verification: HUDVerification(volume: false, brightness: false), made: made)
        unverified.start()
        defer { unverified.stop() }
        #expect(made.taps.count == 1, "No tap")
        #expect(!unverified.keeper.isTimerRunning)
        let denied = try ContextRecorder(module: "huds")
        defer { denied.tearDown() }
        let withoutPermission = controller(denied, made: made)
        withoutPermission.start()
        defer { withoutPermission.stop() }
        #expect(made.taps.count == 1)
        #expect(!withoutPermission.keeper.isTimerRunning)
        #expect(withoutPermission.blockedReason != nil)
    }

    @Test("A permission lost mid-session flips the snapshot, removes the tap and the timer, and says why")
    func permissionLoss() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: granted)
        defer { recorder.tearDown() }
        let made = Made()
        let controller = controller(recorder, made: made)
        controller.start()
        defer { controller.stop() }
        #expect(controller.store.snapshot.permissionsGranted)
        recorder.permissionStatus = { _ in .denied }
        controller.keeper.refresh()
        #expect(!controller.store.snapshot.permissionsGranted)
        #expect(made.taps.first?.stops == 1)
        #expect(controller.tap == nil)
        #expect(!controller.keeper.isTimerRunning)
        #expect(controller.blockedReason != nil)
    }

    @Test("The app's word that Accessibility is gone stands the tap down at once, not at the next 20 s refresh")
    func trustLostSignal() async throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: granted)
        defer { recorder.tearDown() }
        let made = Made()
        let app = NotificationCenter(), system = NotificationCenter()
        let controller = controller(recorder, made: made, appNotifications: app, systemNotifications: system)
        controller.start()
        defer { controller.stop() }
        #expect(controller.tap != nil)
        recorder.permissionStatus = { _ in .denied }
        system.post(name: AccessibilityTrustSignal.lost, object: nil)
        #expect(controller.tap != nil, "The system center cannot send the app's private signal")
        app.post(name: AccessibilityTrustSignal.lost, object: nil)
        for _ in 0 ..< 100 where controller.tap != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.tap == nil)
        #expect(made.taps.first?.stops == 1)
        #expect(!controller.store.snapshot.permissionsGranted)
    }

    @Test("macOS's Accessibility list changing re-reads the permissions after the settle: still granted keeps the tap, gone drops it")
    func systemListChangeRereads() async throws {
        var reads = 0
        let recorder = try ContextRecorder(module: "huds", permissionStatus: granted)
        defer { recorder.tearDown() }
        let made = Made(), system = NotificationCenter()
        let controller = controller(recorder, made: made, systemNotifications: system)
        controller.start()
        defer { controller.stop() }
        recorder.permissionStatus = { permission in reads += 1; return self.granted(permission) }
        system.post(name: AccessibilityTrustSignal.systemListChanged, object: nil)
        for _ in 0 ..< 200 where reads == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(reads > 0, "re-read, not stopped outright")
        #expect(controller.tap != nil)
        #expect(made.taps.first?.stops == 0)
        recorder.permissionStatus = { _ in .denied }
        system.post(name: AccessibilityTrustSignal.systemListChanged, object: nil)
        for _ in 0 ..< 200 where controller.tap != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.tap == nil)
    }

    @Test("Once Accessibility is back, the next re-read makes the media-key tap again")
    func regainRestartsTheTap() async throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: granted)
        defer { recorder.tearDown() }
        let made = Made(), system = NotificationCenter()
        let controller = controller(recorder, made: made, systemNotifications: system)
        controller.start()
        defer { controller.stop() }
        recorder.permissionStatus = { _ in .denied }
        controller.permissionsMayHaveChanged()
        #expect(controller.tap == nil)
        recorder.permissionStatus = granted
        system.post(name: AccessibilityTrustSignal.systemListChanged, object: nil)
        for _ in 0 ..< 200 where controller.tap == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.tap != nil)
        #expect(made.taps.count == 2, "a fresh tap")
        #expect(controller.store.snapshot.permissionsGranted)
    }

    @Test("A timeout re-enables the tap once; a second within a minute pauses the HUDs until Resume")
    func timeoutsThenResume() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: granted)
        defer { recorder.tearDown() }
        let made = Made()
        let controller = controller(recorder, made: made)
        controller.start()
        defer { controller.stop() }
        controller.tapDisabled(.timeout)
        #expect(made.taps.first?.reenables == 1)
        #expect(!controller.isPaused)
        controller.tapDisabled(.timeout)
        #expect(controller.isPaused)
        #expect(controller.tap == nil)
        #expect(!controller.keeper.isTimerRunning)
        controller.resume()
        #expect(!controller.isPaused)
        #expect(made.taps.count == 2, "A fresh tap")
        #expect(controller.keeper.isTimerRunning)
    }

    @Test("Stopping leaves nothing alive: no writer, core or tap, however many times the module is toggled")
    func stopLeavesNothing() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: granted)
        defer { recorder.tearDown() }
        weak var writer: HUDWriter?
        weak var core: HUDTapCore?
        for _ in 1 ... 3 {
            let made = Made()
            let controller = controller(recorder, made: made)
            controller.start()
            writer = controller.writer
            core = controller.core
            #expect(writer != nil)
            controller.stop()
            #expect(controller.writer == nil && controller.core == nil && controller.tap == nil)
            controller.syncParts()
            #expect(made.taps.count == 1, "No tap after stop")
            FakeOutputSystem.drain(controller.volumeSystem)
        }
        #expect(writer == nil, "No retain cycle keeps the writer")
        #expect(core == nil)
    }

    @Test("The main run loop observer stamps the main actor's busy time")
    func runLoopStamps() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: granted)
        defer { recorder.tearDown() }
        let made = Made()
        let controller = controller(recorder, made: made)
        controller.start()
        defer { controller.stop() }
        #expect(controller.store.snapshot.liveness.mainBusySince == nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        #expect(controller.store.snapshot.liveness.mainBusySince != nil, "Awake after waiting")
    }
}

/// An output whose level can't be read.
private final class UnreadableOutput: AudioOutputSystem, @unchecked Sendable {
    let queue = DispatchQueue(label: "test.hud-unreadable")

    func state() -> AudioOutputState {
        let device = AudioOutputDevice(id: 1, name: "Test", kind: .builtInSpeakers)
        return AudioOutputState(outputs: [device], current: device, volume: volumeState(of: 1))
    }

    func volumeState(of _: AudioObjectID) -> AudioOutputVolumeState {
        AudioOutputVolumeState(level: nil, canSet: true, isMuted: false, canSetMute: true)
    }

    func setDefaultOutput(_: AudioObjectID) -> Bool { false }
    func setVolume(_: Float, of _: AudioObjectID) -> Bool { false }
    func setMuted(_: Bool, of _: AudioObjectID) -> Bool { false }
    func observe(onChange _: @escaping @Sendable (AudioOutputChange) -> Void) { /* Nothing changes. */ }
    func watch(device _: AudioObjectID?) { /* Nothing to watch. */ }
    func stopObserving() { /* Nothing to stop. */ }
}

/// Brightness whose Get can be held, recording each Set.
private final class HeldBrightness: @unchecked Sendable {
    let lock = NSLock()
    var sets = 0
    var holdGet = false
    let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)

    var interface: DisplayBrightness {
        DisplayBrightness(
            get: { _ in
                if self.lock.withLock({ self.holdGet }) {
                    self.entered.signal()
                    self.release.wait()
                }
                return 0.4
            },
            set: { _, _ in
                self.lock.withLock { self.sets += 1 }
                return true
            }
        )
    }
}

extension HUDControllerTests {
    @Test("A volume read that fails from idle shows the real presenter's \"couldn't change\" on the admitted Surface, with no HUD up before")
    func readFailureFromIdle() async throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: granted)
        defer { recorder.tearDown() }
        let made = Made()
        made.fake.placed = false
        var parts = HUDControllerParts()
        parts.session = HUDSessionState { true }
        parts.secureInput = { false }
        parts.feedbackOn = { false }
        parts.makeTap = { _, _, _ in FakeTap() }
        let controller = HUDController(
            context: recorder.context, host: made.fake.host, settings: HUDSettings(defaults: recorder.context.defaults),
            verification: HUDVerification(volume: true, brightness: false), volumeSystem: UnreadableOutput(), parts: parts
        )
        controller.start()
        defer { controller.stop() }
        controller.keeper.refresh()
        controller.store.update { $0.volume = HUDVolumeCapability(canSet: true, canSetMute: true, isMuted: false) }
        let core = try #require(controller.core)
        #expect(core.handle(HUDKeyEvent(keyType: 0, phase: .down, time: .now)))
        for _ in 0 ..< 50 where !controller.presenter.model.failed {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.presenter.model.failed)
        #expect(controller.presenter.model.level == nil, "No level known: indeterminate")
        #expect(recorder.published.last?.hudSurface == "notch-1")
    }

    @Test("A brightness key on the tap's thread during the probe's Get stops the write-back, with main delivery still pending")
    func probeKeyOnTheTapThread() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: granted)
        defer { recorder.tearDown() }
        let brightness = HeldBrightness()
        var parts = HUDControllerParts()
        parts.loadBrightness = { brightness.interface }
        parts.builtInDisplay = { 1 }
        parts.session = HUDSessionState { true }
        parts.secureInput = { false }
        parts.makeTap = { _, _, _ in FakeTap() }
        let made = Made()
        let controller = HUDController(
            context: recorder.context, host: made.fake.host, settings: HUDSettings(defaults: recorder.context.defaults),
            verification: HUDVerification(volume: false, brightness: true), volumeSystem: FakeOutputSystem(), parts: parts
        )
        controller.start()
        defer { controller.stop() }
        let probe = try #require(controller.probe)
        let core = try #require(controller.core)
        // The first press passes to macOS and arms the probe.
        #expect(!core.handle(HUDKeyEvent(keyType: 2, phase: .down, time: .now)))
        #expect(!core.handle(HUDKeyEvent(keyType: 2, phase: .up, time: .now)))
        let token = probe.noteKey(2, .down).map { _ in 0 } ?? probe.noteKey(2, .up)
        let armed = try #require(token)
        brightness.lock.withLock { brightness.holdGet = true }
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            _ = probe.run(token: armed)
            done.signal()
        }
        brightness.entered.wait()
        // Without yielding to main: the tap's call alone moves the token.
        #expect(!core.handle(HUDKeyEvent(keyType: 3, phase: .down, time: .now)))
        brightness.release.signal()
        done.wait()
        #expect(brightness.sets == 0, "No write-back after a newer key")
    }

    @Test("Each controller's brightness marker is its own, so an old Set returning after a restart can't clear the new one's")
    func markersPerController() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: granted)
        defer { recorder.tearDown() }
        let first = controller(recorder), second = controller(recorder)
        #expect(first.markerName != second.markerName)
        let old = HUDFirstChangeMarker(marker: recorder.context.callMarker(first.markerName))
        let new = HUDFirstChangeMarker(marker: recorder.context.callMarker(second.markerName))
        let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        first.start()
        DispatchQueue.global().async {
            _ = old.around(changes: true) {
                started.signal()
                release.wait()
                return (true, true)
            }
            done.signal()
        }
        started.wait()
        // A real stop, then a restart whose own first change is in flight.
        first.stop()
        #expect(recorder.markers.open == [first.markerName], "The old Set's marker stays until it returns")
        second.start()
        defer { second.stop() }
        let newStarted = DispatchSemaphore(value: 0), newRelease = DispatchSemaphore(value: 0), newDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            _ = new.around(changes: true) {
                newStarted.signal()
                newRelease.wait()
                return (true, true)
            }
            newDone.signal()
        }
        newStarted.wait()
        release.signal()
        done.wait()
        #expect(recorder.markers.open == [second.markerName], "The new Set's marker survives the old one's return")
        newRelease.signal()
        newDone.wait()
    }

    @Test("A down while the previous HUD request is unanswered passes, with the real bridge's body still waiting on main")
    func secondDownWaitsForTheAcknowledgement() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: granted)
        defer { recorder.tearDown() }
        let made = Made()
        let now = ContinuousClock.now
        let controller = controller(recorder, made: made, now: { now })
        controller.start()
        defer { controller.stop() }
        FakeOutputSystem.drain(controller.volumeSystem)
        controller.keeper.setTimer(running: true)
        controller.keeper.refresh()
        #expect(HUDTakeRule.step(for: .soundUp, flags: 0, snapshot: controller.store.snapshot, secureInput: false, now: now) == .plain)
        let asked = DispatchSemaphore(value: 0)
        let expire = DispatchSemaphore(value: 0)
        let bridge = HUDMainBridge { _, _ in
            asked.signal()
            _ = expire.wait(timeout: .now() + .seconds(10))
        }
        let host = controller.writerHost(HUDCoreRef(), bridge: bridge)
        let presentation = HUDPresentation(request: 1, part: .volume, level: HUDLevel(value: 0.5), surface: "notch-1", generation: controller.keeper.generation)
        let result = Mutex<HUDPresentOutcome?>(nil)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            let answer = host.present(presentation, now + HUDLiveness.window)
            result.withLock { $0 = answer }
            done.signal()
        }
        // The bridge signals only once the request is pending and its body is queued on main.
        try #require(asked.wait(timeout: .now() + .seconds(10)) == .success)
        let snapshot = controller.store.snapshot
        #expect(snapshot.liveness.presenterPending?.request == 1)
        #expect(HUDTakeRule.step(for: .soundUp, flags: 0, snapshot: snapshot, secureInput: false, now: now) == nil)
        expire.signal()
        try #require(done.wait(timeout: .now() + .seconds(10)) == .success)
        #expect(result.withLock { $0 } == .noAnswer)
        #expect(controller.store.snapshot.liveness.presenterPending == nil)
    }

    @Test("The production bridge abandons an unanswered request and skips its body when main resumes")
    func unansweredRequestExpires() async {
        let pending = DispatchQueue(label: "test.hud-pending", target: .main)
        let called = Mutex(false)
        pending.suspend()
        // If the bridge ever waits indefinitely, let the queued body unblock it and fail the test.
        let watchdog = Task.detached {
            do { try await Task.sleep(for: .seconds(5)) } catch { return false }
            pending.resume()
            return true
        }
        let (answer, elapsed) = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let start = ContinuousClock.now
                let reply = HUDMainBridge().ask(until: start + HUDLiveness.window, now: { start }, onMain: pending) {
                    called.withLock { $0 = true }
                }
                watchdog.cancel()
                continuation.resume(returning: (reply, start.duration(to: .now)))
            }
        }
        guard !(await watchdog.value) else {
            Issue.record("The bridge did not enforce its deadline")
            return
        }
        pending.resume()
        await withCheckedContinuation { continuation in pending.async { continuation.resume() } }
        #expect(elapsed >= HUDLiveness.window)
        #expect(!called.withLock { $0 })
        guard case .noAnswer = answer else {
            Issue.record("A HUD request that never started must expire without an answer")
            return
        }
    }
}

extension FakeOutputSystem {
    /// Waits for everything queued on a system's queue.
    static func drain(_ system: any AudioOutputSystem) {
        system.queue.sync { /* Drained. */ }
    }
}
