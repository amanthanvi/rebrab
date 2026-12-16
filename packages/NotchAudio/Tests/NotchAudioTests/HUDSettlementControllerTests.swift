//
//  HUDSettlementControllerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
@testable import NotchAudio
import NotchCoreUI
import NotchModuleTestSupport
import Synchronization
import Testing

/// Brightness that records each Set and can fail its Get.
final class ScriptedBrightness: @unchecked Sendable {
    let lock = NSLock()
    var value: Float = 0.4
    var sets: [Float] = []
    var getFails = false

    var interface: DisplayBrightness {
        DisplayBrightness(
            get: { _ in self.lock.withLock { self.getFails ? nil : self.value } },
            set: { _, value in
                self.lock.withLock {
                    self.sets.append(value)
                    self.value = value
                    return true
                }
            }
        )
    }
}

/// A tap that says at once whether it was made.
private final class ReadyTap: HUDTapping, @unchecked Sendable {
    let made: Bool

    init(made: Bool) {
        self.made = made
    }

    func start(ready: @escaping @Sendable (Bool) -> Void) {
        ready(made)
    }

    func stop() { /* Nothing to remove. */ }
    func reenable() { /* Nothing to re-enable. */ }
}

/// A controller with the system stood in for: a scripted output, scripted brightness on display 1,
/// the Island admitting "notch-1", and Quiet the notch off.
@MainActor
private final class Rig {
    let recorder: ContextRecorder
    let fake = FakeHost()
    let output = ScriptedOutput()
    let brightness = ScriptedBrightness()
    let settings: HUDSettings
    let controller: HUDController
    let advance: (Duration) -> Void
    let setSecure: (Bool) -> Void
    let askedPresenter = DispatchSemaphore(value: 0)

    init(volume: Bool = true, brightness on: Bool = false, tapMade: Bool = true) throws {
        let clock = Mutex(ContinuousClock.now)
        advance = { duration in clock.withLock { $0 += duration } }
        recorder = try ContextRecorder(module: "huds", permissionStatus: { $0 == .accessibility || $0 == .inputMonitoring ? .granted : .notAsked })
        settings = HUDSettings(defaults: recorder.context.defaults)
        var parts = HUDControllerParts()
        // Only advance() spends the press's 250 ms. The wall clock guards against a deadlock.
        parts.mainBridge.waitForAnswer = { [askedPresenter] done, _ in
            askedPresenter.signal()
            if done.wait(timeout: .now() + .seconds(10)) == .timedOut {
                Issue.record("The main actor never answered the HUD request")
            }
        }
        parts.appNotifications = NotificationCenter()
        parts.systemNotifications = NotificationCenter()
        parts.loadBrightness = { [brightness] in brightness.interface }
        parts.builtInDisplay = { 1 }
        parts.isBuiltIn = { $0 == 1 }
        parts.session = HUDSessionState { true }
        let secure = Mutex(false)
        setSecure = { value in secure.withLock { $0 = value } }
        parts.secureInput = { secure.withLock { $0 } }
        parts.feedbackOn = { false }
        parts.makeTap = { _, _, _ in ReadyTap(made: tapMade) }
        controller = HUDController(
            context: recorder.context, host: fake.host, settings: settings,
            verification: HUDVerification(volume: volume, brightness: on), volumeSystem: output, parts: parts,
            now: { clock.withLock { $0 } }
        )
    }

    /// Started, admitted, and the output's capability read.
    func start() {
        controller.start()
        FakeOutputSystem.drain(output)
        controller.keeper.refresh()
    }

    /// The probe run to success, so brightness is taken.
    func probeSucceeded() throws {
        let probe = try #require(controller.probe)
        _ = probe.noteKey(2, .down)
        let token = try #require(probe.noteKey(2, .up))
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            _ = probe.run(token: token)
            done.signal()
        }
        done.wait()
        #expect(probe.current == .succeeded)
        controller.syncParts()
        controller.keeper.refresh()
    }

    func tearDown() {
        controller.stop()
        recorder.tearDown()
    }

    /// Let the presenter run on main while the writer reaches the scripted read or write.
    func withHeldCall<T>(_ body: () -> T) async throws -> T {
        defer { output.release.signal() }
        let entered = await withCheckedContinuation { continuation in
            DispatchQueue.global().async { [output] in
                continuation.resume(returning: output.entered.wait(timeout: .now() + .seconds(10)) == .success)
            }
        }
        try #require(entered, "The writer must reach the held call")
        return body()
    }

    /// The writer queues its presenter updates before it leaves the output queue.
    func drainWriter() async {
        await withCheckedContinuation { continuation in
            output.queue.async { DispatchQueue.main.async { continuation.resume() } }
        }
    }

    var volumeSets: [Float] {
        output.lock.withLock { output.volumeSets }
    }

    func taken(_ key: HUDKey, _ phase: HUDKeyEvent.Phase) -> Bool {
        controller.core?.handle(HUDKeyEvent(keyType: key.rawValue, phase: phase, time: controller.now())) == true
    }

    /// Keep the main actor occupied just until the writer has queued its question.
    func untilPresenterQueued() -> Bool {
        askedPresenter.wait(timeout: .now() + .seconds(2)) == .success
    }
}

extension HUDSettlementControllerTests {
    @Test("Secure Input passes an interrupted press through release and cancels its blocked write", arguments: [HUDKeyEvent.Phase.repeat, .up, .down])
    func secureHeldPress(_ phase: HUDKeyEvent.Phase) async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.start()
        let calls = rig.output.lock.withLock { rig.output.volumeStateCalls }
        rig.output.configure { $0.holdVolumeStateAt = calls + 2 }
        try #require(rig.taken(.soundUp, .down))
        try await rig.withHeldCall {
            rig.setSecure(true)
            #expect(!rig.taken(.soundUp, phase))
            rig.setSecure(false)
            if phase != .up {
                #expect(!rig.taken(.soundUp, .down), "A duplicate down still belongs to the passed press")
                #expect(!rig.taken(.soundUp, .repeat))
                #expect(!rig.taken(.soundUp, .up))
            }
        }
        await rig.drainWriter()
        #expect(rig.volumeSets.isEmpty)
        #expect(rig.controller.writer?.trackedPresses == 0)
        #expect(rig.controller.core?.heldAdmissions == 0)
        #expect(rig.taken(.soundUp, .down))
        _ = rig.taken(.soundUp, .up)
        await rig.drainWriter()
        #expect(rig.volumeSets.count == 1, "Only a fresh key may write after Secure Input")
    }

    @Test("The writer rechecks Secure Input during both samples even with no further event", arguments: [1, 2])
    func secureDuringRead(sample: Int) async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.start()
        let calls = rig.output.lock.withLock { rig.output.volumeStateCalls }
        rig.output.configure { $0.holdVolumeStateAt = calls + sample }
        try #require(rig.taken(.soundUp, .down))
        let published = try await rig.withHeldCall {
            rig.setSecure(true)
            return rig.recorder.published.count
        }
        await rig.drainWriter()
        #expect(rig.volumeSets.isEmpty)
        #expect(rig.recorder.published.count == published)
        rig.setSecure(false)
        #expect(!rig.taken(.soundUp, .repeat))
        #expect(!rig.taken(.soundUp, .up))
        await rig.drainWriter()
        #expect(rig.volumeSets.isEmpty)
        #expect(rig.controller.writer?.trackedPresses == 0)
    }

    @Test("A waiting presentation cannot publish after Secure Input starts, even if it already ended", arguments: [true, false])
    func secureBeforePresentation(reopened: Bool) async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.start()
        try #require(rig.taken(.soundUp, .down))
        try #require(rig.untilPresenterQueued())
        rig.setSecure(true)
        if reopened {
            #expect(!rig.taken(.mute, .down))
            rig.setSecure(false)
        }
        await rig.drainWriter()
        rig.setSecure(false)
        #expect(rig.recorder.published.isEmpty)
        #expect(rig.volumeSets.isEmpty)
        #expect(!rig.taken(.soundUp, .up))
        #expect(rig.controller.writer?.trackedPresses == 0)
    }

    @Test("Secure Input beginning during the probe read prevents even a same-level write")
    func secureProbeDuringRead() throws {
        let secure = Mutex(false)
        let brightness = DisplayBrightness(get: { _ in
            secure.withLock { $0 = true }
            return 0.5
        }, set: { _, _ in
            Issue.record("A protected read must never lead to a Set")
            return true
        })
        let probe = HUDBrightnessProbe(brightness: brightness, marker: .none, secureInput: { secure.withLock { $0 } }, builtInDisplay: { 1 })
        _ = probe.noteKey(2, .down)
        let token = try #require(probe.noteKey(2, .up))
        #expect(probe.run(token: token) == .waiting)
        #expect(!probe.isCurrent(token))
    }

    @Test("An unrelated key during Secure Input retires released and held presses queued on the audio thread")
    func securePendingPresses() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.start()
        let parked = DispatchSemaphore(value: 0)
        rig.output.queue.async { parked.wait() }
        #expect(rig.taken(.soundUp, .down))
        #expect(rig.taken(.soundUp, .up))
        #expect(rig.taken(.soundDown, .down))
        rig.setSecure(true)
        #expect(!rig.taken(.keyboardUp, .down))
        rig.setSecure(false)
        parked.signal()
        await rig.drainWriter()
        #expect(!rig.taken(.soundDown, .up))
        #expect(rig.volumeSets.isEmpty)
        #expect(rig.recorder.published.isEmpty)
        #expect(rig.controller.writer?.trackedPresses == 0)
    }

    @Test("Secure Input invalidates a pending same-level probe", arguments: [true, false])
    func secureProbe(event: Bool) async throws {
        let rig = try Rig(brightness: true)
        defer { rig.tearDown() }
        rig.start()
        try #require(rig.taken(.soundDown, .down))
        await rig.drainWriter()
        #expect(rig.volumeSets.count == 1)
        let probe = try #require(rig.controller.probe)
        _ = probe.noteKey(2, .down)
        let token = try #require(probe.noteKey(2, .up))
        rig.setSecure(true)
        if event {
            #expect(!rig.taken(.soundUp, .down))
            rig.setSecure(false)
        }
        #expect(probe.run(token: token) == .waiting)
        rig.setSecure(false)
        #expect(probe.run(token: token) == .waiting)
        #expect(rig.brightness.lock.withLock { rig.brightness.sets.isEmpty })
        #expect(!rig.taken(.soundDown, .repeat), "A probe detecting Secure Input must retire other held keys too")
        #expect(!rig.taken(.soundDown, .up))
        await rig.drainWriter()
        #expect(rig.volumeSets.count == 1)
    }
}

@MainActor
@Suite("HUD settlement: controller", .serialized)
struct HUDSettlementControllerTests {
    @Test("A failed Set blocks a queued press, but a stalled writer passes the keys to macOS", arguments: [false, true])
    func secondDownAfterAFailedSet(stalled: Bool) async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.start()
        rig.output.configure {
            $0.setVolumeSucceeds = false
            $0.holdSetVolume = true
        }
        let core = try #require(rig.controller.core)
        try #require(core.handle(HUDKeyEvent(keyType: 0, phase: .down, time: rig.controller.now())))
        try await rig.withHeldCall {
            let live = rig.controller.store.snapshot.liveness
            #expect(live.presenterPending == nil)
            #expect(live.writerOldestPending == rig.controller.now())
            // Advance only the writer's age. A run-loop stamp would also simulate a busy main actor.
            rig.controller.store.update { $0.liveness.mainBusySince = nil }
            rig.advance(stalled ? HUDLiveness.window : .milliseconds(20))
            let now = rig.controller.now()
            #expect(core.handle(HUDKeyEvent(keyType: 0, phase: .up, time: now)) == !stalled)
            #expect(core.handle(HUDKeyEvent(keyType: 1, phase: .down, time: now)) == !stalled)
        }
        await rig.drainWriter()
        #expect(rig.controller.store.snapshot.liveness.writerOldestPending == nil)
        #expect(rig.volumeSets.count == 1, "Only the first press reached a Set")
        #expect(rig.controller.store.snapshot.failed.contains(.volume) == !stalled)
    }

    @Test("The writer gets the new display's admission before committing there", arguments: [false, true])
    func retargetOnMain(quiet: Bool) async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.start()
        let host = try #require(rig.controller.writer?.host)
        let deadline = rig.controller.now() + HUDLiveness.window
        rig.fake.island = .admitted(surface: "notch-2", generation: 4)
        rig.fake.quiet = quiet
        let target = await withCheckedContinuation { continuation in
            rig.output.queue.async { continuation.resume(returning: host.retarget(2, deadline)) }
        }
        let admission = rig.controller.store.snapshot.admission
        #expect(admission.display == (quiet ? 1 : 2))
        #expect(target == (quiet ? nil : HUDTarget(display: 2, surface: "notch-2", generation: admission.generation)))
    }

    @Test("A read that fails after Quiet the notch came on shows no \"couldn't change\"")
    func failureAfterQuiet() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.start()
        rig.output.configure {
            $0.holdVolumeState = true
            $0.heldLevel = .some(nil)
        }
        let core = try #require(rig.controller.core)
        try #require(core.handle(HUDKeyEvent(keyType: 0, phase: .down, time: rig.controller.now())))
        try await rig.withHeldCall { rig.fake.quiet = true }
        await rig.drainWriter()
        #expect(!rig.controller.presenter.model.failed)
        #expect(rig.recorder.published.isEmpty, "Nothing published where it can't be seen")
    }

    @Test("A stop while a down's final read is held: no Set, and no \"couldn't change\" after it")
    func stopWithADownInFlight() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.start()
        let calls = rig.output.lock.withLock { rig.output.volumeStateCalls }
        rig.output.configure { $0.holdVolumeStateAt = calls + 2 }
        let core = try #require(rig.controller.core)
        try #require(core.handle(HUDKeyEvent(keyType: 0, phase: .down, time: rig.controller.now())))
        let published = try await rig.withHeldCall {
            let count = rig.recorder.published.count
            rig.controller.stop()
            return count
        }
        await rig.drainWriter()
        #expect(rig.volumeSets.isEmpty)
        #expect(rig.recorder.published.count == published, "Nothing published after the stop")
        #expect(!rig.controller.presenter.model.failed)
    }

    @Test("A device change leaves a brightness press queued behind its callback: it still runs")
    func deviceChangeLeavesQueuedBrightness() async throws {
        let rig = try Rig(volume: true, brightness: true)
        defer { rig.tearDown() }
        rig.start()
        try rig.probeSucceeded()
        let probeSets = rig.brightness.lock.withLock { rig.brightness.sets.count }
        let core = try #require(rig.controller.core)
        let parked = DispatchSemaphore(value: 0)
        rig.output.queue.async { parked.wait() }
        // The output's real device-change callback queues first, then the brightness down.
        rig.output.send(.devices)
        #expect(core.handle(HUDKeyEvent(keyType: 2, phase: .down, time: rig.controller.now())))
        parked.signal()
        await rig.drainWriter()
        #expect(rig.brightness.lock.withLock { rig.brightness.sets.count } == probeSets + 1, "One brightness Set")
        #expect(core.handle(HUDKeyEvent(keyType: 2, phase: .up, time: rig.controller.now())), "The hold is still live")
    }

    @Test("A brightness read that fails from idle shows the real presenter's \"couldn't change\" with the level the probe read")
    func brightnessReadFailureFromIdle() async throws {
        let rig = try Rig(volume: false, brightness: true)
        defer { rig.tearDown() }
        rig.start()
        try rig.probeSucceeded()
        #expect(rig.controller.store.snapshot.lastKnown[.brightness] == HUDLevel(value: 0.4), "The probe's read is kept")
        rig.brightness.lock.withLock { rig.brightness.getFails = true }
        let core = try #require(rig.controller.core)
        #expect(core.handle(HUDKeyEvent(keyType: 2, phase: .down, time: rig.controller.now())))
        await rig.drainWriter()
        #expect(rig.controller.presenter.model.failed)
        #expect(rig.controller.presenter.model.part == .brightness)
        #expect(rig.controller.presenter.model.level == HUDLevel(value: 0.4))
        #expect(rig.recorder.published.last?.hudSurface == "notch-1")
    }

    @Test("Volume failed on the writer's queue stays failed through a syncParts() already queued on main; the next down passes")
    func failedThroughAQueuedSync() async throws {
        let rig = try Rig()
        defer { rig.tearDown() }
        rig.start()
        let controller = rig.controller
        DispatchQueue.main.async { MainActor.assumeIsolated { controller.syncParts() } }
        let host = try #require(controller.writer?.host)
        DispatchQueue.global().sync { host.partStopped(.volume, .fail) }
        await rig.drainWriter()
        #expect(controller.store.snapshot.failed.contains(.volume))
        let core = try #require(controller.core)
        #expect(!core.handle(HUDKeyEvent(keyType: 0, phase: .down, time: controller.now())))
    }

    @Test("A tap the system refuses goes, with the refresh timer; the main actor never waited for it")
    func refusedTap() async throws {
        let rig = try Rig(tapMade: false)
        defer { rig.tearDown() }
        rig.controller.start()
        #expect(rig.controller.tap != nil, "There from the start")
        await rig.drainWriter()
        #expect(rig.controller.tap == nil)
        #expect(!rig.controller.keeper.isTimerRunning)
    }

    @Test("Brightness switched off invalidates a probe on its way")
    func brightnessOffInvalidatesTheProbe() throws {
        let rig = try Rig(volume: true, brightness: true)
        defer { rig.tearDown() }
        rig.start()
        let probe = try #require(rig.controller.probe)
        _ = probe.noteKey(2, .down)
        let token = try #require(probe.noteKey(2, .up))
        rig.settings.showsBrightness = false
        rig.controller.syncParts()
        #expect(!probe.isCurrent(token))
    }
}

/// The keeper and the session against round 3's settlement.
@MainActor
@Suite("HUD settlement: admission", .serialized)
struct HUDSettlementAdmissionTests {
    private final class Sources {
        var saver = false
        var locked = false
    }

    private func keeper(_ fake: FakeHost, _ sources: Sources, store: HUDSnapshotStore) -> (HUDAdmissionKeeper, HUDSessionState) {
        let session = HUDSessionState(readSession: { HUDSessionState.Reading(onConsole: true, locked: sources.locked) }, readSaver: { sources.saver })
        let keeper = HUDAdmissionKeeper(store: store, host: fake.host, session: session, isBuiltIn: { _ in true })
        keeper.start()
        keeper.setTimer(running: true)
        return (keeper, session)
    }

    @Test("A screen-saver start notification refuses at once while the source still says no, through incidental refreshes; a missed stop recovers at the next tick")
    func saverLatch() throws {
        let fake = FakeHost(), sources = Sources(), store = HUDSnapshotStore()
        let (keeper, session) = keeper(fake, sources, store: store)
        defer { keeper.stop() }
        #expect(store.snapshot.admission.admits(at: .now))
        session.received(HUDSessionListener.saverStarted)
        #expect(!store.snapshot.admission.admits(at: .now), "Refused at once")
        keeper.refresh()
        #expect(!store.snapshot.admission.admits(at: .now), "Held through an incidental refresh")
        // The stop notification never comes; the source says no saver.
        try #require(keeper.refreshTimer).fire()
        #expect(store.snapshot.admission.admits(at: .now), "The tick reconciled it")
    }

    @Test("A lock notification refuses at once while the session still reads unlocked; a missed unlock recovers at the next tick")
    func lockLatch() throws {
        let fake = FakeHost(), sources = Sources(), store = HUDSnapshotStore()
        let (keeper, session) = keeper(fake, sources, store: store)
        defer { keeper.stop() }
        session.received(HUDSessionListener.locked)
        #expect(!store.snapshot.admission.admits(at: .now))
        keeper.refresh()
        #expect(!store.snapshot.admission.admits(at: .now))
        try #require(keeper.refreshTimer).fire()
        #expect(store.snapshot.admission.admits(at: .now))
    }

    @Test("An invalidation during the Island's read: the outer refresh publishes nothing stale")
    func invalidationDuringTheIslandRead() {
        final class Box {
            var keeper: HUDAdmissionKeeper?
            var reenter = false
            var state = HUDAdmission.admitted(surface: "notch-1", generation: 3)
        }
        let box = Box(), store = HUDSnapshotStore()
        let host = HUDHost(
            islandAdmission: { _ in
                guard box.reenter else { return box.state }
                box.reenter = false
                // The Island's read changes it and calls back in, then returns what it read before.
                box.state = .refused(.trayOpen)
                box.keeper?.invalidate()
                return .admitted(surface: "notch-1", generation: 3)
            },
            isPlaced: { _, _ in true },
            quietState: { false },
            confirmQuiet: { /* Nothing. */ },
            activeDisplay: { 1 },
            observeAdmissionInputs: { _ in { /* Nothing to stop. */ } }
        )
        let keeper = HUDAdmissionKeeper(store: store, host: host, session: HUDSessionState { true })
        box.keeper = keeper
        keeper.start()
        defer { keeper.stop() }
        #expect(store.snapshot.admission.admits(at: .now))
        box.reenter = true
        keeper.refresh()
        #expect(!store.snapshot.admission.admits(at: .now), "The newer, re-entrant refresh stands")
    }

    @Test("A change of the Island's own generation for the same Surface moves the keeper's")
    func islandGenerationMovesTheOutcome() {
        let fake = FakeHost(), store = HUDSnapshotStore()
        let keeper = HUDAdmissionKeeper(store: store, host: fake.host, session: HUDSessionState { true })
        keeper.start()
        defer { keeper.stop() }
        let generation = keeper.generation
        fake.island = .admitted(surface: "notch-1", generation: 4)
        keeper.refresh()
        #expect(keeper.generation == generation + 1)
        keeper.refresh()
        #expect(keeper.generation == generation + 1, "Unchanged again")
    }
}
