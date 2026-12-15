//
//  ProfileSwitchAnnouncerTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import Testing
@testable import Thaw
import ThawModuleKit

@MainActor
@Suite("Profile switch announcer", .serialized)
struct ProfileSwitchAnnouncerTests {
    private func makeEvent() -> ProfileSwitch {
        ProfileSwitch(profileID: UUID(), profileName: "Work", previousProfileID: nil, previousProfileName: nil)
    }

    /// The Scripts module's bundle ID under the test host.
    private func scriptsBundleID() throws -> String {
        try SavedScripts.domain(hostBundleIdentifier: #require(Bundle.main.bundleIdentifier))
    }

    /// Runs body with the Scripts module disconnected and nothing held, returning the phases delivered to `.scripts`.
    private func sent(_ body: () throws -> Void) throws -> [(phase: ProfileSwitch.Phase, switchID: UUID)] {
        var delivered: [(ProfileSwitch.Phase, UUID)] = []
        let original = ProfileSwitchAnnouncer.deliverEvent
        defer {
            ProfileSwitchAnnouncer.deliverEvent = original
            ProfileSwitchAnnouncer.setScriptsRunning(false)
            ProfileSwitchAnnouncer.setScriptsEnabled(false)
        }
        ProfileSwitchAnnouncer.setScriptsEnabled(true)
        ProfileSwitchAnnouncer.setScriptsRunning(true)
        ProfileSwitchAnnouncer.deliverEvent = { _, _ in }
        ProfileSwitchAnnouncer.scriptsListening()
        try ProfileSwitchAnnouncer.moduleQuit(bundleIdentifier: scriptsBundleID())
        ProfileSwitchAnnouncer.deliverEvent = { role, event in
            if role == .scripts, case let .profileSwitch(_, switchID, phase, _) = event {
                delivered.append((phase, switchID))
            }
        }
        try body()
        return delivered
    }

    @Test("A switch made before the Scripts module is ready is sent once with matching switchID when it connects")
    func holdsUntilScriptsListens() throws {
        let event = makeEvent()
        let delivered = try sent {
            ProfileSwitchAnnouncer.post(.willApply, event)
            ProfileSwitchAnnouncer.post(.didApply, event)
            ProfileSwitchAnnouncer.scriptsListening()
            // Duplicate ready drains nothing.
            ProfileSwitchAnnouncer.scriptsListening()
        }
        #expect(delivered.map(\.phase) == [.willApply, .didApply])
        #expect(delivered.map(\.switchID) == [event.switchID, event.switchID])
    }

    @Test("Active profile reaches Triggers on snapshot and on a committed apply, not from didApply, even while Scripts is disconnected")
    func announcesActiveProfileToEveryModule() throws {
        let event = makeEvent()
        var triggersEvents: [ModuleHostEvent] = []
        let original = ProfileSwitchAnnouncer.deliverEvent
        defer {
            ProfileSwitchAnnouncer.deliverEvent = original
            ProfileSwitchAnnouncer.setScriptsEnabled(false)
        }
        ProfileSwitchAnnouncer.deliverEvent = { _, _ in }
        ProfileSwitchAnnouncer.scriptsListening()
        try ProfileSwitchAnnouncer.moduleQuit(bundleIdentifier: scriptsBundleID())
        ProfileSwitchAnnouncer.deliverEvent = { role, hostEvent in
            if role == .triggers {
                triggersEvents.append(hostEvent)
            }
        }

        ProfileSwitchAnnouncer.peerDidBecomeReady(.triggers)
        #expect(triggersEvents.count == 1)
        if case let .activeProfileChanged(_, _, _, _, _, origin) = triggersEvents.first {
            #expect(origin == .snapshot)
        } else {
            Issue.record("Expected initial .snapshot activeProfileChanged")
        }

        ProfileSwitchAnnouncer.post(.willApply, event)
        #expect(triggersEvents.count == 1)

        ProfileSwitchAnnouncer.post(.didApply, event)
        // The script hook doesn't publish the active profile; a committed apply does (PRF-019).
        #expect(triggersEvents.count == 1)
        ProfileSwitchAnnouncer.postCommittedActive(event)
        #expect(triggersEvents.count == 2)
        if case let .activeProfileChanged(_, revision, id, name, _, origin) = triggersEvents.last {
            #expect(revision >= 1)
            #expect(id == event.profileID)
            #expect(name == event.profileName)
            #expect(origin == .profileApply(requestID: nil))
        } else {
            Issue.record("Expected .profileApply activeProfileChanged for a committed apply")
        }
        // A trigger's apply that left only its settings clears the active profile, tagged with its request.
        ProfileSwitchAnnouncer.postCommittedActive(nil, triggerRequestID: "trigger-request")
        #expect(triggersEvents.count == 3)
        if case let .activeProfileChanged(_, _, id, _, _, origin) = triggersEvents.last {
            #expect(id == nil)
            #expect(origin == .clearedMixed(requestID: "trigger-request"))
        } else {
            Issue.record("Expected .clearedMixed activeProfileChanged for a settings-only apply")
        }
    }

    @Test("Quitting broadcasts authenticated hostQuitting over the event channel")
    func announcesQuit() {
        var events: [(ModuleIdentifier?, ModuleHostEvent)] = []
        let original = ProfileSwitchAnnouncer.deliverEvent
        defer { ProfileSwitchAnnouncer.deliverEvent = original }
        ProfileSwitchAnnouncer.deliverEvent = { role, hostEvent in
            events.append((role, hostEvent))
        }

        ProfileSwitchAnnouncer.announceQuit()

        #expect(events.count == 1)
        #expect(events.first?.0 == nil)
        if case .hostQuitting = events.first?.1 {
            // Expected.
        } else {
            Issue.record("Expected hostQuitting event")
        }
    }

    @Test("Stopping every module at quit announces hostQuitting before stopping any verifying or running module (Sol B5)")
    func stopAllAnnouncesBeforeStopping() async throws {
        let system = ModuleHostTests.FakeSystem()
        let triggersURL = system.addModule("triggers")
        let widgetsURL = system.addModule("widgets")
        system.savedEnabled = ["triggers", "widgets"]

        // Hold Widgets in `.launching(.verifying)` while Triggers is `.running`.
        let (verifyGate, releaseVerify) = AsyncStream<Void>.makeStream()
        let verifyStarted = AsyncStream<Void>.makeStream()
        system.verifyProcessOverride = { process, _, _, _ in
            if process.pid == 102 {
                verifyStarted.continuation.yield()
                for await _ in verifyGate {}
            }
            return .verified
        }

        var effects: [String] = []
        let host = ModuleHost(environment: system.environment())
        host.remote = { nil }
        host.refresh()
        await host.start(triggersURL)
        #expect(host.modules[triggersURL]?.state == .running(101))

        let widgetsTask = Task { await host.start(widgetsURL) }
        for await _ in verifyStarted.stream { break }

        system.onHostQuitAnnounced = {
            effects.append("announceQuit:phase=\(host.hostPhase)")
        }
        system.onTerminate = { pid in
            effects.append("terminate:\(pid)")
        }

        host.stopAll()
        releaseVerify.finish()
        await widgetsTask.value

        let announceIndex = try #require(effects.firstIndex(of: "announceQuit:phase=quittingDrain"))
        let term101 = try #require(effects.firstIndex(of: "terminate:101"))
        let term102 = try #require(effects.firstIndex(of: "terminate:102"))
        #expect(announceIndex < term101, "hostQuitting must be announced AFTER prepareForHostQuit and BEFORE stopping running Triggers")
        #expect(announceIndex < term102, "hostQuitting must be announced BEFORE stopping verifying Widgets (Sol B5)")
    }

    @Test("Normal quit (AppDelegate.announceQuit) and restart (AppState.prepareForRestartExit) prepare host quit before announcing and never count crashes or relaunch (Carbon 2, Sol B5)")
    func quitRequestAnnouncesFirst() async throws {
        // 1. Effect-order test of normal quit (AppDelegate.announceQuit -> module exits during restore -> stopAll):
        let quitSystem = ModuleHostTests.FakeSystem()
        let triggersURL = quitSystem.addModule("triggers")
        quitSystem.savedEnabled = ["triggers"]
        var quitEffects: [String] = []
        let quitHost = ModuleHost(environment: quitSystem.environment())
        quitHost.remote = { nil }
        quitHost.refresh()
        await quitHost.start(triggersURL)
        #expect(quitHost.modules[triggersURL]?.state == .running(101))
        quitSystem.onHostQuitAnnounced = {
            quitEffects.append("announceQuit:phase=\(quitHost.hostPhase)")
        }
        quitSystem.onTerminate = { pid in quitEffects.append("terminate:\(pid)") }

        let delegate = AppDelegate()
        delegate.appState.moduleHost = quitHost
        let replyReceived = ModuleHostTests.TestGate()
        var replies: [Bool] = []
        delegate.termination.reply = { _, shouldTerminate in
            replies.append(shouldTerminate)
            replyReceived.open()
        }
        let reply = delegate.applicationShouldTerminate(NSApp)
        let timeoutTask = try #require(delegate.termination.timeoutTask)

        #expect(reply == .terminateLater, "Normal quit must enter applicationShouldTerminate cleanly")
        #expect(quitEffects == ["announceQuit:phase=quittingDrain"], "applicationShouldTerminate must call prepareForHostQuit() before broadcasting hostQuitting, with zero stop effects")
        #expect(quitHost.hostPhase == .quittingDrain)
        // Triggers exits upon hearing hostQuitting (before applicationWillTerminate calls stopAll):
        // must NOT record a crash or arm a restart timer!
        quitSystem.exit(101)
        for _ in 0 ..< 50 where quitHost.modules[triggersURL]?.state != .stopped {
            await Task.yield()
        }
        #expect(quitHost.modules[triggersURL]?.state == .stopped)
        #expect(quitHost.slots["triggers"]?.crashes.isEmpty == true, "Quit exit must never record a crash")
        #expect(quitSystem.waits.isEmpty, "Quit exit must never arm a restart timer")
        #expect(quitSystem.launchesBegun == 1, "Quit exit must never relaunch Triggers mid-quit")
        quitHost.stopAll()
        #expect(quitSystem.hostQuitAnnouncements == 1, "stopAll after applicationShouldTerminate must not double-announce hostQuitting")

        await replyReceived.wait()
        await timeoutTask.value
        #expect(replies == [true])

        // 2. Effect-order test of restart (AppState.prepareForRestartExit) at the restore await boundary (Sol S2, Carbon 3):
        let restartSystem = ModuleHostTests.FakeSystem()
        let widgetsURL = restartSystem.addModule("widgets")
        let triggersRestartURL = restartSystem.addModule("triggers")
        restartSystem.savedEnabled = ["widgets", "triggers"]
        let vGate = ModuleHostTests.TestGate()
        let vStarted = ModuleHostTests.TestGate()
        restartSystem.verifyProcessOverride = { process, _, _, _ in
            if process.bundleIdentifier == "com.thaw.module.widgets" {
                await MainActor.run { vStarted.open() }
                await vGate.wait()
            }
            return .verified
        }
        var restartEffects: [String] = []
        let restartHost = ModuleHost(environment: restartSystem.environment())
        restartHost.remote = { nil }
        restartHost.refresh()
        await restartHost.start(triggersRestartURL)
        #expect(restartHost.modules[triggersRestartURL]?.state == .running(101))
        let wTask = Task { await restartHost.start(widgetsURL) }
        await vStarted.wait()

        restartSystem.onHostQuitAnnounced = {
            restartEffects.append("announceQuit:phase=\(restartHost.hostPhase)")
        }
        restartSystem.onTerminate = { pid in
            restartEffects.append("terminate:\(pid)")
        }
        let restartAppState = AppState()
        restartAppState.moduleHost = restartHost
        var phaseDuringRestore: ModuleHost.HostPhase?
        var effectsDuringRestore: [String] = []
        await restartAppState.prepareForRestartExit {
            phaseDuringRestore = restartHost.hostPhase
            effectsDuringRestore = restartEffects
            // Running Triggers (101) exits during restoreBlockedItems BEFORE stopAll(): must not count as a crash or relaunch!
            restartSystem.exit(101)
            for _ in 0 ..< 50 where restartHost.modules[triggersRestartURL]?.state != .stopped {
                await Task.yield()
            }
            return 0
        }
        vGate.open()
        await wTask.value

        #expect(phaseDuringRestore == .quittingDrain, "prepareForRestartExit must call beginHostQuitAnnouncement() BEFORE restoreBlockedItems awaits")
        #expect(effectsDuringRestore == ["announceQuit:phase=quittingDrain"], "hostQuitting must be broadcast before restoreBlockedItems awaits, ahead of stopAll()")
        let rAnnounce = try #require(restartEffects.firstIndex(of: "announceQuit:phase=quittingDrain"))
        let rTerm = try #require(restartEffects.firstIndex(of: "terminate:102"))
        #expect(rAnnounce < rTerm, "Restart path must prepareForHostQuit and announce hostQuitting before stopping any verifying module")
        #expect(restartHost.slots["triggers"]?.crashes.isEmpty == true, "Exit during restore await must not count as a crash")
        #expect(restartHost.slots["widgets"]?.crashes.isEmpty == true)
        #expect(restartSystem.waits.isEmpty, "Exit during restore await must not arm a restart timer")
        #expect(restartSystem.launchesBegun == 2)
    }

    @MainActor
    private final class Box<Value> {
        var value: Value
        init(_ value: Value) {
            self.value = value
        }
    }

    @Test("#422 r9 criterion: while the owned Scripts verifies, enrollment waits and an unowned sender is refused; its one ready drains the original switch")
    func ownedScriptsReadyDrainsOriginalBacklogAfterUnownedSenderIsRefused() async throws {
        var delivered: [(phase: ProfileSwitch.Phase, switchID: UUID)] = []
        let originalDeliver = ProfileSwitchAnnouncer.deliverEvent
        defer {
            ProfileSwitchAnnouncer.deliverEvent = originalDeliver
            ProfileSwitchAnnouncer.setScriptsRunning(false)
            ProfileSwitchAnnouncer.setScriptsEnabled(false)
        }
        ProfileSwitchAnnouncer.setScriptsRunning(false)
        ProfileSwitchAnnouncer.setScriptsEnabled(false)
        ProfileSwitchAnnouncer.deliverEvent = { role, event in
            if role == .scripts, case let .profileSwitch(_, switchID, phase, _) = event {
                delivered.append((phase, switchID))
            }
        }

        let system = ModuleHostTests.FakeSystem()
        let scriptsURL = system.addModule("automation")
        system.savedEnabled = ["automation"]
        let verifyEntered = ModuleHostTests.TestGate()
        let verifyGate = ModuleHostTests.TestGate()
        system.verifyProcessOverride = { _, _, _, _ in
            await MainActor.run { verifyEntered.open() }
            await verifyGate.wait()
            return .verified
        }
        let runningStates = Box<[Bool]>([])
        var env = system.environment()
        env.setScriptsEnabled = ProfileSwitchAnnouncer.setScriptsEnabled
        env.setScriptsRunning = { running in
            runningStates.value.append(running)
            ProfileSwitchAnnouncer.setScriptsRunning(running)
        }
        let host = ModuleHost(environment: env)
        host.remote = { nil }
        host.refresh()

        // 1. A switch made while Scripts is enabled but not yet running is held.
        let event = makeEvent()
        ProfileSwitchAnnouncer.post(.willApply, event)
        ProfileSwitchAnnouncer.post(.didApply, event)
        #expect(delivered.isEmpty)

        // 2. With the owned instance held in `.launching(.verifying)`, enrollment for `.scripts` waits on the launch.
        let startTask = Task { await host.start(scriptsURL) }
        await verifyEntered.wait()
        let waitersBefore = launchWaiterCount(host, "automation")
        let enrollmentTask = Task { () -> (enrollment: HostPeerEnrollment, gateOpenAtResume: Bool) in
            let enrollment = await host.resolvePeerEnrollment(for: .scripts)
            // Read the instant the enrollment resumes, before the peer could send `ready`.
            return (enrollment, runningStates.value.last == true)
        }
        let registerDeadline = ContinuousClock.now + .seconds(5)
        while launchWaiterCount(host, "automation") == waitersBefore, ContinuousClock.now < registerDeadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(launchWaiterCount(host, "automation") == waitersBefore + 1, "Enrollment must wait on the in-flight launch")

        // 3. Verification completes: the verified-running gate is open before the enrollment continues.
        verifyGate.open()
        let (enrollment, gateOpenAtResume) = await enrollmentTask.value
        await startTask.value
        #expect(host.modules[scriptsURL]?.state == .running(101))
        #expect(gateOpenAtResume, "Scripts must be marked running before its enrollment continues")
        #expect(enrollment.trackedProcess?.pid == 101)
        #expect(enrollment.trackedProcess?.startTime == 101 * 10_000)

        // 4. Against that enrollment, a sender that isn't the owned instance is refused, and the owned one admitted.
        let hostID = try #require(Bundle.main.bundleIdentifier)
        func decision(pid: pid_t, startTime: UInt64) -> ModuleEventTrust.Decision {
            ModuleEventTrust.evaluateHostPeer(
                peer: AnchoredTeam.PeerIdentity(
                    pid: pid,
                    euid: 501,
                    asid: 7,
                    pidVersion: 1,
                    bundleIdentifier: "\(hostID)\(ModuleLaunchEnvironment.moduleBundleSeparator)automation",
                    bundleURL: scriptsURL,
                    team: "TEAM",
                    isCodeValid: true
                ),
                peerStartTime: startTime,
                ownSigning: .team("TEAM"),
                ownBundleIdentifier: hostID,
                ownUID: 501,
                ownAuditSession: 7,
                enrollment: { _ in enrollment }
            )
        }
        #expect(decision(pid: 900, startTime: 9_000_000) == .deny("peer-pid-mismatch-with-tracked"))
        #expect(decision(pid: 101, startTime: 101 * 10_000) == .allow(.scripts))
        #expect(delivered.isEmpty, "Nothing drains before the owned instance says it's ready")

        // 5. The owned instance's single `ready` drains the original held switch, in order.
        ProfileSwitchAnnouncer.peerDidBecomeReady(.scripts)
        #expect(delivered.map(\.phase) == [.willApply, .didApply])
        #expect(delivered.map(\.switchID) == [event.switchID, event.switchID])
    }

    private func launchWaiterCount(_ host: ModuleHost, _ identifier: String) -> Int {
        guard case let .launching(attempt) = host.slots[identifier]?.slot else { return -1 }
        return attempt.waiters.count
    }

    @Test("Nothing is sent while the Scripts module is gone")
    func holdsWhileScriptsIsGone() throws {
        let event = makeEvent()
        let delivered = try sent {
            ProfileSwitchAnnouncer.post(.willApply, event)
        }
        #expect(delivered.isEmpty)
    }

    @Test("Once Scripts is ready, a switch goes out at once, and another module quitting changes nothing")
    func sendsWhileListening() throws {
        let event = makeEvent()
        let delivered = try sent {
            ProfileSwitchAnnouncer.scriptsListening()
            ProfileSwitchAnnouncer.moduleQuit(bundleIdentifier: "com.example.Thaw.module.widgets")
            ProfileSwitchAnnouncer.post(.didApply, event)
        }
        #expect(delivered.map(\.phase) == [.didApply])
    }

    @Test("ProfileSwitchAnnouncer uses zero DistributedNotificationCenter posts or observers")
    func usesZeroDistributedNotifications() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Thaw/Modules/ProfileSwitchAnnouncer.swift"), encoding: .utf8)
        #expect(!source.contains("DistributedNotificationCenter.default()"))
        #expect(!source.contains("postNotificationName"))
        #expect(!source.contains("addObserver"))
    }
}
