//
//  NotchHUDIntegrationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreAudio
import MenuBarModel
@testable import NotchAudio
import NotchCore
import NotchIsland
import Testing
@testable import Thaw

/// One output whose volume writes fail, recording each attempt.
private final class FailingOutput: AudioOutputSystem, @unchecked Sendable {
    let queue = DispatchQueue(label: "test.hud-integration")
    private let lock = NSLock()
    private var attempts = 0

    var volumeWrites: Int {
        lock.withLock { attempts }
    }

    func state() -> AudioOutputState {
        let device = AudioOutputDevice(id: 1, name: "Test Speakers", kind: .builtInSpeakers)
        return AudioOutputState(outputs: [device], current: device, volume: volumeState(of: 1))
    }

    func defaultOutput() -> AudioObjectID? {
        1
    }

    func volumeState(of _: AudioObjectID) -> AudioOutputVolumeState {
        AudioOutputVolumeState(level: 0.5, canSet: true, isMuted: false, canSetMute: true)
    }

    func setDefaultOutput(_: AudioObjectID) -> Bool {
        false
    }

    func setVolume(_: Float, of _: AudioObjectID) -> Bool {
        lock.withLock { attempts += 1 }
        return false
    }

    func setMuted(_: Bool, of _: AudioObjectID) -> Bool {
        false
    }

    func observe(onChange _: @escaping @Sendable (AudioOutputChange) -> Void) { /* Nothing changes. */ }
    func watch(device _: AudioObjectID?) { /* Nothing to watch. */ }
    func stopObserving() { /* Nothing to stop. */ }
}

/// A tap that is never made: the test hands events to the core itself.
private final class NoTap: HUDTapping, @unchecked Sendable {
    func start(ready: @escaping @Sendable (Bool) -> Void) { ready(true) }
    func stop() { /* Nothing to remove. */ }
    func reenable() { /* Nothing to re-enable. */ }
}

/// The HUDs through a real suite and Island, with only the system's edges stood in for (S10).
@MainActor
@Suite(.serialized, .scratchDefaults, .enabled(if: NSScreen.screens.first != nil))
struct NotchHUDIntegrationTests {
    private let suiteName = "NotchHUDIntegrationTests.\(UUID().uuidString)"

    private var store: UserDefaults {
        UserDefaults(suiteName: suiteName)!
    }

    /// Far off every display, so nothing the suite makes draws where anyone sees it.
    private static let frame = CGRect(x: -40000, y: -40000, width: 1728, height: 1117)
    private static let metrics = NotchScreenMetrics(screenFrame: frame, notch: CGRect(x: frame.midX - 90, y: frame.maxY - 32, width: 180, height: 32))

    private func launch(_ output: FailingOutput) async throws -> (NotchSuiteController, HUDModule) {
        let (suite, module, _) = try await launchWithState(output)
        return (suite, module)
    }

    /// Polls, for at most `seconds`, until admission is valid and has held its generation for a whole
    /// recheck window (1.3 s): setup can start more than one round of the Island's rechecks.
    private func waitForAdmission(_ controller: HUDController, seconds: Double = 6) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        var stableSince: (generation: Int, at: ContinuousClock.Instant)?
        while ContinuousClock.now < deadline {
            let admission = controller.store.snapshot.admission
            if admission.admits(at: .now) {
                if let stable = stableSince, stable.generation == admission.generation {
                    if ContinuousClock.now - stable.at > .milliseconds(1300) { return }
                } else {
                    stableSince = (admission.generation, .now)
                }
            } else {
                stableSince = nil
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func launchWithState(_ output: FailingOutput, waitForInitialAdmission: Bool = true) async throws -> (NotchSuiteController, HUDModule, AppState) {
        NotchSuiteController.hudDisplayLookup = { 1 }
        let settings = NotchSettings(store: store)
        settings.isEnabled = true
        settings.enabledModules = ["huds"]
        let entry = NotchModuleEntry(
            type: HUDModule.self,
            name: "HUDs",
            summary: "HUDs",
            systemImage: "circle",
            hasLanded: true,
            make: {
                let module = HUDModule(verification: HUDVerification(volume: true, brightness: false), volumeSystem: { output })
                module.controllerParts.session = HUDSessionState { true }
                module.controllerParts.secureInput = { false }
                module.controllerParts.makeTap = { _, _, _ in NoTap() }
                module.controllerParts.feedbackOn = { false }
                return module
            }
        )
        let suite = NotchSuiteController(
            settings: settings,
            safeMode: NotchSafeMode(store: store, launchID: UUID().uuidString),
            modules: [entry],
            markerWait: {},
            screens: { [IslandScreen(displayID: 1, screen: NSScreen.screens[0], metrics: Self.metrics, barHeight: 38)] },
            usesSystemPermissions: false,
            focusQuiet: NotchFocusQuiet { false }
        )
        suite.permissionStatus = { _ in .granted }
        let appState = AppState()
        suite.performSetup(with: appState)
        await suite.focusQuiet.refresh()
        let module = try #require(suite.running["huds"] as? HUDModule)
        if waitForInitialAdmission {
            let controller = try #require(module.controller)
            // Setup starts the Island's visibility rechecks; admission is unknown until the last.
            try await waitForAdmission(controller)
        }
        return (suite, module, appState)
    }

    private func cleanUp(_ suite: NotchSuiteController) {
        suite.prepareForTermination()
        NotchSuiteController.hudDisplayLookup = { NotchSuiteController.strictActiveMenuBarDisplay() }
        store.removePersistentDomain(forName: suiteName)
    }

    @Test("The first press from idle shows its HUD, writes, and on a failed write says \"couldn't change\": the render doesn't invalidate it")
    func firstPressFromIdle() async throws {
        let output = FailingOutput()
        let releaseVolume = DispatchSemaphore(value: 0)
        // Model an output whose first capability read hasn't returned when the HUD starts.
        output.queue.async { _ = releaseVolume.wait(timeout: .now() + 30) }
        defer { releaseVolume.signal() }
        let (suite, module, _) = try await launchWithState(output, waitForInitialAdmission: false)
        defer { cleanUp(suite) }
        let controller = try #require(module.controller)
        let core = try #require(controller.core)
        DispatchQueue.main.async { releaseVolume.signal() }
        try #require(try await eventually {
            guard case .admitted = suite.island?.hudAdmission(on: 1) else { return false }
            return HUDTakeRule.step(for: .soundUp, flags: 0, snapshot: controller.store.snapshot, secureInput: false, now: .now) != nil
        }, "The tap can take a volume-up press")
        let admitted = controller.store.snapshot.admission
        #expect(admitted.surface == "notch-1", "Admitted on the real Island's Surface")
        let refreshes = controller.keeper.refreshCount
        // What arrives during the press, for the failure message.
        var signals: [String] = []
        let stopSignals = suite.makeHUDHost().observeAdmissionInputs { kind in
            signals.append("\(kind) island=\(String(describing: suite.island?.hudAdmission(on: 1)))")
        }
        defer { stopSignals() }
        #expect(core.handle(HUDKeyEvent(keyType: 0, phase: .down, time: .now)), "Taken")
        #expect(try await eventually { controller.presenter.model.failed }, "Couldn't change")
        #expect(output.volumeWrites == 1, "Committed: the HUD's own render didn't move the generation")
        #expect(controller.keeper.refreshCount > refreshes, "The Island signalled its state as the HUD showed")
        #expect(controller.store.snapshot.admission.generation == admitted.generation, "Signals during the press: \(signals)")
        #expect(suite.store.arbitration.placements.contains { $0.activity == ActivityID(module: "huds", key: "hud") && $0.surface == "notch-1" })
    }

    @Test("The real Space signal makes admission unknown at once, and keys pass through the Island's last recheck")
    func spaceSignal() async throws {
        let (suite, module, appState) = try await launchWithState(FailingOutput())
        defer { cleanUp(suite) }
        try await expectUnknownThroughTheRecheck(suite, module) { appState.spaceChanges.admit(.activeSpace) }
    }

    @Test("The screen-parameter notification, before its debounce, does the same")
    func screenSignal() async throws {
        let (suite, module) = try await launch(FailingOutput())
        defer { cleanUp(suite) }
        try await expectUnknownThroughTheRecheck(suite, module) {
            NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        }
    }

    @Test("The live feed's raw active-Space notification does the same, before any coalescing; a list-only event doesn't invalidate")
    func rawSpaceSignal() async throws {
        let (suite, module, appState) = try await launchWithState(FailingOutput())
        defer { cleanUp(suite) }
        let controller = try #require(module.controller)
        let center = NotificationCenter()
        nonisolated(unsafe) var send: (@Sendable (WindowServerSpaceEvent) -> Void)?
        appState.spaceChanges.start(feed: appState.spaceChanges.liveFeed(center: center, screenCenter: NotificationCenter(), register: { handler in
            send = handler
            return true
        }))
        defer { appState.spaceChanges.stop() }
        let generation = controller.store.snapshot.admission.generation
        send?(.spacesChanged)
        try await Task.sleep(for: .milliseconds(100))
        #expect(controller.store.snapshot.admission.admits(at: .now), "A list-only event")
        #expect(controller.store.snapshot.admission.generation == generation)
        try await expectUnknownThroughTheRecheck(suite, module) {
            center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        }
    }

    /// The bar goes at 0.4 s, as in a full-screen transition: keys pass at once and through the recheck.
    private func expectUnknownThroughTheRecheck(_ suite: NotchSuiteController, _ module: HUDModule, signal: () -> Void) async throws {
        let controller = try #require(module.controller)
        let island = try #require(suite.island)
        let core = try #require(controller.core)
        #expect(controller.store.snapshot.admission.admits(at: .now))
        let start = ContinuousClock.now
        island.visibility = { _ in ContinuousClock.now - start > .milliseconds(400) ? .hidden : .shown }
        signal()
        #expect(island.hudAdmission(on: 1) == .unknown, "At once")
        #expect(!controller.store.snapshot.admission.admits(at: .now))
        #expect(!core.handle(HUDKeyEvent(keyType: 0, phase: .down, time: .now)), "Inside the window: macOS's")
        _ = core.handle(HUDKeyEvent(keyType: 0, phase: .up, time: .now))
        try await Task.sleep(for: .milliseconds(600))
        #expect(!core.handle(HUDKeyEvent(keyType: 1, phase: .down, time: .now)), "Still macOS's after the bar went")
        _ = core.handle(HUDKeyEvent(keyType: 1, phase: .up, time: .now))
        // The last recheck lands 1.2 s after the rechecks last started, and a Space or screen signal starts them
        // again once its debounce ends (NotchSuiteController.observeEnvironment), at 1.3 s or 1.4 s on an idle Mac.
        // A fixed wait read it too early on a loaded one (#333), so wait for the rechecks to finish.
        #expect(try await eventually { island.hudAdmission(on: 1) != .unknown }, "The rechecks finish")
        #expect(island.hudAdmission(on: 1) == .refused(.notShown), "The last recheck read the bar gone")
    }
}
