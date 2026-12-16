//
//  HUDSystemLevelTests.swift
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

private final class Listener: HUDTapping, Sendable {
    let made: Bool
    init(made: Bool) { self.made = made }
    func start(ready: @escaping @Sendable (Bool) -> Void) { ready(made) }
    func stop() {}
    func reenable() {}
}

@MainActor
@Suite("Listen-only HUDs", .serialized)
struct HUDSystemLevelTests {
    @MainActor
    private final class Setup {
        let recorder: ContextRecorder
        let host = FakeHost()
        let output = FakeOutputSystem()
        let settings: HUDSettings
        let controller: HUDController
        final class Probe: Sendable {
            let reads = Mutex(0)
            let secure = Mutex(false)
            let brightness = Mutex<Float?>(0.75)
            let keyboard = Mutex<Float?>(0.35)
        }

        let probe = Probe()

        init(builtIn: Bool = true, displayServices: Bool = true, made: Bool = true, follow: Bool = true) throws {
            recorder = try ContextRecorder(module: "huds", permissionStatus: { _ in .granted })
            settings = HUDSettings(defaults: recorder.context.defaults)
            if follow { settings.showsSystemLevels = true }
            var parts = HUDControllerParts()
            parts.session = HUDSessionState { true }
            parts.appNotifications = NotificationCenter()
            parts.systemNotifications = NotificationCenter()
            parts.feedbackOn = { true }
            parts.builtInDisplay = { builtIn ? 1 : nil }
            parts.isBuiltIn = { builtIn && $0 == 1 }
            parts.secureInput = { [probe] in probe.secure.withLock { $0 } }
            parts.makeTap = { core, _, _ in
                #expect(core.listenOnly)
                return Listener(made: made)
            }
            parts.readKeyboard = { [probe] in probe.keyboard.withLock { $0 } }
            parts.loadBrightness = { [probe] in
                guard displayServices else { return nil }
                return DisplayBrightness(get: { display in
                    #expect(display == 1)
                    probe.reads.withLock { $0 += 1 }
                    return probe.brightness.withLock { $0 }
                }, set: { _, _ in
                    Issue.record("The read-only HUD must never call the setter")
                    return false
                })
            }
            let now = ContinuousClock.now
            controller = HUDController(
                context: recorder.context, host: host.host, settings: settings,
                verification: .init(volume: false, brightness: false), volumeSystem: output, parts: parts, now: { now }
            )
            controller.start()
            controller.keeper.refresh()
        }

        func stop() {
            controller.stop()
            recorder.tearDown()
        }

        func press(_ key: HUDKey, _ phase: HUDKeyEvent.Phase = .down, flags: UInt64 = 0) {
            let event = HUDKeyEvent(keyType: key.rawValue, phase: phase, flags: flags, time: controller.now())
            #expect(controller.core?.handle(event) == false)
        }
    }

    @Test("Opt-in follows real volume, mute and brightness without a probe, writes, or key interception")
    func followsLevels() async throws {
        let setup = try Setup(follow: false)
        defer { setup.stop() }
        let controller = setup.controller
        #expect(controller.tap == nil)
        #expect(!setup.output.isObserving)
        #expect(setup.host.onInputs == nil)
        setup.settings.showsSystemLevels = true
        controller.syncParts()
        #expect(HUDSettings(defaults: setup.recorder.context.defaults).showsSystemLevels)
        #expect(controller.tap != nil)
        #expect(controller.probe == nil)
        #expect(setup.host.onInputs != nil)
        #expect(controller.store.snapshot.enabled.isEmpty)
        #expect(setup.probe.reads.withLock { $0 } == 0)
        setup.press(.soundUp)
        setup.output.set(level: (75, 0.56))
        await eventually { setup.recorder.published.count == 1 }
        #expect(controller.presenter.model.level == HUDLevel(value: 0.56))
        #expect(setup.recorder.published.last?.hudSurface == "notch-1")
        setup.output.set(muted: 75)
        setup.press(.mute)
        await eventually { controller.presenter.model.level?.isMuted == true }
        #expect(controller.presenter.model.level?.isMuted == true)
        setup.press(.brightnessDown)
        setup.press(.brightnessDown, .up)
        await eventually { controller.presenter.model.part == .brightness }
        #expect(controller.presenter.model.level == HUDLevel(value: 0.75))
        #expect(setup.probe.reads.withLock { $0 } == 1)
        #expect(setup.recorder.markers.open.isEmpty)
        #expect(setup.output.recorded.volumesSet.isEmpty && setup.output.recorded.mutesSet.isEmpty)
        #expect(setup.recorder.permissionRequests.isEmpty)
        setup.settings.showsSystemLevels = false
        controller.syncParts()
        #expect(controller.tap == nil && !controller.keeper.isTimerRunning)
        #expect(setup.host.onInputs == nil)
    }

    @Test("Secure input, unsupported modifiers, a quiet island and disabled switches do not schedule reads")
    func ignoresKeys() async throws {
        let setup = try Setup()
        defer { setup.stop() }
        setup.probe.secure.withLock { $0 = true }
        setup.press(.brightnessUp)
        setup.probe.secure.withLock { $0 = false }
        setup.press(.brightnessUp, flags: HUDStep.option)
        setup.press(.mute, .repeat)
        setup.host.quiet = true
        setup.controller.keeper.invalidate()
        setup.press(.brightnessUp)
        setup.host.quiet = false
        setup.controller.keeper.refresh()
        setup.settings.showsBrightness = false
        setup.controller.syncParts()
        setup.press(.brightnessUp)
        await hopToMain()
        #expect(setup.controller.systemLevels.pending == nil)
        #expect(setup.probe.reads.withLock { $0 } == 0)
        #expect(setup.recorder.published.isEmpty)
        setup.recorder.permissionStatus = { _ in .denied }
        setup.controller.keeper.refresh()
        #expect(setup.controller.tap == nil)
    }

    @Test("A removed display, missing symbols, and invalid brightness all leave the level unknown")
    func cannotRead() async throws {
        let external = try Setup(builtIn: false)
        defer { external.stop() }
        external.press(.brightnessUp)
        await hopToMain()
        #expect(external.controller.systemLevels.pending == nil)
        #expect(external.probe.reads.withLock { $0 } == 0)
        let missing = try Setup(displayServices: false)
        defer { missing.stop() }
        missing.press(.brightnessUp)
        await eventually { missing.controller.systemLevels.unavailable.contains(.brightness) }
        #expect(missing.controller.systemLevels.unavailable.contains(.brightness))
        #expect(missing.recorder.published.isEmpty)
        let broken = try Setup()
        defer { broken.stop() }
        broken.probe.brightness.withLock { $0 = .nan }
        broken.press(.brightnessUp)
        await eventually { broken.controller.systemLevels.unavailable.contains(.brightness) }
        #expect(broken.controller.systemLevels.unavailable.contains(.brightness))
        #expect(broken.recorder.published.isEmpty)
        broken.probe.brightness.withLock { $0 = 0.8 }
        broken.press(.brightnessUp, .repeat)
        await eventually { !broken.recorder.published.isEmpty }
        #expect(broken.controller.systemLevels.unavailable.isEmpty)
        #expect(broken.controller.presenter.model.level == HUDLevel(value: 0.8))
    }

    @Test("A slow read cannot draw after invalidation or withdrawal of consent")
    func slowRead() async throws {
        for revoke in [false, true] {
            let setup = try Setup()
            defer { setup.stop() }
            let hold = setup.output.holdReads()
            setup.press(.soundUp)
            await eventually { setup.output.isReadWaiting }
            #expect(setup.output.isReadWaiting)
            if revoke {
                setup.recorder.permissionStatus = { _ in .denied }
                setup.controller.keeper.refresh()
            } else {
                setup.host.island = .admitted(surface: "other", generation: 4)
                setup.controller.keeper.invalidate()
            }
            setup.output.releaseReads()
            hold.signal()
            await drain(setup.output)
            #expect(setup.recorder.published.isEmpty)
        }
    }

    @Test("Failure to create a listener stops the refresh timer and explains why")
    func tapRefused() async throws {
        let setup = try Setup(made: false)
        defer { setup.stop() }
        await hopToMain()
        #expect(setup.controller.tap == nil)
        #expect(!setup.controller.keeper.isTimerRunning)
        #expect(setup.controller.blockedReason != nil)
        #expect(setup.host.onInputs == nil)
    }
}

extension HUDSystemLevelTests {
    @Test("The listening status, unreadable routes and visual levels render off screen")
    func visibleStatus() async throws {
        let setup = try Setup()
        defer { setup.stop() }
        await hopToMain()
        #expect(setup.controller.isListening)
        func settingsHeight() -> CGFloat {
            let content = HUDSettingsView(
                settings: setup.settings, controller: setup.controller, verification: .init(volume: false, brightness: false)
            )
            let host = NSHostingView(rootView: content.frame(width: 450))
            #expect(host.window == nil)
            return host.fittingSize.height
        }
        let enabled = settingsHeight()
        setup.output.set(default: .some(nil))
        setup.press(.soundUp)
        await eventually { setup.controller.systemLevels.unavailable.contains(.volume) }
        #expect(setup.controller.systemLevels.unavailable.contains(.volume))
        #expect(settingsHeight() > enabled)
        #expect(setup.recorder.published.isEmpty)
        setup.settings.showsSystemLevels = false
        setup.controller.syncParts()
        #expect(!setup.controller.isListening)
        #expect(settingsHeight() < enabled)

        let model = HUDModel()
        for part in HUDPart.allCases {
            model.part = part
            model.level = HUDLevel(value: 0.35, isMuted: part == .volume)
            let host = NSHostingView(rootView: HUDView(model: model))
            #expect(host.window == nil)
            #expect(host.fittingSize.width > 120)
            #expect(host.fittingSize.height > 0)
        }
    }
}

extension HUDSystemLevelTests {
    @Test("Queued system reads expire and never cross a display or permission change")
    func staleKey() throws {
        let setup = try Setup()
        defer { setup.stop() }
        let now = setup.controller.now()
        let event = HUDKeyEvent(keyType: HUDKey.brightnessDown.rawValue, phase: .down, time: now)
        var snapshot = setup.controller.store.snapshot
        let key = try #require(HUDSystemKey(event, snapshot: snapshot, secureInput: false))
        #expect(key.current(in: snapshot, now: now))
        #expect(!key.current(in: snapshot, now: now + .milliseconds(350)))
        snapshot.permissionsGranted = false
        #expect(!key.current(in: snapshot, now: now))
        snapshot.permissionsGranted = true
        snapshot.admission.generation += 1
        #expect(!key.current(in: snapshot, now: now))
    }

    @Test("A held brightness key coalesces requests and never schedules a write")
    func coalescedRepeat() async throws {
        let setup = try Setup()
        defer { setup.stop() }
        setup.press(.brightnessUp)
        for _ in 0 ..< 20 { setup.press(.brightnessUp, .repeat) }
        await eventually { !setup.recorder.published.isEmpty }
        #expect(setup.probe.reads.withLock { $0 } == 1)
        #expect(setup.recorder.published.count == 1)
        #expect(setup.controller.probe == nil)
    }
}

extension HUDSystemLevelTests {
    @Test("Illumination keys only read a reported keyboard level, even with an active tap")
    func keyboardLight() async throws {
        let setup = try Setup()
        defer { setup.stop() }
        setup.settings.showsKeyboard = true
        setup.controller.syncParts()
        setup.press(.keyboardUp)
        await eventually { setup.controller.presenter.model.part == .keyboard }
        #expect(setup.controller.presenter.model.level == HUDLevel(value: 0.35))
        #expect(setup.controller.store.snapshot.enabled.isEmpty)
        #expect(setup.recorder.markers.open.isEmpty)
        setup.probe.keyboard.withLock { $0 = nil }
        setup.press(.keyboardToggle)
        await eventually { setup.controller.systemLevels.unavailable.contains(.keyboard) }
        #expect(setup.controller.systemLevels.unavailable.contains(.keyboard))
        #expect(setup.recorder.published.count == 1)
        #expect(setup.probe.reads.withLock { $0 } == 0)
        setup.settings.showsKeyboard = false
        setup.controller.syncParts()
        setup.press(.keyboardDown)
        await hopToMain()
        #expect(setup.controller.systemLevels.pending == nil)
    }
}
