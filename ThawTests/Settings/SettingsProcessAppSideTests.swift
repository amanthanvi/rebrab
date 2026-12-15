//
//  SettingsProcessAppSideTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import Testing
@testable import Thaw

/// What the app does for its settings process, with settings in a throwaway suite.
@Suite("Settings process, app side", .serialized, .scratchDefaults)
@MainActor
final class SettingsProcessAppSideTests {
    @Test("Only Settings and its own windows go to the process, never while open here or with the setting off")
    func showsInSettingsProcess() {
        let appState = AppState()
        #expect(!appState.showsInSettingsProcess(.acknowledgements, isOpenHere: false), "only the app has it")
        #expect(!appState.showsInSettingsProcess(.settings, isOpenHere: true))
        // Off here, since a yes would start a real settings process.
        Defaults.set(false, forKey: .settingsInOwnProcess)
        #expect(!appState.showsInSettingsProcess(.settings, isOpenHere: false), "The setting is turned off")
    }

    @Test("What's New goes to the process like Settings, never while the app's own is open or the setting is off")
    func whatsNewInSettingsProcess() {
        let appState = AppState()
        #expect(!appState.showsInSettingsProcess(.whatsNew, isOpenHere: true))
        Defaults.set(false, forKey: .settingsInOwnProcess)
        #expect(!appState.showsInSettingsProcess(.whatsNew, isOpenHere: false))
        #expect(SettingsProcessRoute.runsInOwnProcess(pane: SettingsProcessRoute.whatsNew, simpleMode: true, isEnabled: true))
        #expect(!SettingsProcessRoute.runsInOwnProcess(pane: SettingsProcessRoute.whatsNew, simpleMode: false, isEnabled: false))
    }

    @Test("The welcome and the access screen go to the process like What's New, in Simple Mode too")
    func permissionsInSettingsProcess() {
        for target in [SettingsProcessRoute.permissions, SettingsProcessRoute.welcomeAgain] {
            #expect(SettingsProcessRoute.runsInOwnProcess(pane: target, simpleMode: true, isEnabled: true))
            #expect(!SettingsProcessRoute.runsInOwnProcess(pane: target, simpleMode: false, isEnabled: false))
        }
        let appState = AppState()
        #expect(!appState.showsInSettingsProcess(.permissions, isOpenHere: true))
    }

    @Test("Finishing the welcome in the app answers whether the window closes, and the process never launches")
    func finishAnswersAndProcessNeverLaunches() async throws {
        let appState = AppState()
        // The launch is recorded, not run. Run, it starts the menu bar setup, or without Accessibility Reduced mode's
        // controller and status item, with this AppState, which then outlives the test and writes into later tests'
        // stores (#217).
        let launches = AppState.LaunchRecord()
        try await AppState.$launchesForTesting.withValue(launches) {
            let feature = OnboardingLink.app(appState, gate: SettingsURIApprovalGate())
            let finish = try #require(feature.requests[OnboardingLink.finish])
            // The app's answer follows the access it has and the Reduced mode choice.
            ReducedModeController.isChosen = true
            defer { ReducedModeController.isChosen = false }
            let request = try #require(SettingsLinkPayload.encode(OnboardingLink.Finish()))
            let response = try await finish(request)
            let answer = try #require(SettingsLinkPayload.decode(OnboardingLink.Answer.self, from: response))
            #expect(answer.closesWindow)
        }
        let granted = appState.permissions.permissionsState != .missing
        #expect(launches.asked == [granted], "finishing asks for one launch, with the access the app has")
        #expect(!ReducedModeController.shared.isRunning, "nothing was started for the rest of the run")
        // A launch in the settings process does nothing; only the app runs the menu bar.
        #expect(!SettingsProcessApp.isRequested, "tests run as the app")
    }

    @Test("A page change from the process moves the app's pane, and an unknown pane is ignored")
    func pageChanged() {
        let appState = AppState()
        let side = appState.settingsProcessAppSide()
        side.pageChanged("Privacy")
        #expect(appState.navigationState.settingsNavigationIdentifier == .privacy)
        side.pageChanged("Nowhere")
        #expect(appState.navigationState.settingsNavigationIdentifier == .privacy)
    }

    @Test("Simple Mode set with no Settings window open, here or in the settings process, is what capture follows")
    func simpleModeReachesNavigation() {
        let appState = AppState()
        let navigation = appState.navigationState
        appState.settings.general.performSetup(with: appState)
        #expect(!navigation.isSimpleModeSettings)
        Defaults.set(true, forKey: .simpleMode)
        appState.settingsProcessAppSide().reloadSettings()
        #expect(navigation.isSimpleModeSettings, "The settings process turned it on")
        appState.settings.general.simpleMode = false
        #expect(!navigation.isSimpleModeSettings)
        appState.settings.general.simpleMode = true
        #expect(navigation.isSimpleModeSettings, "The welcome turns it on before Settings opens")
    }

    @Test("Settings written by the process are read again")
    func reloadSettings() {
        let appState = AppState()
        let side = appState.settingsProcessAppSide()
        Defaults.set(true, forKey: .enableRecordingWatch)
        side.reloadSettings()
        #expect(appState.settings.visibility.enableRecordingWatch)
    }

    @Test("The host reads the setting from the defaults")
    func hostEnabledByDefaults() {
        #expect(SettingsProcessHost.isEnabledInDefaults(environment: [:]) == !SettingsProcessApp.isRequested, "on in a fresh suite")
        #expect(!SettingsProcessHost.isEnabledInDefaults(), "never in a unit-test run, which would start real processes")
        Defaults.set(false, forKey: .settingsInOwnProcess)
        #expect(!SettingsProcessHost.isEnabledInDefaults(environment: [:]))
        #expect(SettingsProcessHost.isEnabled(settingOn: true, isSettingsProcess: false, isTestHost: false))
        #expect(!SettingsProcessHost.isEnabled(settingOn: true, isSettingsProcess: true, isTestHost: false))
        #expect(!SettingsProcessHost.isEnabled(settingOn: true, isSettingsProcess: false, isTestHost: true))
    }
    @Test("A failed deferred reopen preserves What's New, Welcome Again replay intent, and regular Settings panes in-app")
    func failedDeferredReopenPreservesRequestedWindowAndReplayIntent() async throws {
        let appState = AppState()
        appState.navigationState.settingsNavigationIdentifier = .general
        let fake = FakeSettingsChild()
        let ownProcessEnabled = FixtureState(true)
        let host = SettingsProcessHost(
            app: appState.settingsProcessAppSide(),
            isEnabled: { ownProcessEnabled.value },
            launch: { try fake.launch(arguments: $0, onEnd: $1) },
            drainTimeout: .seconds(2)
        )
        var fallbackOpens: [(ThawWindowIdentifier, Bool)] = []

        // 1. What's New requested during drain, then replacement launch fails -> opens .whatsNew in-app, not .settings.
        #expect(appState.showsInSettingsProcess(.settings, isOpenHere: false, host: host))
        let first = try #require(fake.launches.first)
        first.onEnd(0)
        await mainActorQueueDrained()
        fake.failsToLaunch = true
        #expect(appState.showsInSettingsProcess(.whatsNew, isOpenHere: false, host: host) { id, allow in
            fallbackOpens.append((id, allow))
        })
        try first.fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { fallbackOpens.count == 1 })
        let firstFallback = try #require(fallbackOpens.first)
        #expect(firstFallback.0 == .whatsNew)
        #expect(!firstFallback.1)
        #expect(appState.navigationState.settingsNavigationIdentifier == .general)

        // 2. Welcome Again requested during drain, then own-process setting flips off -> restores replayRequested and opens .permissions.
        fake.failsToLaunch = false
        #expect(appState.showsInSettingsProcess(.settings, isOpenHere: false, host: host))
        let second = try #require(fake.launches.last)
        second.onEnd(0)
        await mainActorQueueDrained()
        appState.replayRequested = true
        #expect(appState.showsInSettingsProcess(.permissions, isOpenHere: false, host: host) { id, allow in
            fallbackOpens.append((id, allow))
        })
        #expect(!appState.replayRequested, "accepting the deferred request consumed replayRequested while waiting")
        ownProcessEnabled.value = false
        try second.fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { fallbackOpens.count == 2 })
        try #require(fallbackOpens.count == 2)
        #expect(fallbackOpens[1].0 == .permissions)
        #expect(!fallbackOpens[1].1)
        #expect(appState.replayRequested, "failed deferred Welcome Again must restore replayRequested for the in-app window")

        // 3. Regular Settings pane requested during drain, then launch fails -> opens .settings on the requested pane.
        ownProcessEnabled.value = true
        #expect(appState.showsInSettingsProcess(.settings, isOpenHere: false, host: host))
        let third = try #require(fake.launches.last)
        third.onEnd(0)
        await mainActorQueueDrained()
        appState.navigationState.settingsNavigationIdentifier = .tools
        fake.failsToLaunch = true
        #expect(appState.showsInSettingsProcess(.settings, isOpenHere: false, host: host) { id, allow in
            fallbackOpens.append((id, allow))
        })
        appState.navigationState.settingsNavigationIdentifier = .about
        try third.fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { fallbackOpens.count == 3 })
        try #require(fallbackOpens.count == 3)
        #expect(fallbackOpens[2].0 == .settings)
        #expect(!fallbackOpens[2].1)
        #expect(appState.navigationState.settingsNavigationIdentifier == .tools)
    }
}

@Suite("Settings link endpoint")
@MainActor
struct SettingsLinkEndpointTests {
    @Test("Settings read while reloading are not sent back, and later writes are")
    func reloadingIsQuiet() async {
        let pipe = Pipe()
        let unused = Pipe()
        var received = [SettingsLinkMessage]()
        let reader = SettingsLinkEndpoint(input: pipe.fileHandleForReading, output: unused.fileHandleForWriting) {
            received.append($0)
        }
        let writer = SettingsLinkEndpoint(input: unused.fileHandleForReading, output: pipe.fileHandleForWriting) { _ in }
        var ran = false
        writer.reloading { ran = true }
        #expect(ran)
        writer.send(.storeChanged(store: "profiles"))
        #expect(await settingsLinkWait { received.contains(.storeChanged(store: "profiles")) })
        reader.close()
        writer.close()
    }

    @Test("A write after the other end has gone stops the link instead of killing the process")
    func writeToClosedPipe() throws {
        let pipe = Pipe()
        let input = Pipe()
        let endpoint = SettingsLinkEndpoint(input: input.fileHandleForReading, output: pipe.fileHandleForWriting) { _ in }
        try pipe.fileHandleForReading.close()
        endpoint.send(.quit)
        #expect(endpoint.isSendingClosed)
        #expect(!endpoint.acceptsRequests)
        #expect(endpoint.isOpen)
        endpoint.send(.quit)
        endpoint.close()
    }

    @Test("A valid oversized message is discarded through its newline and draining still reaches EOF with later terminal messages")
    func oversizedLineDiscardedDuringDrain() async throws {
        let input = Pipe()
        let output = Pipe()
        var received = [SettingsLinkMessage]()
        let endpoint = SettingsLinkEndpoint(
            input: input.fileHandleForReading,
            output: output.fileHandleForWriting,
            maximumLineBytes: SettingsLinkMessage.minimumLineBytes,
            onMessage: { received.append($0) }
        )
        let drainTask = Task { await endpoint.drainInput(timeout: .seconds(2)) }
        await mainActorQueueDrained()

        // Send a valid message exceeding maximumLineBytes (512), split across two writes, followed by .quit and EOF.
        let oversized = SettingsLinkMessage.pageChanged(pane: String(repeating: "x", count: 600)).line
        #expect(!SettingsLinkMessage.fits(oversized, maximumLineBytes: SettingsLinkMessage.minimumLineBytes))
        let split = oversized.count / 2
        try input.fileHandleForWriting.write(contentsOf: oversized.prefix(split))
        try input.fileHandleForWriting.write(contentsOf: oversized.dropFirst(split))
        try input.fileHandleForWriting.write(contentsOf: SettingsLinkMessage.quit.line)
        try input.fileHandleForWriting.close()

        await drainTask.value
        #expect(received == [.quit], "valid oversized frame must be dropped by maximumLineBytes while later .quit still delivers")
        #expect(!endpoint.isOpen)
    }

    @Test("A silent drain whose timer starts after the deadline closes immediately without sleeping again")
    func silentDrainTimerClosesImmediatelyWhenStalledPastDeadline() async throws {
        // Case 1: hold timeoutTask at entry via SettingsDrainTestGate, advance clock past the 500 ms deadline, then release.
        let stalledInput = Pipe()
        let stalledOutput = Pipe()
        defer {
            try? stalledInput.fileHandleForWriting.close()
            try? stalledOutput.fileHandleForReading.close()
        }
        var stalledClock = ContinuousClock.now
        let stalledStart = stalledClock
        let stalledGate = SettingsDrainTestGate()
        let stalledSleeper = ControlledDrainSleeper()
        let stalledEndpoint = SettingsLinkEndpoint(
            input: stalledInput.fileHandleForReading,
            output: stalledOutput.fileHandleForWriting,
            now: { stalledClock },
            sleepUntil: { try await stalledSleeper.sleep(until: $0) },
            beforeDrainTimeoutStart: { await stalledGate.enterAndWait() },
            onMessage: { _ in }
        )
        let stalledDrain = Task { @MainActor in
            await stalledEndpoint.drainInput(timeout: .milliseconds(500))
        }
        defer {
            stalledEndpoint.close()
            stalledGate.release()
            stalledDrain.cancel()
        }
        try #require(await settingsLinkWait { stalledGate.hasEntered })
        #expect(stalledEndpoint.isDraining)
        #expect(stalledEndpoint.isOpen)
        #expect(stalledSleeper.targets.isEmpty)

        // Advance past the 500 ms deadline while timeoutTask is paused at entry, then release it.
        stalledClock = stalledStart + .milliseconds(600)
        stalledGate.release()
        try #require(await settingsLinkWait { !stalledEndpoint.isOpen || !stalledSleeper.targets.isEmpty })

        #expect(stalledSleeper.targets.isEmpty, "a timer starting past the absolute deadline must close immediately with zero sleep")
        #expect(!stalledEndpoint.isOpen, "a silent pipe must close immediately once the deadline has passed")
        stalledEndpoint.close()

        // Case 2: hold timeoutTask at entry, advance clock partway (200 ms), release, and verify the sleeper target
        // is captured after the advance and equals the original absolute deadline (start + 500 ms).
        let partialInput = Pipe()
        let partialOutput = Pipe()
        defer {
            try? partialInput.fileHandleForWriting.close()
            try? partialOutput.fileHandleForReading.close()
        }
        var partialClock = ContinuousClock.now
        let partialStart = partialClock
        let expectedDeadline = partialStart + .milliseconds(500)
        let partialGate = SettingsDrainTestGate()
        let partialSleeper = ControlledDrainSleeper()
        let partialEndpoint = SettingsLinkEndpoint(
            input: partialInput.fileHandleForReading,
            output: partialOutput.fileHandleForWriting,
            now: { partialClock },
            sleepUntil: { try await partialSleeper.sleep(until: $0) },
            beforeDrainTimeoutStart: { await partialGate.enterAndWait() },
            onMessage: { _ in }
        )
        let partialDrain = Task { @MainActor in
            await partialEndpoint.drainInput(timeout: .milliseconds(500))
        }
        defer {
            partialEndpoint.close()
            partialGate.release()
            partialDrain.cancel()
        }
        try #require(await settingsLinkWait { partialGate.hasEntered })
        #expect(partialSleeper.targets.isEmpty)

        partialClock = partialStart + .milliseconds(200)
        partialGate.release()
        try #require(await settingsLinkWait { !partialSleeper.targets.isEmpty })
        let target = try #require(partialSleeper.targets.first)
        #expect(target == expectedDeadline, "drain timer must sleep until the stored absolute deadline, never a pre-sampled duration")

        // Advance the controlled clock to the deadline, wake the controlled sleeper, and bound the wait for closure.
        partialClock = expectedDeadline
        partialSleeper.wake()
        #expect(await settingsLinkWait(timeout: .seconds(5)) { !partialEndpoint.isOpen })
    }

    @Test("Quit reaches its handler even if the deadline expires after decoding")
    func decodedQuitIsDeliveredBeforeCheckingDeadlineAgain() async throws {
        let input = Pipe()
        let output = Pipe()
        defer { try? input.fileHandleForWriting.close() }
        let start = ContinuousClock.now
        let sleeper = ControlledDrainSleeper()
        var checksBeforeExpiry: Int?
        var received = [SettingsLinkMessage]()
        let endpoint = SettingsLinkEndpoint(
            input: input.fileHandleForReading,
            output: output.fileHandleForWriting,
            now: {
                guard let remaining = checksBeforeExpiry else { return start }
                checksBeforeExpiry = remaining - 1
                return remaining > 0 ? start : start + .seconds(2)
            },
            sleepUntil: { try await sleeper.sleep(until: $0) },
            onMessage: { received.append($0) }
        )
        let drain = Task { @MainActor in await endpoint.drainInput(timeout: .seconds(1)) }
        defer {
            endpoint.close()
            drain.cancel()
        }
        try #require(await settingsLinkWait { !sleeper.targets.isEmpty })

        // Let the chunk-entry and frame-entry checks pass. The next check sees expiry, so
        // an extra deadline check between decoding Quit and delivering it would drop it.
        checksBeforeExpiry = 2
        try input.fileHandleForWriting.write(contentsOf: SettingsLinkMessage.quit.line)

        try #require(await settingsLinkWait { !endpoint.isOpen })
        #expect(received == [.quit])
    }

    @Test("Deadline closure disconnects host pipes even when overflow publishes during close")
    func deadlineCloseDisconnectsWhenOverflowPublishesDuringClose() async throws {
        let input = Pipe()
        let output = Pipe()
        defer {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
        }
        let endpoint = SettingsLinkEndpoint(
            input: input.fileHandleForReading,
            output: output.fileHandleForWriting,
            maximumQueuedInputBytes: 64,
            disconnectsPipesOnForcedClose: true,
            onMessage: { _ in }
        )
        defer { endpoint.close(disconnectPipes: true) }

        // Publish overflow inside close() after the disconnect decision and before handles are closed.
        endpoint.onBeforeCloseHandles = {
            let flood = Data(repeating: 0x78, count: 256)
            try? input.fileHandleForWriting.write(contentsOf: flood)
            let detectDeadline = ContinuousClock.now + .seconds(5)
            while !endpoint.didOverflow, ContinuousClock.now < detectDeadline {
                Darwin.usleep(1_000)
            }
        }

        await endpoint.drainInput(timeout: .zero)
        #expect(endpoint.didOverflow, "interleaving hook must have published overflow during close")
        #expect(!endpoint.isOpen)

        let pipeProbe = await waitForBrokenPipe(on: input.fileHandleForWriting)
        #expect(pipeProbe.broken, "host deadline close must disconnect pipes unconditionally (wrote \(pipeProbe.wrote), errno \(pipeProbe.writeError))")
    }

    @Test("A direct endpoint send after background overflow writes nothing before the consumer runs")
    func directSendAfterBackgroundOverflowWritesNothingBeforeConsumerRuns() throws {
        let input = Pipe()
        let output = Pipe()
        defer {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
        }
        let endpoint = SettingsLinkEndpoint(
            input: input.fileHandleForReading,
            output: output.fileHandleForWriting,
            maximumQueuedInputBytes: 64,
            onMessage: { _ in }
        )
        defer { endpoint.close(disconnectPipes: true) }

        // Flood past 64 bytes and spin on the main actor so the consumer has not handled .overflow yet.
        let flood = Data(repeating: 0x78, count: 256)
        try input.fileHandleForWriting.write(contentsOf: flood)
        let detectDeadline = ContinuousClock.now + .seconds(5)
        while !endpoint.didOverflow, ContinuousClock.now < detectDeadline {
            Darwin.usleep(1_000)
        }
        #expect(endpoint.didOverflow)
        #expect(endpoint.isOpen)

        // Direct send() must suppress the write synchronously via !didOverflow before the consumer runs.
        endpoint.send(.show(pane: "About"))
        endpoint.close(disconnectPipes: true)
        let written = output.fileHandleForReading.readDataToEndOfFile()
        #expect(written.isEmpty, "direct send() on an overflowed endpoint must write zero bytes before the consumer runs")
    }

    @Test("Renaming the process to its own name succeeds")
    func processDisplayName() throws {
        let name = try #require(NSRunningApplication.current.localizedName)
        #expect(ProcessDisplayName.set(name))
    }
}
