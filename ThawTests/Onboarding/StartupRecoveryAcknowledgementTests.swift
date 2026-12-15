//
//  StartupRecoveryAcknowledgementTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import Testing
@testable import Thaw

/// Startup recovery host acknowledgement, rearm on rejection, pre-appearance grant handling,
/// cross-process Reduced Mode selection, and first-run onboarding preservation (wringer 04#1.5, RC6).
@MainActor
@Suite("Startup recovery acknowledgement and onboarding preservation", .serialized, .scratchDefaults)
struct StartupRecoveryAcknowledgementTests {
    typealias Inputs = RecoveryAutoFinish.Inputs

    @Test("Pre-appearance grant resolves .recovery, seeds sawMissing, launches engine once, and clears pending state")
    func preAppearanceGrantAutoFinishesOnce() async {
        Defaults.set(true, forKey: .hasCompletedFirstLaunch)
        Defaults.set(true, forKey: .hasSeenOnboarding)
        Defaults.set(Constants.currentOnboardingVersion, forKey: .onboardingVersion)
        ReducedModeController.isChosen = false

        let stubbed = StubPermissions(granted: false)
        let launches = AppState.LaunchRecord()
        await AppPermissions.$forTesting.withValue(stubbed.permissions) {
            await AppState.$launchesForTesting.withValue(launches) {
                let appState = AppState()
                appState.launch(withPermissions: false)
                #expect(appState.pendingAccessRecovery, "returning user missing AX sets pendingAccessRecovery")
                #expect(launches.asked == [false])

                // Grant arrives BEFORE the recovery window appears.
                stubbed.setGranted(true)
                #expect(
                    appState.onboardingStage() == .recovery,
                    "pendingAccessRecovery keeps stage at .recovery so startup recovery finishes and launches the engine"
                )

                var autoFinish = ThawPermissionsView.initialAutoFinish(isStartupRecovery: appState.pendingAccessRecovery)
                let preAppearanceFired = autoFinish.note(Inputs(granted: true, held: false))
                #expect(
                    preAppearanceFired,
                    "startup recovery seeds sawMissing so pre-appearance grant fires immediately (RC6)"
                )

                let acknowledged = await appState.requestAccessRecoveryFinish(automatic: true)
                autoFinish.completeAttempt(acknowledged ? .acknowledged : .rejected)
                #expect(acknowledged)
                #expect(appState.engineLaunchRequested)
                #expect(!appState.pendingAccessRecovery)
                #expect(launches.asked == [false, true], "engine launches exactly once")
                #expect(launches.settingsOpenings == 0, "automatic finish opens no Settings window")
                let duplicateFired = autoFinish.note(Inputs(granted: true, held: false))
                #expect(
                    !duplicateFired,
                    "acknowledged finish suppresses any duplicate attempt"
                )
            }
        }
        stubbed.permissions.stopAllChecks()
    }

    @Test("Rejected host acknowledgement keeps window and pendingAccessRecovery, clears only inFlight, and succeeds on re-grant")
    func rejectedAcknowledgementRearmsAndSucceedsOnRetry() async {
        Defaults.set(true, forKey: .hasCompletedFirstLaunch)
        Defaults.set(true, forKey: .hasSeenOnboarding)
        Defaults.set(Constants.currentOnboardingVersion, forKey: .onboardingVersion)
        ReducedModeController.isChosen = false

        let stubbed = StubPermissions(granted: false)
        let launches = AppState.LaunchRecord()
        await AppPermissions.$forTesting.withValue(stubbed.permissions) {
            await AppState.$launchesForTesting.withValue(launches) {
                let appState = AppState()
                appState.launch(withPermissions: false)
                #expect(appState.pendingAccessRecovery)

                var autoFinish = ThawPermissionsView.initialAutoFinish(isStartupRecovery: true)
                let firstFired = autoFinish.note(Inputs(granted: true, held: false))
                #expect(firstFired)
                let whileInFlightFired = autoFinish.note(Inputs(granted: true, held: false))
                #expect(!whileInFlightFired, "duplicate trigger suppressed while inFlight")

                // Host sees grant gone (e.g. lost under approval dialog) and refuses to close.
                let firstAck = await appState.requestAccessRecoveryFinish(automatic: true)
                #expect(!firstAck, "ungranted host must refuse finish")
                #expect(appState.pendingAccessRecovery, "host keeps pendingAccessRecovery on rejection")
                #expect(!appState.engineLaunchRequested)

                // Clearing only inFlight rearms RecoveryAutoFinish for the next grant.
                autoFinish.completeAttempt(firstAck ? .acknowledged : .rejected)
                let rearmedFired = autoFinish.note(Inputs(granted: true, held: false))
                #expect(rearmedFired, "rearmed after host rejection")

                stubbed.setGranted(true)
                let secondAck = await appState.requestAccessRecoveryFinish(automatic: true)
                autoFinish.completeAttempt(secondAck ? .acknowledged : .rejected)
                #expect(secondAck)
                #expect(appState.engineLaunchRequested)
                #expect(!appState.pendingAccessRecovery)
                #expect(launches.asked == [false, true])
                let afterAckFired = autoFinish.note(Inputs(granted: true, held: false))
                #expect(!afterAckFired, "stays permanently finished once acknowledged")
            }
        }
        stubbed.permissions.stopAllChecks()
    }

    @Test("Cross-process Reduced Mode choice applies synchronously in completeFinish without waiting for defaults debounce (RC6)")
    func crossProcessReducedModeChoiceAppliesSynchronously() async throws {
        Defaults.set(true, forKey: .hasCompletedFirstLaunch)
        Defaults.set(true, forKey: .hasSeenOnboarding)
        Defaults.set(Constants.currentOnboardingVersion, forKey: .onboardingVersion)
        ReducedModeController.isChosen = false
        defer { ReducedModeController.isChosen = false }

        let stubbed = StubPermissions(granted: false)
        let launches = AppState.LaunchRecord()
        try await AppPermissions.$forTesting.withValue(stubbed.permissions) {
            try await AppState.$launchesForTesting.withValue(launches) {
                let appState = AppState()
                appState.launch(withPermissions: false)
                #expect(appState.pendingAccessRecovery)
                #expect(!ReducedModeController.isChosen)

                let feature = OnboardingLink.app(appState)
                let handler = try #require(feature.requests[OnboardingLink.finish])
                let payload = try #require(SettingsLinkPayload.encode(
                    OnboardingLink.Finish(opensSettings: false, choseReducedMode: true)
                ))
                let rawAnswer = try await handler(payload)
                let answer = try #require(SettingsLinkPayload.decode(OnboardingLink.Answer.self, from: rawAnswer))

                #expect(answer.closesWindow, "choosing Reduced Mode from child process closes recovery window immediately")
                #expect(ReducedModeController.isChosen, "host records Reduced Mode choice synchronously before starting it")
                #expect(!appState.pendingAccessRecovery)
                #expect(launches.asked == [false, false])
            }
        }
        stubbed.permissions.stopAllChecks()
    }

    @Test("First-run and upgrade onboarding are never hijacked into recovery and always persist seen state (RC6)")
    func onboardingPreservedWithoutDuplicateEngineLaunch() {
        Defaults.set(false, forKey: .hasCompletedFirstLaunch)
        Defaults.set(false, forKey: .hasSeenOnboarding)
        Defaults.set(0, forKey: .onboardingVersion)
        ReducedModeController.isChosen = false

        let stubbed = StubPermissions(granted: true)
        let launches = AppState.LaunchRecord()
        AppPermissions.$forTesting.withValue(stubbed.permissions) {
            AppState.$launchesForTesting.withValue(launches) {
                let appState = AppState()
                #expect(appState.notePendingAccessRecoveryIfNeeded(), "first-run owes tour")
                #expect(!appState.pendingAccessRecovery, "first-run onboarding must not enter pendingAccessRecovery")
                #expect(appState.onboardingStage() == .onboarding(skipsAccessStep: true))

                // Simulate AppDelegate having already launched the engine because Accessibility was already granted.
                appState.launch(withPermissions: true)
                #expect(launches.asked == [true])

                let answer = appState.completeFinish(
                    OnboardingLink.Finish(completesWelcome: true)
                )
                #expect(answer.closesWindow)
                #expect(Defaults.bool(forKey: .hasSeenOnboarding), "completeOnboarding still persists seen state")
                #expect(Defaults.integer(forKey: .onboardingVersion) == Constants.currentOnboardingVersion)
                #expect(launches.asked == [true], "already-requested engine launch is not duplicated")
            }
        }
        stubbed.permissions.stopAllChecks()
    }

    @Test("Reduced Mode startup skips pendingAccessRecovery")
    func reducedModeStartupSkipsRecovery() {
        Defaults.set(true, forKey: .hasCompletedFirstLaunch)
        Defaults.set(true, forKey: .hasSeenOnboarding)
        Defaults.set(Constants.currentOnboardingVersion, forKey: .onboardingVersion)
        ReducedModeController.isChosen = true
        defer { ReducedModeController.isChosen = false }

        let stubbed = StubPermissions(granted: false)
        let launches = AppState.LaunchRecord()
        AppPermissions.$forTesting.withValue(stubbed.permissions) {
            AppState.$launchesForTesting.withValue(launches) {
                let appState = AppState()
                appState.launch(withPermissions: false)
                #expect(!appState.pendingAccessRecovery, "Reduced Mode startup does not await access recovery")

                // Leaving Reduced Mode without Accessibility arms pendingAccessRecovery for full-app switch.
                ReducedModeController.isChosen = false
                appState.completeFirstLaunchSetup()
                #expect(appState.pendingAccessRecovery)
                #expect(!appState.accessRecoveryWindowOpened)
            }
        }
        stubbed.permissions.stopAllChecks()
    }

    @Test("A rejected held reply retries against a fresh grant, including with no delivered transition", arguments: [false, true])
    func heldRejectionRechecksFreshEligibility(deliverRegrant: Bool) async throws {
        let state = ThawPermissionsView.initialAutoFinish(isStartupRecovery: true)
        let surface = RecoveryFinishRequest(state: state, sleepBeforeRetry: {})
        let reply = HeldRecoveryReply()
        defer { reply.reject() }
        let eligible = Inputs(granted: true, held: false)
        var refreshes = 0
        let refresh = {
            refreshes += 1
            return eligible
        }

        let flight = try #require(surface.note(eligible, refresh: refresh, send: reply.send))
        try #require(await settingsLinkWait { reply.isHeld })
        if deliverRegrant {
            #expect(surface.note(Inputs(granted: false, held: false), refresh: refresh, send: reply.send) == nil)
            #expect(surface.note(eligible, refresh: refresh, send: reply.send) == nil)
        }
        reply.reject()
        await flight.value

        #expect(reply.requests == 2)
        #expect(refreshes == 3, "read eligibility before sending, after rejection and after the backoff")
        #expect(surface.state.acknowledged)
    }

    @Test("A hold that opens before the task's first turn stops its first send")
    func firstRecoverySendRechecksEligibility() async throws {
        let surface = RecoveryFinishRequest(state: RecoveryAutoFinish(sawMissing: true), sleepBeforeRetry: {})
        let eligible = Inputs(granted: true, held: false)
        var held = false
        var sends = 0
        let flight = try #require(surface.note(eligible, refresh: { Inputs(granted: true, held: held) }, send: {
            sends += 1
            return .acknowledged
        }))
        held = true
        await flight.value
        #expect(sends == 0 && !surface.state.inFlight)
    }

    @Test("Stable eligible inputs have a bounded number of failed finish retries", arguments: [
        RecoveryAutoFinish.AttemptOutcome.rejected, .transportFailed,
    ])
    func eligibleFinishRetriesAreBounded(outcome: RecoveryAutoFinish.AttemptOutcome) async throws {
        let surface = RecoveryFinishRequest(state: RecoveryAutoFinish(sawMissing: true), sleepBeforeRetry: {})
        let eligible = Inputs(granted: true, held: false)
        var requests = 0
        let flight = try #require(surface.note(eligible, refresh: { eligible }, send: {
            requests += 1
            return outcome
        }))
        await flight.value
        #expect(requests == RecoveryAutoFinish.maxRetries + 1)
        #expect(!surface.state.inFlight && !surface.state.acknowledged)
    }

    @Test("A reply from a cancelled surface cannot retry or update a newer finish")
    func cancelledRecoverySurfaceIgnoresItsHeldReply() async throws {
        let surface = RecoveryFinishRequest(state: RecoveryAutoFinish(sawMissing: true), sleepBeforeRetry: {})
        let reply = HeldRecoveryReply()
        defer { reply.reject() }
        let eligible = Inputs(granted: true, held: false)
        var staleRefreshes = 0
        let first = try #require(surface.note(eligible, refresh: {
            staleRefreshes += 1
            return eligible
        }, send: reply.send))
        try #require(await settingsLinkWait { reply.isHeld })
        surface.cancel()
        #expect(first.isCancelled)

        let next = try #require(surface.note(eligible, refresh: { eligible }, send: { .acknowledged }))
        await next.value
        reply.reject()
        await first.value

        #expect(reply.requests == 1)
        #expect(staleRefreshes == 1, "only the pre-send read may run")
        #expect(surface.state.acknowledged)
    }

    @Test("The Settings finish transport distinguishes cancellation from refusal and disconnection")
    func settingsFinishTransportOutcomes() async {
        #expect(await OnboardingLink.transportOutcome { throw CancellationError() } == .cancelled)
        #expect(await OnboardingLink.transportOutcome { throw CocoaError(.fileReadUnknown) } == .transportFailed)
        #expect(await OnboardingLink.transportOutcome { OnboardingLink.Answer(closesWindow: false) } == .rejected)
        #expect(await OnboardingLink.transportOutcome { OnboardingLink.Answer(closesWindow: true) } == .acknowledged)
    }

    @Test("Late Reduced Mode finish after engine admission cannot persist Reduced Mode")
    func staleReducedModeFinishIsIgnored() {
        let stubbed = StubPermissions(granted: true)
        defer { stubbed.permissions.stopAllChecks() }
        ReducedModeController.isChosen = false
        AppPermissions.$forTesting.withValue(stubbed.permissions) {
            AppState.$launchesForTesting.withValue(AppState.LaunchRecord()) {
                let appState = AppState()
                appState.launch(withPermissions: true)
                let late = appState.completeFinish(OnboardingLink.Finish(opensSettings: false, choseReducedMode: true))
                #expect(late.closesWindow)
                #expect(!ReducedModeController.isChosen)
            }
        }
    }

    @Test("Pre-appearance grant with acknowledgement held keeps recovery window unclosable (Sol 5)")
    func preAppearanceGrantKeepsWindowUnclosableUntilAcknowledged() {
        let testWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        #expect(!PermissionsWindow.allowsUserClose(permissionsState: .hasRequired, pendingAccessRecovery: true))
        PermissionsWindow.applyClosePolicy(to: testWindow, permissionsState: .hasRequired, pendingAccessRecovery: true)
        #expect(!testWindow.styleMask.contains(.closable), "Cmd+W / close mask must be disabled while awaiting ack")
        // Without .closable, macOS 27 drops the close button; before that it hid it. Either way there's nothing to press.
        #expect(testWindow.standardWindowButton(.closeButton)?.isHidden ?? true)

        #expect(PermissionsWindow.allowsUserClose(permissionsState: .hasRequired, pendingAccessRecovery: false))
        PermissionsWindow.applyClosePolicy(to: testWindow, permissionsState: .hasRequired, pendingAccessRecovery: false)
        #expect(testWindow.styleMask.contains(.closable))
        #expect(testWindow.standardWindowButton(.closeButton)?.isHidden == false)
    }
}

@MainActor
private final class HeldRecoveryReply {
    private(set) var requests = 0
    private var held: CheckedContinuation<RecoveryAutoFinish.AttemptOutcome, Never>?
    var isHeld: Bool { held != nil }

    func send() async -> RecoveryAutoFinish.AttemptOutcome {
        requests += 1
        guard requests == 1 else { return .acknowledged }
        return await withCheckedContinuation { held = $0 }
    }

    func reject() {
        let reply = held
        held = nil
        reply?.resume(returning: .rejected)
    }
}

/// Minimal stubbed `AppPermissions` that flips Accessibility grant without touching TCC.
@MainActor
private final class StubPermissions {
    let permissions: AppPermissions
    private let checkBox: GrantedBox

    init(granted: Bool) {
        let checkBox = GrantedBox(granted)
        self.checkBox = checkBox
        let axStub = PermissionStub(
            check: { checkBox.value },
            request: { completion in completion(false, true) },
            asyncCheck: { checkBox.value },
            openURL: { _ in }
        )
        let deniedStub = PermissionStub(
            check: { false },
            request: { completion in completion(false, true) },
            asyncCheck: { false },
            openURL: { _ in }
        )
        permissions = AppPermissions(
            accessibility: AccessibilityPermission(stub: axStub),
            screenRecording: ScreenRecordingPermission(stub: deniedStub),
            fullDiskAccess: FullDiskAccessPermission(stub: deniedStub),
            controlCenterAppList: ControlCenterAppListPermission(stub: deniedStub)
        )
    }

    func setGranted(_ value: Bool) {
        checkBox.value = value
        permissions.refreshPermissionsState()
    }
}

private final class GrantedBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Bool
    init(_ value: Bool) { storage = value }
    var value: Bool {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}
