//
//  HUDCalibrationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchAudio
import NotchCoreUI
import NotchModuleTestSupport
import SwiftUI
import Synchronization
import Testing

@MainActor
@Suite("Guided replacement")
struct HUDCalibrationTests {
    private let output = HUDRoute(part: .volume, id: 9, dataSource: 12)
    private let display = HUDRoute(part: .brightness, id: 1)

    @Test("Two matching plain steps in opposite directions on one route are required")
    func nativeEvidence() throws {
        let calibration = HUDCalibration()
        let now = ContinuousClock.now
        func sample(_ value: Float, _ key: HUDKey, route: HUDRoute? = nil, time: ContinuousClock.Instant? = nil) {
            calibration.observe(key, reading: .init(route: route ?? output, level: .init(value: value)), at: time ?? now)
        }
        sample(0.5, .soundUp)
        sample(0.5625, .soundUp)
        sample(0.625, .soundUp)
        #expect(calibration.candidate(.volume, at: now) == nil)
        sample(0.5625, .soundDown)
        let guide = try #require(calibration.candidate(.volume, at: now))
        #expect(guide.route == output)
        #expect(calibration.candidate(.volume, at: now + .seconds(61)) == nil)
        sample(0.5, .soundDown, route: HUDRoute(part: .volume, id: 9, dataSource: 99))
        #expect(calibration.candidate(.volume, at: now) == nil)
        sample(0.5, .soundUp)
        sample(0.62, .soundUp)
        sample(0.5, .soundDown)
        #expect(calibration.candidate(.volume, at: now) == nil)
        sample(0.5625, .soundUp, time: now + .seconds(70))
        #expect(calibration.candidate(.volume, at: now + .seconds(70)) == nil)
    }

    @Test("Brightness replacement never writes a dimmer value than the verified range, even during repeats")
    func protectedFloor() throws {
        let calibration = HUDCalibration()
        let now = ContinuousClock.now
        for (key, value) in [(HUDKey.brightnessDown, Float(0.5)), (.brightnessUp, 0.5625), (.brightnessDown, 0.5)] {
            calibration.observe(key, reading: .init(route: display, level: .init(value: value)), at: now)
        }
        let guide = try #require(calibration.candidate(.brightness, at: now))
        #expect(guide.minimum == 0.5)
        let level = HUDLevel(value: 0.5)
        #expect(guide.allows(.brightnessUp, level: level, display: 1))
        #expect(!guide.allows(.brightnessDown, level: level, display: 1))
        #expect(!guide.allows(.brightnessUp, level: level, display: 2))
        #expect(!guide.allows(.brightnessUp, level: nil, display: 1))
        let interface = DisplayBrightness(get: { _ in 0.5 }, set: { _, _ in
            Issue.record("Cannot dim below the confirmed range")
            return false
        })
        let control = HUDBrightnessControl(brightness: interface, firstChange: HUDFirstChangeMarker(marker: .none), isBuiltIn: { _ in true }, guide: guide)
        let result = control.apply(.brightnessDown, step: .plain, from: HUDLevel(value: 0.5625), to: display, claim: { true })
        #expect(result == .cancelled(nil))
    }
}

private final class TrialTap: HUDTapping, Sendable {
    func start(ready: @escaping @Sendable (Bool) -> Void) { ready(true) }
    func stop() {}
    func reenable() {}
}

private final class Hardware: Sendable {
    let brightness = Mutex<Float?>(0.5)
    let writes = Mutex<[Float]>([])
    let feedback = Mutex(false)
}

@MainActor
private final class Trial {
    let recorder: ContextRecorder
    let host = FakeHost()
    let output = FakeOutputSystem()
    let hardware = Hardware()
    let controller: HUDController

    init() throws {
        recorder = try ContextRecorder(module: "huds", permissionStatus: { _ in .granted })
        var parts = HUDControllerParts()
        parts.secureInput = { false }
        parts.appNotifications = NotificationCenter()
        parts.systemNotifications = NotificationCenter()
        parts.session = HUDSessionState { true }
        parts.isBuiltIn = { $0 == 1 }
        parts.builtInDisplay = { 1 }
        parts.feedbackOn = { [hardware] in hardware.feedback.withLock { $0 } }
        parts.auditDelays = [.zero, .zero]
        parts.makeTap = { _, _, _ in TrialTap() }
        parts.loadBrightness = { [hardware] in
            DisplayBrightness(get: { _ in hardware.brightness.withLock { $0 } }, set: { _, level in
                hardware.writes.withLock { $0.append(level) }
                hardware.brightness.withLock { $0 = level }
                return true
            })
        }
        let settings = HUDSettings(defaults: recorder.context.defaults)
        settings.showsSystemLevels = true
        let now = ContinuousClock.now
        controller = HUDController(
            context: recorder.context, host: host.host, settings: settings, verification: .shipped,
            volumeSystem: output, parts: parts, now: { now }
        )
        controller.start()
    }

    func stop() {
        controller.stop()
        recorder.tearDown()
    }

    func handles(_ key: HUDKey, _ phase: HUDKeyEvent.Phase = .down, flags: UInt64 = 0) -> Bool {
        controller.core?.handle(.init(keyType: key.rawValue, phase: phase, flags: flags, time: controller.now())) == true
    }

    func native(_ part: HUDPart) async {
        let up: HUDKey = part == .volume ? .soundUp : .brightnessUp
        let down: HUDKey = part == .volume ? .soundDown : .brightnessDown
        for (key, value) in [(up, Float(0.5)), (down, 0.4375), (up, 0.5)] {
            let before = recorder.published.count
            if part == .volume { output.set(level: (75, value)) }
            if part == .brightness { hardware.brightness.withLock { $0 = value } }
            let swallowed = handles(key)
            #expect(!swallowed)
            await eventually { self.recorder.published.count > before }
            #expect(recorder.published.count > before)
        }
    }
}

extension HUDCalibrationTests {
    @Test("Volume activates only after measured native steps and a user action. Switching output returns to listen-only")
    func guidedVolume() async throws {
        let trial = try Trial()
        defer { trial.stop() }
        let controller = trial.controller
        await hopToMain()
        controller.setReplacement(.volume, enabled: true)
        #expect(controller.core?.listenOnly == true)
        await trial.native(.volume)
        #expect(controller.calibration.candidate(.volume, at: controller.now()) != nil)
        controller.setReplacement(.volume, enabled: true)
        await drain(trial.output)
        #expect(controller.core?.listenOnly == false)
        #expect(controller.calibration.active[.volume]?.route.id == 75)
        #expect(trial.output.recorded.volumesSet.isEmpty)
        let host = NSHostingView(rootView: HUDReplacementView(controller: controller).frame(width: 420))
        #expect(host.window == nil && host.fittingSize.height > 0)
        #expect(trial.handles(.soundUp))
        await eventually { !trial.output.recorded.volumesSet.isEmpty }
        #expect(trial.output.recorded.volumesSet == [0.5625])
        _ = trial.handles(.soundUp, .up)
        trial.output.set(default: 90)
        trial.output.change(.devices)
        await drain(trial.output)
        #expect(controller.calibration.active.isEmpty)
        #expect(controller.core?.listenOnly == true)
        let taken = trial.handles(.soundUp)
        #expect(!taken)
        #expect(trial.output.recorded.volumesSet == [0.5625])
    }

    @Test("An unknown or enabled feedback setting, permission loss and disabled presentation force pass-through")
    func refusal() async throws {
        let trial = try Trial()
        defer { trial.stop() }
        let controller = trial.controller
        trial.hardware.feedback.withLock { $0 = true }
        await trial.native(.volume)
        controller.setReplacement(.volume, enabled: true)
        #expect(controller.calibration.active.isEmpty)
        trial.hardware.feedback.withLock { $0 = false }
        await trial.native(.volume)
        controller.setReplacement(.volume, enabled: true)
        await drain(trial.output)
        #expect(controller.calibration.active[.volume] != nil)
        trial.recorder.permissionStatus = { _ in .denied }
        controller.keeper.refresh()
        #expect(controller.calibration.active.isEmpty)
        #expect(controller.tap == nil)
        #expect(trial.output.recorded.volumesSet.isEmpty)
        trial.recorder.permissionStatus = { _ in .granted }
        controller.permissionsMayHaveChanged()
        #expect(controller.core?.listenOnly == true)
        controller.settings.showsSystemLevels = false
        controller.syncParts()
        #expect(controller.tap == nil)
    }

    @Test("Opt-in brightness still needs a matched native press and successful same-level probe. Drift revokes approval")
    func guidedBrightness() async throws {
        let trial = try Trial()
        defer { trial.stop() }
        let controller = trial.controller
        await trial.native(.brightness)
        controller.setReplacement(.brightness, enabled: true)
        let probe = try #require(controller.probe)
        #expect(trial.hardware.writes.withLock { $0.isEmpty })
        let initial = trial.handles(.brightnessDown)
        #expect(!initial)
        let token = try #require(probe.noteKey(HUDKey.brightnessDown.rawValue, .up))
        #expect(probe.run(token: token) == .succeeded)
        controller.syncParts()
        #expect(trial.hardware.writes.withLock { $0 } == [0.5])
        let quarter = trial.handles(.brightnessDown, flags: HUDStep.shift | HUDStep.option)
        #expect(!quarter)
        _ = trial.handles(.brightnessDown, .up)
        #expect(controller.store.snapshot.lastKnown[.brightness] == nil)
        await eventually { controller.store.snapshot.lastKnown[.brightness] != nil }
        #expect(trial.handles(.brightnessUp))
        // The writer posts its own audit after the Set. Let that callback finish before
        // deliberately substituting a different expected level to simulate drift.
        await drain(trial.output)
        #expect(trial.hardware.writes.withLock { $0 } == [0.5, 0.5625])
        _ = trial.handles(.brightnessUp, .up)
        controller.calibration.auditBrightness(0.4, owner: controller)
        await eventually { controller.calibration.active.isEmpty }
        #expect(controller.calibration.active.isEmpty)
        #expect(controller.core?.listenOnly == true)
        #expect(trial.hardware.writes.withLock { $0.count } == 2)
    }
}

extension HUDCalibrationTests {
    @Test("A native step below the protected brightness range invalidates the old level until read back", arguments: [false, true])
    func nativeStepRecovery(repeating: Bool) async throws {
        let trial = try Trial()
        defer { trial.stop() }
        let controller = trial.controller
        await trial.native(.brightness)
        controller.setReplacement(.brightness, enabled: true)
        let probe = try #require(controller.probe)
        _ = probe.noteKey(2, .down)
        let token = try #require(probe.noteKey(2, .up))
        #expect(probe.run(token: token) == .succeeded)
        controller.syncParts()
        let taken = trial.handles(.brightnessDown)
        #expect(taken)
        await drain(trial.output)
        #expect(controller.store.snapshot.lastKnown[.brightness]?.value == 0.4375)
        if !repeating {
            let released = trial.handles(.brightnessDown, .up)
            #expect(released, "A step that reached the limit still owns its key release")
        }
        let down = trial.handles(.brightnessDown, repeating ? .repeat : .down)
        #expect(!down)
        #expect(controller.store.snapshot.lastKnown[.brightness] == nil)
        trial.hardware.brightness.withLock { $0 = 0.375 }
        _ = trial.handles(.brightnessDown, .up)
        await eventually { controller.store.snapshot.lastKnown[.brightness]?.value == 0.375 }
        #expect(controller.store.snapshot.lastKnown[.brightness]?.value == 0.375)
        #expect(trial.hardware.writes.withLock { $0 } == [0.5, 0.4375])
    }

    @Test("A later feedback change ends volume replacement without a hardware write")
    func feedbackWhileActive() async throws {
        let trial = try Trial()
        defer { trial.stop() }
        let controller = trial.controller
        await trial.native(.volume)
        controller.setReplacement(.volume, enabled: true)
        await drain(trial.output)
        #expect(controller.calibration.active[.volume] != nil)
        trial.hardware.feedback.withLock { $0 = true }
        controller.keeper.refresh()
        #expect(controller.core?.listenOnly == true)
        #expect(controller.calibration.active.isEmpty)
        #expect(trial.output.recorded.volumesSet.isEmpty)
    }
}

extension HUDCalibrationTests {
    @Test("Guided controls refuse untested routes, changed feedback and the transition to zero")
    func volumeWriteGuards() {
        let system = FakeOutputSystem()
        let current = HUDRoute(part: .volume, id: 75)
        let guide = HUDGuide(route: current, minimum: 0)
        let level = HUDLevel(value: 0.5)
        let changed = HUDVolumeControl(system: system, guide: guide, feedbackOn: { true })
        let stale = HUDVolumeControl(system: system, guide: guide, feedbackOn: { false })
        #expect(changed.apply(.soundUp, step: .plain, from: level, to: current, claim: { true }) == .cancelled(nil))
        #expect(stale.apply(.soundUp, step: .plain, from: level, to: output, claim: { true }) == .cancelled(nil))
        let nearZero = HUDLevel(value: 0.0625)
        #expect(stale.apply(.soundDown, step: .plain, from: nearZero, to: current, claim: { true }) == .cancelled(nil))
        #expect(system.recorded.volumesSet.isEmpty)
    }

    @Test("A display accepting a write but returning a different level reports what really happened")
    func readBackMismatch() {
        let guide = HUDGuide(route: display, minimum: 0.375)
        let interface = DisplayBrightness(get: { _ in 0.5 }, set: { _, _ in true })
        let control = HUDBrightnessControl(brightness: interface, firstChange: HUDFirstChangeMarker(marker: .none), isBuiltIn: { _ in true }, guide: guide)
        let result = control.apply(.brightnessUp, step: .plain, from: HUDLevel(value: 0.5), to: display, claim: { true })
        #expect(result == .partial(HUDLevel(value: 0.5)))
    }
}
