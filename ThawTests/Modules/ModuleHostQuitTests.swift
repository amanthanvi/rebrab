//
//  ModuleHostQuitTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import os
import Testing
@testable import Thaw
import ThawModuleKit

@MainActor
@Suite("Module host quit draining and peer enrollment", .serialized)
struct ModuleHostQuitTests {
    /// Records the module event channel effects the host asks for, on top of `ModuleHostTests.FakeSystem`.
    @MainActor
    private final class ChannelProbe {
        var disconnectedModules: [ModuleIdentifier] = []
        var markedQuittingCount = 0
        var serverStartedCount = 0
        var serverStoppedCount = 0
        var socketIntactChecks = 0
        var socketChecksFinished = 0
        var socketIntactGate: ModuleHostTests.TestGate?
        var disconnectOverride: ((ModuleIdentifier) -> Void)?
        var stopEventServerOverride: (() -> Void)?
    }

    @MainActor
    private final class Flag {
        var isSet = false
    }

    /// A host over `system` with the channel hooks recorded by `probe`. Every listed module is switched on unless the
    /// test saved a choice. `realAnnounce` routes the quit announcement to the real `ProfileSwitchAnnouncer.announceQuit()`.
    private func makeHost(
        _ system: ModuleHostTests.FakeSystem,
        probe: ChannelProbe,
        restartPolicy: ModuleRestartPolicy = ModuleRestartPolicy(window: 600, maxCrashes: 5, baseDelay: 1, maxDelay: 30),
        realAnnounce: Bool = false
    ) -> ModuleHost {
        system.savedEnabled = system.savedEnabled
            ?? Set(system.bundles.compactMap { system.infos[$0]?[ModuleManifest.identifierKey] as? String })
        var env = system.environment()
        env.startEventServer = { probe.serverStartedCount += 1 }
        env.ensureEventSocketIntact = {
            probe.socketIntactChecks += 1
            if let gate = probe.socketIntactGate {
                await gate.wait()
            }
            // The caller continues synchronously from here to its next suspension, so a test that sees this count
            // also sees whatever the caller did right after the check (a spawn or a reopen).
            probe.socketChecksFinished += 1
        }
        env.stopEventServer = {
            probe.serverStoppedCount += 1
            probe.stopEventServerOverride?()
        }
        env.disconnectModule = { role in
            probe.disconnectedModules.append(role)
            probe.disconnectOverride?(role)
        }
        env.markHostQuitting = { probe.markedQuittingCount += 1 }
        if realAnnounce {
            env.announceHostQuit = {
                system.hostQuitAnnouncements += 1
                ProfileSwitchAnnouncer.announceQuit()
            }
        }
        let host = ModuleHost(environment: env, restartPolicy: restartPolicy)
        host.remote = { nil }
        host.refresh()
        return host
    }

    private func waitUntil(
        _ label: String,
        timeout: Duration = .seconds(5),
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition(), "Timed out waiting: \(label)")
    }

    private func isIdle(_ host: ModuleHost, _ identifier: String) -> Bool {
        if case .idle = host.slots[identifier]?.slot { return true }
        return false
    }

    private func launchWaiterCount(_ host: ModuleHost, _ identifier: String) -> Int {
        guard case let .launching(attempt) = host.slots[identifier]?.slot else { return -1 }
        return attempt.waiters.count
    }

    private func isQuittingDrain(_ status: RoleEnrollmentStatus) -> Bool {
        if case .quittingDrain = status { return true }
        return false
    }

    @Test("M6 & Carbon R3: prepareForHostQuit prevents crash accounting on hostQuitting exit while keeping stragglers stoppable by stopAll")
    func hostQuitDrainingPreventsModuleExitFromSpendingCrashBudget() async {
        let system = ModuleHostTests.FakeSystem()
        system.nextPID = 200
        let triggers = system.addModule("triggers")
        let widgets = system.addModule("widgets")
        let scripts = system.addModule("automation")
        let probe = ChannelProbe()
        let host = makeHost(system, probe: probe)
        var quits: [String] = []
        host.onModuleQuit = { quits.append($0) }

        await host.start(triggers) // pid 201
        await host.start(widgets) // pid 202
        await host.start(scripts) // pid 203
        #expect(host.modules[triggers]?.state == .running(201))
        #expect(host.modules[widgets]?.state == .running(202))
        #expect(host.modules[scripts]?.state == .running(203))

        // Put Scripts into a crash-policy restart held on the restart wait before quit begins.
        let waitGate = ModuleHostTests.TestGate()
        system.waitTestGate = waitGate
        system.exit(203)
        await waitUntil("Scripts restart armed") { host.modules[scripts]?.state == .restarting && !system.waits.isEmpty }
        guard case let .idle(.restarting(restartToken, _), _, _) = host.slots["automation"]?.slot else {
            Issue.record("Scripts must be in a crash-policy restart")
            return
        }

        // Begin host quit draining (as AppDelegate.announceQuit does up to 2 s before stopAll).
        quits.removeAll()
        host.prepareForHostQuit()

        #expect(host.isHostQuitting)
        #expect(probe.markedQuittingCount == 1)
        #expect(system.scriptsBacklogEnabled.last == false)
        // Carbon R3: the restarting module is disarmed to .stopped, while running modules STAY .running for stopAll().
        #expect(host.modules[scripts]?.state == .stopped)
        #expect(host.modules[triggers]?.state == .running(201))
        #expect(host.modules[widgets]?.state == .running(202))

        // The restart timer firing after quit began must NOT launch Scripts (driven directly, so no wall-clock wait).
        let launchesBeforeRelease = system.launchesBegun
        waitGate.open()
        host.transition("automation", on: .restartTimerFired(opToken: restartToken))
        #expect(system.launchesBegun == launchesBeforeRelease)
        #expect(host.modules[scripts]?.state == .stopped)

        // Triggers exits cleanly on hearing hostQuitting BEFORE stopAll(): 0 crashes and 0 restarts.
        let waitsBeforeExit = system.waits.count
        system.exit(201)
        await waitUntil("Triggers exit settles") { host.modules[triggers]?.state == .stopped }
        #expect(quits == ["com.thaw.module.triggers"])
        #expect(host.slots["triggers"]?.crashes.isEmpty == true, "No crash is recorded during host quit draining")
        #expect(system.waits.count == waitsBeforeExit, "No crash restart wait during host quit draining")
        #expect(system.launchesBegun == launchesBeforeRelease, "No relaunch during host quit draining")

        // Straggler Widgets is still .running(202) when applicationWillTerminate calls stopAll(): it MUST be stopped.
        #expect(isQuittingDrain(host.currentEnrollmentStatus(for: .widgets)))
        host.stopAll()
        #expect(system.terminated == [202])
        #expect(host.modules[widgets]?.state == .stopped)
        #expect(probe.serverStoppedCount == 1)
        #expect(probe.disconnectedModules.isEmpty, "Quit never disconnects a peer ahead of the quit broadcast")
        // This host's announcement is a stub that never clears the map, so only stopAll's own clear empties it.
        #expect(host.currentEnrollmentStatus(for: .widgets) == .unavailable, "stopAll clears the map even without a quit broadcast")
    }

    @Test("Explicitly disabling Triggers severs its socket without sending hostQuitting and leaves host live for restore")
    func explicitTriggersDisableDoesNotSendHostQuittingAndAllowsRestore() async throws {
        let system = ModuleHostTests.FakeSystem()
        system.nextPID = 200
        let triggers = system.addModule("triggers")
        let probe = ChannelProbe()
        let host = makeHost(system, probe: probe)
        await host.start(triggers)

        var deliveredEvents: [(ModuleIdentifier?, ModuleHostEvent)] = []
        let originalDeliver = ProfileSwitchAnnouncer.deliverEvent
        defer { ProfileSwitchAnnouncer.deliverEvent = originalDeliver }
        ProfileSwitchAnnouncer.deliverEvent = { role, event in
            deliveredEvents.append((role, event))
        }

        await host.setEnabled(false, identifier: "triggers")

        #expect(!host.isHostQuitting)
        #expect(deliveredEvents.isEmpty, "Explicit disable must NOT broadcast hostQuitting")
        #expect(system.hostQuitAnnouncements == 0)
        #expect(probe.disconnectedModules == [.triggers])
        #expect(system.terminated == [201])
        #expect(host.modules[triggers]?.state == .stopped)

        // An idle Triggers (never started, so a hand-launched peer may hold its snapshot) is disconnected on Disable too.
        let idleSystem = ModuleHostTests.FakeSystem()
        _ = idleSystem.addModule("triggers")
        let idleProbe = ChannelProbe()
        let idleHost = makeHost(idleSystem, probe: idleProbe)
        #expect(idleHost.currentActiveGeneration(for: .triggers)?.trackedPID == nil)
        #expect(idleHost.currentActiveGeneration(for: .triggers) != nil, "An idle launchable slot admits a hand-launched peer")
        await idleHost.setEnabled(false, identifier: "triggers")
        #expect(idleProbe.disconnectedModules == [.triggers], "Disabling an idle module closes a hand-launched peer at once")
        #expect(idleHost.currentEnrollmentStatus(for: .triggers) == .unavailable)
        #expect(idleSystem.hostQuitAnnouncements == 0)

        // While the host quits, a Disable neither republishes the map nor disconnects: the queued quit broadcast reaches
        // the peer.
        let quitSystem = ModuleHostTests.FakeSystem()
        quitSystem.nextPID = 200
        let quitTriggers = quitSystem.addModule("triggers")
        let quitProbe = ChannelProbe()
        let quitHost = makeHost(quitSystem, probe: quitProbe)
        await quitHost.start(quitTriggers)
        let quitGen = try #require(quitHost.currentActiveGeneration(for: .triggers))
        quitHost.prepareForHostQuit()
        await quitHost.setEnabled(false, identifier: "triggers")
        #expect(quitProbe.disconnectedModules.isEmpty, "A Disable during the quit drain leaves the peer for the quit broadcast")
        #expect(quitHost.currentEnrollmentStatus(for: .triggers) == .quittingDrain(quitGen))
    }

    @Test("Carbon R1: peer enrollment refuses disabled modules for all three roles and awaits in-flight launches")
    func disabledModuleEnrollmentRefusedForAllRolesAndAwaitsInFlightLaunch() async {
        let system = ModuleHostTests.FakeSystem()
        system.nextPID = 200
        let triggers = system.addModule("triggers")
        _ = system.addModule("automation")
        _ = system.addModule("widgets")
        system.savedEnabled = []
        let probe = ChannelProbe()
        let host = makeHost(system, probe: probe)

        // 1. All three disabled roles refuse enrollment.
        for role in ModuleIdentifier.allCases {
            let enrollment = await host.resolvePeerEnrollment(for: role)
            #expect(!enrollment.isEnabled)
            #expect(enrollment.trackedProcess == nil)
        }

        // 2. While the Triggers launch is in flight, resolvePeerEnrollment waits for it to settle before returning.
        let launchGate = ModuleHostTests.TestGate()
        system.launchTestGate = launchGate
        let enabling = Task { await host.setEnabled(true, identifier: "triggers") }
        await waitUntil("Triggers launch begins") { system.launchesBegun == 1 }

        let resolved = Flag()
        let waitersBefore = launchWaiterCount(host, "triggers")
        let enrollmentTask = Task {
            let enrollment = await host.resolvePeerEnrollment(for: .triggers)
            resolved.isSet = true
            return enrollment
        }
        // Deterministic: the enrollment joins the launch attempt's waiters, and the launch is held at its gate.
        await waitUntil("enrollment waits on the launch") { launchWaiterCount(host, "triggers") == waitersBefore + 1 }
        #expect(!resolved.isSet, "Enrollment must wait for the in-flight launch")
        #expect(host.modules[triggers]?.state == .idle)

        launchGate.open()
        await enabling.value
        let enrollment = await enrollmentTask.value
        #expect(enrollment.isEnabled)
        #expect(enrollment.trackedProcess?.pid == 201)
        #expect(enrollment.trackedProcess?.startTime == 201 * 10_000)
        #expect(probe.socketIntactChecks == 1)
    }

    @Test("NowPlayingReporter refuses watch-now-playing as soon as host quit draining starts")
    func nowPlayingWatchRefusedDuringHostQuitDraining() {
        nonisolated final class NoOpExitWatcher: NowPlayingExitWatching, @unchecked Sendable {
            func cancel() {}
        }
        let reporter = NowPlayingReporter(
            writer: nil,
            startTime: { _ in 12_345 },
            makeExitWatcher: { _, _ in NoOpExitWatcher() }
        )
        var sender = SettingsURISender(bundleIdentifier: "com.example.rebrab.test.module.widgets", teamIdentifier: "TEAM", codeHash: nil)
        sender.replyAddress.processIdentifier = 500
        #expect(reporter.watch(sender: sender, fields: [.title]))

        reporter.markHostQuitting()
        #expect(!reporter.watch(sender: sender, fields: [.title, .artist]))
    }

    @Test("Carbon R4: AppState starts ModuleEventServer before profileManager.performSetup")
    func appStateStartsEventServerBeforeProfileManagerSetup() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Thaw/App/AppState.swift"), encoding: .utf8)
        let startChannel = try #require(source.range(of: "startModuleEventChannel()"))
        let profileSetup = try #require(source.range(of: "profileManager.performSetup(with: self)"))
        #expect(startChannel.lowerBound < profileSetup.lowerBound)

        let helper = try String(contentsOf: root.appendingPathComponent("Thaw/App/AppState+Modules.swift"), encoding: .utf8)
        #expect(helper.contains("moduleHost.startEventServer()"))
    }

    @Test("Sol 2: launcher apply-profile is refused while host is quitting, and succeeds on explicit Triggers disable")
    func launcherApplyProfileRefusedWhileHostIsQuitting() async throws {
        let profileID = UUID()
        let fake = FakeLauncherEnvironment()
        fake.profiles = [ProfileMetadata(id: profileID, name: "Home", createdAt: .distantPast, modifiedAt: .distantPast)]
        let url = try #require(URL(string: "rebrab://apply-profile?profile-id=\(profileID.uuidString)&requestId=req-1"))
        let request = try #require(LauncherURIRequest(url: url))
        let sender = SettingsURISender(bundleIdentifier: "com.example.rebrab.test.module.triggers", teamIdentifier: "TEAM", codeHash: nil)

        // 1. During host quit (isHostQuitting == true): apply-profile is refused and applyProfile is never called.
        var quittingEnv = fake.environment
        quittingEnv.isHostQuitting = { true }
        await SettingsURIHandler.handleLauncherRequest(request, sender: sender, environment: quittingEnv)
        #expect(fake.appliedProfileIDs.isEmpty, "apply-profile must be refused while host is quitting")

        // 2. While host stays live (e.g. explicit Triggers disable): exit-restore apply-profile succeeds.
        var liveEnv = fake.environment
        liveEnv.isHostQuitting = { false }
        await SettingsURIHandler.handleLauncherRequest(request, sender: sender, environment: liveEnv)
        #expect(fake.appliedProfileIDs == [profileID])
    }

    @Test("Sol 1, 3 & B2: enrollment status snapshot tracks monotonic generation, quittingDrain, and clears after quit broadcast")
    func enrollmentStopGenerationSnapshotUpdatesOnDisableAndHostQuit() async throws {
        let system = ModuleHostTests.FakeSystem()
        system.nextPID = 200
        let triggers = system.addModule("triggers")
        let probe = ChannelProbe()
        let host = makeHost(system, probe: probe)

        let initialGen = try #require(host.currentActiveGeneration(for: .triggers))
        #expect(initialGen.trackedPID == nil)
        await host.start(triggers)
        let runningGen = try #require(host.currentActiveGeneration(for: .triggers))
        #expect(runningGen.trackedPID == 201)
        #expect(runningGen.trackedStartTime == 201 * 10_000)
        #expect(runningGen.roleGeneration > initialGen.roleGeneration)

        let enrolled = await host.resolvePeerEnrollment(for: .triggers)
        #expect(enrolled.isEnabled)
        #expect(enrolled.enrollmentGeneration == runningGen)
        #expect(enrolled.trackedProcess?.enrollmentGeneration == runningGen)

        // Disabling Triggers immediately marks enrollment unavailable, and it stays so while the old process stops.
        await host.setEnabled(false, identifier: "triggers")
        #expect(host.currentEnrollmentStatus(for: .triggers) == .unavailable)
        #expect(host.currentActiveGeneration(for: .triggers) == nil)
        system.exit(201)
        await waitUntil("Triggers stop settles") { isIdle(host, "triggers") }
        #expect(host.currentEnrollmentStatus(for: .triggers) == .unavailable)

        // Re-enabling exposes a strictly higher monotonic roleGeneration; prepareForHostQuit moves it
        // to .quittingDrain(gen) so live peers still receive hostQuitting, then clearEnrollmentAfterQuitBroadcast
        // publishes .unavailable.
        await host.setEnabled(true, identifier: "triggers")
        let reenabledGen = try #require(host.currentActiveGeneration(for: .triggers))
        #expect(reenabledGen.trackedPID == 202)
        #expect(reenabledGen.roleGeneration > runningGen.roleGeneration)
        host.prepareForHostQuit()
        #expect(host.currentEnrollmentStatus(for: .triggers) == .quittingDrain(reenabledGen))
        #expect(host.currentActiveGeneration(for: .triggers) == nil)
        let duringDrain = await host.resolvePeerEnrollment(for: .triggers)
        #expect(!duringDrain.isEnabled, "No peer enrolls once quit draining begins")
        #expect(duringDrain.trackedProcess == nil)
        host.clearEnrollmentAfterQuitBroadcast()
        #expect(host.currentEnrollmentStatus(for: .triggers) == .unavailable)
    }

    @Test("Sol 2 & Opus S-A: launch and reopen abort when module is disabled or host quits during socket-integrity await")
    func launchAndReopenAbortWhenDisabledOrQuittingDuringSocketIntegrityAwait() async {
        // 1. Idle launch aborted when disabled while ensureEventSocketIntact is suspended.
        do {
            let system = ModuleHostTests.FakeSystem()
            system.nextPID = 200
            let triggers = system.addModule("triggers")
            let probe = ChannelProbe()
            let host = makeHost(system, probe: probe)
            let gate = ModuleHostTests.TestGate()
            probe.socketIntactGate = gate

            let start = Task { await host.start(triggers) }
            await waitUntil("spawn reaches the socket check") { probe.socketIntactChecks == 1 }
            await host.setEnabled(false, identifier: "triggers")
            gate.open()
            await start.value
            await waitUntil("the socket check returns") { probe.socketChecksFinished == 1 }
            #expect(system.launchesBegun == 0, "Disable during ensureEventSocketIntact must prevent launch")
            #expect(system.launchConfigurationsPrepared == 0)
            #expect(system.launched.isEmpty)
        }

        // 2. Idle launch aborted when host starts quitting while ensureEventSocketIntact is suspended.
        do {
            let system = ModuleHostTests.FakeSystem()
            system.nextPID = 200
            let triggers = system.addModule("triggers")
            let probe = ChannelProbe()
            let host = makeHost(system, probe: probe)
            let gate = ModuleHostTests.TestGate()
            probe.socketIntactGate = gate

            let start = Task { await host.start(triggers) }
            await waitUntil("spawn reaches the socket check") { probe.socketIntactChecks == 1 }
            host.prepareForHostQuit()
            gate.open()
            await start.value
            await waitUntil("the socket check returns") { probe.socketChecksFinished == 1 }
            #expect(system.launchesBegun == 0, "Host quit during ensureEventSocketIntact must prevent launch")
            #expect(system.launchConfigurationsPrepared == 0)
        }

        // 3. Reopen of a running module aborted when host quits during ensureEventSocketIntact.
        do {
            let system = ModuleHostTests.FakeSystem()
            system.nextPID = 200
            let triggers = system.addModule("triggers")
            let probe = ChannelProbe()
            let host = makeHost(system, probe: probe)
            await host.start(triggers)
            #expect(system.launchesBegun == 1)
            #expect(host.modules[triggers]?.state == .running(201))

            let gate = ModuleHostTests.TestGate()
            probe.socketIntactGate = gate
            let reopen = Task { await host.openWindow(of: .triggers) }
            await waitUntil("reopen reaches the socket check") { probe.socketIntactChecks == 2 }
            host.prepareForHostQuit()
            gate.open()
            await reopen.value
            await waitUntil("the socket check returns") { probe.socketChecksFinished == 2 }
            #expect(system.launchesBegun == 1, "Host quit during ensureEventSocketIntact must not spawn")
            #expect(system.reopenEventsSent.isEmpty, "Host quit during ensureEventSocketIntact must block the reopen")
        }

        // 4. Reopen of a running module aborted when disabled during ensureEventSocketIntact.
        do {
            let system = ModuleHostTests.FakeSystem()
            system.nextPID = 200
            let triggers = system.addModule("triggers")
            let probe = ChannelProbe()
            let host = makeHost(system, probe: probe)
            await host.start(triggers)
            #expect(system.launchesBegun == 1)

            let gate = ModuleHostTests.TestGate()
            probe.socketIntactGate = gate
            let reopen = Task { await host.openWindow(of: .triggers) }
            await waitUntil("reopen reaches the socket check") { probe.socketIntactChecks == 2 }
            await host.setEnabled(false, identifier: "triggers")
            gate.open()
            await reopen.value
            await waitUntil("the socket check returns") { probe.socketChecksFinished == 2 }
            #expect(system.launchesBegun == 1, "Disable during ensureEventSocketIntact must not spawn")
            #expect(system.reopenEventsSent.isEmpty, "Disable during ensureEventSocketIntact must block the reopen")
        }
    }

    @Test("Sol B2: URL replacement advances monotonic generation so queued send to departed peer delivers zero bytes")
    func urlReplacementAdvancesMonotonicGenerationSoQueuedSendToDepartedPeerDeliversZeroBytes() async throws {
        let system = ModuleHostTests.FakeSystem()
        let probe = ChannelProbe()
        let url1 = URL(filePath: "/Applications/Rebrab.app/Contents/Library/Modules/triggers-v1.app")
        let url2 = URL(filePath: "/Applications/Rebrab.app/Contents/Library/Modules/triggers-v2.app")
        let manifestInfo: [String: Any] = [
            "CFBundleIdentifier": "com.thaw.module.triggers",
            "CFBundleName": "Rebrab Triggers",
            ModuleManifest.identifierKey: "triggers",
            ModuleManifest.minimumAPIVersionKey: 1,
        ]
        system.bundles = [url1]
        system.infos[url1] = manifestInfo
        system.infos[url2] = manifestInfo
        system.teams[url1] = "TEAM"
        system.teams[url2] = "TEAM"
        system.savedEnabled = ["triggers"]
        let host = makeHost(system, probe: probe)

        // Enroll a live hand-launched peer against the idle URL1 slot's monotonic generation.
        let gen1 = try #require(host.currentActiveGeneration(for: .triggers))
        let root = URL(fileURLWithPath: "/tmp/t-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let hostID = "t.\(UUID().uuidString.prefix(8))"
        let ready = OSAllocatedUnfairLock(initialState: false)
        let disconnected = OSAllocatedUnfairLock(initialState: false)

        let server = ModuleEventServer(
            configuration: ModuleEventServer.Configuration(
                hostBundleIdentifier: hostID,
                hostPID: getpid(),
                applicationSupport: root,
                temporaryDirectory: root,
                currentEnrollmentStatus: { role in host.currentEnrollmentStatus(for: role) },
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                    return .allow(.init(role: .triggers, identity: peer, startTime: nil, enrollmentGeneration: gen1))
                }
            ),
            onPeerReady: { role, _, _ in
                if role == .triggers { ready.withLock { $0 = true } }
            },
            onPeerDisconnected: { role, _ in
                if role == .triggers { disconnected.withLock { $0 = true } }
            }
        )
        try #require(server.start())
        defer { server.stop() }
        let path = try #require(server.socketPath)

        // Connect raw client for departed URL1 peer and complete ready handshake.
        let fd = try #require(connectUnixSocket(at: path))
        defer { Darwin.close(fd) }
        try await Task.sleep(for: .milliseconds(30))
        let readyFrame = try #require(ModuleEventFraming.encode(.ready(module: .triggers, incarnation: UUID())))
        _ = readyFrame.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        for _ in 0 ..< 100 where !ready.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(ready.withLock { $0 })

        // Replace URL1 with URL2 via refresh() (the probe's disconnectModule doesn't reach this server, simulating a send
        // queued before any disconnect). The idle slot keeps its identifier, yet its roleGeneration MUST strictly advance.
        system.bundles = [url2]
        host.refresh()
        let gen2 = try #require(host.currentActiveGeneration(for: .triggers))
        #expect(gen2 != gen1)
        #expect(gen2.roleGeneration > gen1.roleGeneration)

        // Queued send to .triggers MUST reject departed URL1 peer with zero bytes written and fire onPeerDisconnected.
        server.send(to: .triggers) { seq in
            .activeProfileChanged(
                sequence: seq,
                revision: 1,
                activeProfileID: UUID(),
                activeProfileName: "ReplacementOnly",
                ownershipToken: UUID(),
                origin: .snapshot
            )
        }
        var sawEOF = false
        var readBuffer = [UInt8](repeating: 0, count: 64)
        for _ in 0 ..< 100 {
            let n = Darwin.read(fd, &readBuffer, readBuffer.count)
            if n == 0 {
                sawEOF = true
                break
            }
            if n > 0 {
                Issue.record("Departed URL1 peer must receive 0 bytes after URL replacement, got \(n)")
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(sawEOF)
        for _ in 0 ..< 100 where !disconnected.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(disconnected.withLock { $0 })
    }

    @Test("Opus B-1: reopening a running module preserves its enrollment generation and delivers the next switch")
    func reopeningRunningModuleKeepsEnrollmentGenerationAndDeliversNextSwitch() async throws {
        let system = ModuleHostTests.FakeSystem()
        system.nextPID = 200
        let scripts = system.addModule("automation")
        let probe = ChannelProbe()
        let host = makeHost(system, probe: probe)
        await host.start(scripts)
        let genBefore = try #require(host.currentActiveGeneration(for: .scripts))
        #expect(genBefore.trackedPID == 201)

        let root = URL(fileURLWithPath: "/tmp/t-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let hostID = "t.\(UUID().uuidString.prefix(8))"
        let ready = OSAllocatedUnfairLock(initialState: false)
        let disconnected = OSAllocatedUnfairLock(initialState: false)

        let server = ModuleEventServer(
            configuration: ModuleEventServer.Configuration(
                hostBundleIdentifier: hostID,
                hostPID: getpid(),
                applicationSupport: root,
                temporaryDirectory: root,
                currentEnrollmentStatus: { role in host.currentEnrollmentStatus(for: role) },
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                    return .allow(.init(role: .scripts, identity: peer, startTime: nil, enrollmentGeneration: genBefore))
                }
            ),
            onPeerReady: { role, _, _ in
                if role == .scripts { ready.withLock { $0 = true } }
            },
            onPeerDisconnected: { role, _ in
                if role == .scripts { disconnected.withLock { $0 = true } }
            }
        )
        try #require(server.start())
        defer { server.stop() }
        // A reopen must never close the channel: route the host's disconnects to this server.
        probe.disconnectOverride = { server.disconnect(module: $0) }
        let path = try #require(server.socketPath)

        let fd = try #require(connectUnixSocket(at: path))
        defer { Darwin.close(fd) }
        try await Task.sleep(for: .milliseconds(30))
        let readyFrame = try #require(ModuleEventFraming.encode(.ready(module: .scripts, incarnation: UUID())))
        _ = readyFrame.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        for _ in 0 ..< 100 where !ready.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(ready.withLock { $0 })

        // 1. User clicks Open… on running Scripts: the PID-targeted reopen reaches the same tracked PID/startTime.
        await host.openWindow(of: .scripts)
        #expect(system.reopenedPIDs == [201])
        #expect(system.launchesBegun == 1, "Reopen of a running module never spawns")
        #expect(host.currentActiveGeneration(for: .scripts) == genBefore, "Reopen of running module must keep generation")
        #expect(probe.disconnectedModules.isEmpty, "Reopen of running module must keep the channel")

        // 2. Next profile switch's willApply + didApply must both deliver without closing the channel.
        let sw = ProfileSwitch(profileID: UUID(), profileName: "Work", previousProfileID: nil, previousProfileName: nil)
        server.send(to: .scripts) { seq in .profileSwitch(sequence: seq, switchID: sw.switchID, phase: .willApply, event: sw) }
        server.send(to: .scripts) { seq in .profileSwitch(sequence: seq, switchID: sw.switchID, phase: .didApply, event: sw) }

        var phases: [ProfileSwitch.Phase] = []
        var buffer = Data()
        var scratch = [UInt8](repeating: 0, count: 4096)
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline, phases.count < 2 {
            let n = Darwin.read(fd, &scratch, scratch.count)
            if n > 0 {
                buffer.append(contentsOf: scratch[0 ..< n])
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let line = Data(buffer[buffer.startIndex ..< nl])
                    buffer.removeSubrange(buffer.startIndex ... nl)
                    if let ev = ModuleEventFraming.decodeHostEvent(from: line),
                       case let .profileSwitch(_, sid, phase, _) = ev,
                       sid == sw.switchID
                    {
                        phases.append(phase)
                    }
                }
            } else if n == 0 {
                Issue.record("Peer disconnected unexpectedly after reopen")
                break
            } else {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        #expect(phases == [.willApply, .didApply])
        #expect(!disconnected.withLock { $0 })
    }

    @Test("Opus S-1 & S-2: real announceQuit delivers hostQuitting to a hand-launched Triggers client on normal quit and restart stopAll paths")
    func realAnnounceQuitDeliversHostQuittingOnNormalQuitAndRestartPath() async throws {
        let originalDeliver = ProfileSwitchAnnouncer.deliverEvent
        ProfileSwitchAnnouncer.deliverEvent = nil
        defer {
            ProfileSwitchAnnouncer.deliverEvent = originalDeliver
        }

        // Part A (Opus S-2): normal quit (beginHostQuitAnnouncement -> prepareForHostQuit -> real
        // ProfileSwitchAnnouncer.announceQuit) with a pure hand-launched Triggers client (hostProcessIdentifier: nil,
        // no tracked host PID). Hold ioQueue blocked before the announcement to prove the enrollment map stays
        // .quittingDrain until broadcastHostQuitting executes on ioQueue, then delivers hostQuitting and clears to .unavailable.
        do {
            let system = ModuleHostTests.FakeSystem()
            _ = system.addModule("triggers")
            let probe = ChannelProbe()
            let host = makeHost(system, probe: probe, realAnnounce: true)
            let gen = try #require(host.currentActiveGeneration(for: .triggers))
            #expect(gen.trackedPID == nil)

            let root = URL(fileURLWithPath: "/tmp/t-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let hostID = "t.\(UUID().uuidString.prefix(8))"
            let ready = OSAllocatedUnfairLock(initialState: false)
            let server = ModuleEventServer(
                configuration: ModuleEventServer.Configuration(
                    hostBundleIdentifier: hostID,
                    hostPID: getpid(),
                    applicationSupport: root,
                    temporaryDirectory: root,
                    currentEnrollmentStatus: { role in host.currentEnrollmentStatus(for: role) },
                    authenticator: { tokenData in
                        guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                        return .allow(.init(role: .triggers, identity: peer, startTime: nil, enrollmentGeneration: gen))
                    }
                ),
                onPeerReady: { role, _, _ in
                    if role == .triggers { ready.withLock { $0 = true } }
                }
            )
            try #require(server.start())
            let savedEventServer = ProfileSwitchAnnouncer.installEventServerForTesting(server, host: host)
            defer {
                ProfileSwitchAnnouncer.restoreEventServerForTesting(savedEventServer)
                server.stop()
            }
            let path = try #require(server.socketPath)

            let receivedQuit = OSAllocatedUnfairLock(initialState: false)
            let client = ModuleEventClient(
                configuration: ModuleEventClient.Configuration(
                    role: .triggers,
                    hostBundleIdentifier: hostID,
                    hostProcessIdentifier: nil,
                    socketPathHint: path,
                    moduleBundleURL: nil,
                    applicationSupport: root,
                    temporaryDirectory: root,
                    watchRunningApps: false,
                    runningHosts: { [.init(processIdentifier: getpid(), bundleIdentifier: hostID, bundleURL: nil)] },
                    authenticator: { tokenData in
                        guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                        return .allow(HostIncarnation(pid: peer.pid, startTime: 1000, pidVersion: peer.pidVersion))
                    }
                ),
                onEvent: { event, _ in
                    if case .hostQuitting = event {
                        receivedQuit.withLock { $0 = true }
                    }
                }
            )
            client.start()
            defer { client.stop() }
            for _ in 0 ..< 100 where !ready.withLock({ $0 }) {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(ready.withLock { $0 })

            // Pin server.ioQueue using a queued send closure so announceQuit's async broadcast waits behind it.
            let ioEntered = OSAllocatedUnfairLock(initialState: false)
            let ioRelease = DispatchSemaphore(value: 0)
            let released = OSAllocatedUnfairLock(initialState: false)
            let releaseOnce: @Sendable () -> Void = {
                if released.withLock({ let was = $0; $0 = true; return !was }) {
                    ioRelease.signal()
                }
            }
            defer { releaseOnce() }
            server.send(to: .triggers) { seq in
                ioEntered.withLock { $0 = true }
                _ = ioRelease.wait(timeout: .now() + 5)
                return .activeProfileChanged(
                    sequence: seq,
                    revision: 1,
                    activeProfileID: nil,
                    activeProfileName: nil,
                    ownershipToken: UUID(),
                    origin: .snapshot
                )
            }
            for _ in 0 ..< 100 where !ioEntered.withLock({ $0 }) {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(ioEntered.withLock { $0 })

            host.beginHostQuitAnnouncement()
            #expect(system.hostQuitAnnouncements == 1)
            // Before broadcastHostQuitting runs on ioQueue, status MUST remain .quittingDrain(gen), NOT .unavailable!
            #expect(host.currentEnrollmentStatus(for: .triggers) == .quittingDrain(gen))
            releaseOnce()

            // After broadcastHostQuitting executes on ioQueue, hand-launched client receives hostQuitting AND status clears.
            for _ in 0 ..< 150 where !receivedQuit.withLock({ $0 }) {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(receivedQuit.withLock { $0 }, "Real announceQuit must deliver hostQuitting to hand-launched Triggers on normal quit")
            for _ in 0 ..< 100 where host.currentEnrollmentStatus(for: .triggers) != .unavailable {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(host.currentEnrollmentStatus(for: .triggers) == .unavailable)
        }

        // Part B (Opus S-1): restart path (host.stopAll() alone, without a prior beginHostQuitAnnouncement).
        // Hold ioQueue so broadcastHostQuitting runs AFTER every shutdown stop transition, proving a stop during quit
        // neither republishes nor clears the map (.closeStale) and the real Triggers client still receives hostQuitting.
        do {
            let system = ModuleHostTests.FakeSystem()
            system.nextPID = 200
            let triggers = system.addModule("triggers")
            let probe = ChannelProbe()
            let host = makeHost(system, probe: probe, realAnnounce: true)
            await host.start(triggers)
            let gen = try #require(host.currentActiveGeneration(for: .triggers))

            let root = URL(fileURLWithPath: "/tmp/t-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let hostID = "t.\(UUID().uuidString.prefix(8))"
            let ready = OSAllocatedUnfairLock(initialState: false)
            let server = ModuleEventServer(
                configuration: ModuleEventServer.Configuration(
                    hostBundleIdentifier: hostID,
                    hostPID: getpid(),
                    applicationSupport: root,
                    temporaryDirectory: root,
                    currentEnrollmentStatus: { role in host.currentEnrollmentStatus(for: role) },
                    authenticator: { tokenData in
                        guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                        return .allow(.init(role: .triggers, identity: peer, startTime: nil, enrollmentGeneration: gen))
                    }
                ),
                onPeerReady: { role, _, _ in
                    if role == .triggers { ready.withLock { $0 = true } }
                }
            )
            try #require(server.start())
            let savedRestartEventServer = ProfileSwitchAnnouncer.installEventServerForTesting(server, host: host)
            defer {
                ProfileSwitchAnnouncer.restoreEventServerForTesting(savedRestartEventServer)
                server.stop()
            }
            let path = try #require(server.socketPath)

            let receivedQuit = OSAllocatedUnfairLock(initialState: false)
            let client = ModuleEventClient(
                configuration: ModuleEventClient.Configuration(
                    role: .triggers,
                    hostBundleIdentifier: hostID,
                    hostProcessIdentifier: nil,
                    socketPathHint: path,
                    moduleBundleURL: nil,
                    applicationSupport: root,
                    temporaryDirectory: root,
                    watchRunningApps: false,
                    runningHosts: { [.init(processIdentifier: getpid(), bundleIdentifier: hostID, bundleURL: nil)] },
                    authenticator: { tokenData in
                        guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                        return .allow(HostIncarnation(pid: peer.pid, startTime: 1000, pidVersion: peer.pidVersion))
                    }
                ),
                onEvent: { event, _ in
                    if case .hostQuitting = event {
                        receivedQuit.withLock { $0 = true }
                    }
                }
            )
            client.start()
            defer { client.stop() }
            for _ in 0 ..< 100 where !ready.withLock({ $0 }) {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(ready.withLock { $0 })

            let ioEntered = OSAllocatedUnfairLock(initialState: false)
            let ioRelease = DispatchSemaphore(value: 0)
            let released = OSAllocatedUnfairLock(initialState: false)
            let releaseOnce: @Sendable () -> Void = {
                if released.withLock({ let was = $0; $0 = true; return !was }) {
                    ioRelease.signal()
                }
            }
            defer { releaseOnce() }
            server.send(to: .triggers) { seq in
                ioEntered.withLock { $0 = true }
                _ = ioRelease.wait(timeout: .now() + 5)
                return .activeProfileChanged(
                    sequence: seq,
                    revision: 1,
                    activeProfileID: nil,
                    activeProfileName: nil,
                    ownershipToken: UUID(),
                    origin: .snapshot
                )
            }
            for _ in 0 ..< 100 where !ioEntered.withLock({ $0 }) {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(ioEntered.withLock { $0 })

            var statusDuringStop: RoleEnrollmentStatus?
            var statusAfterShutdown: RoleEnrollmentStatus?
            system.onTerminate = { _ in
                statusDuringStop = host.currentEnrollmentStatus(for: .triggers)
            }
            probe.stopEventServerOverride = {
                // Every shutdown stop transition has run and ioQueue is still held, so the quit broadcast hasn't.
                statusAfterShutdown = host.currentEnrollmentStatus(for: .triggers)
                // Release ioQueue so broadcastHostQuitting runs after the stops (the exact Opus S-1 race), then stop.
                releaseOnce()
                ProfileSwitchAnnouncer.stopEventServer()
            }

            // Restart path enters stopAll() directly without a prior beginHostQuitAnnouncement().
            host.stopAll()
            #expect(system.terminated == [201])
            #expect(statusDuringStop == .quittingDrain(gen), "A stop during stopAll() must not advance generation ahead of quit broadcast")
            #expect(statusAfterShutdown == .quittingDrain(gen), "No shutdown transition may republish or clear the map before the quit broadcast")
            #expect(probe.disconnectedModules.isEmpty, "A stop during stopAll() must not disconnect ahead of the quit broadcast")
            #expect(host.currentEnrollmentStatus(for: .triggers) == .unavailable)
            for _ in 0 ..< 150 where !receivedQuit.withLock({ $0 }) {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(receivedQuit.withLock { $0 }, "Restart stopAll() path must deliver hostQuitting before closing the socket")
        }
    }

    @Test("Opus N-e / N-3: tracked running module stays enrollable after refused reopen downgrades disk verdict, and refuses once stopped")
    func trackedModuleStaysEnrollableAfterVerdictDowngradeAndRefusesOnceStopped() async throws {
        let system = ModuleHostTests.FakeSystem()
        system.nextPID = 200
        let scripts = system.addModule("automation")
        let probe = ChannelProbe()
        let host = makeHost(system, probe: probe)
        await host.start(scripts)
        #expect(host.modules[scripts]?.state == .running(201))

        // A refused reopen downgrades the disk verdict to .untrusted while tracked PID 201 stays running.
        system.verifyBundleOverride = { _ in
            ModuleHost.PreLaunchBundleCheck(manifest: nil, verdict: .untrusted, teamID: nil)
        }
        await host.openWindow(of: .scripts)
        #expect(system.reopenEventsSent.isEmpty)
        #expect(host.modules[scripts]?.verdict == .untrusted)
        #expect(host.modules[scripts]?.state == .running(201))

        // resolvePeerEnrollment must still return the verified tracked process (matching syncEnrollmentSnapshot).
        let enrolledWhileRunning = await host.resolvePeerEnrollment(for: .scripts)
        #expect(enrolledWhileRunning.isEnabled, "Tracked verified instance must stay enrollable across disk verdict downgrade")
        #expect(enrolledWhileRunning.trackedProcess?.pid == 201)
        #expect(enrolledWhileRunning.trackedProcess?.startTime == 201 * 10_000)

        // Once the tracked instance stops, enrollment MUST be refused: while it stops, and after it exits because
        // the disk verdict is .untrusted.
        host.stop(scripts)
        let whileStopping = await host.resolvePeerEnrollment(for: .scripts)
        #expect(!whileStopping.isEnabled, "A stopping instance must never enroll")
        #expect(whileStopping.trackedProcess == nil)
        system.exit(201)
        await waitUntil("Scripts stop settles") { isIdle(host, "automation") }
        let afterStop = await host.resolvePeerEnrollment(for: .scripts)
        #expect(!afterStop.isEnabled, "After tracked instance stops, downgraded verdict must refuse enrollment")
        #expect(afterStop.trackedProcess == nil)
    }

    @Test("Adaptation 3: a launching slot and an idle refused slot whose bundle still launches admit no peer; one refresh restores the idle rule")
    func launchingAndRefusedSlotsAdmitNoPeer() async throws {
        // 1. A launch held at LaunchServices (`.launching(.spawning)`) admits no peer.
        let system = ModuleHostTests.FakeSystem()
        system.nextPID = 200
        let triggers = system.addModule("triggers")
        system.launchCallerTimeout = 0.2
        let probe = ChannelProbe()
        let host = makeHost(system, probe: probe)
        let idleGen = try #require(host.currentActiveGeneration(for: .triggers))
        #expect(idleGen.trackedPID == nil, "An idle launchable slot admits a hand-launched peer")
        let launchGate = ModuleHostTests.TestGate()
        system.launchTestGate = launchGate
        let start = Task { await host.start(triggers) }
        await waitUntil("the spawn is issued") { system.launchesBegun == 1 }
        #expect(host.currentEnrollmentStatus(for: .triggers) == .unavailable, "A launching slot admits no peer")

        // 2. Past its caller deadline the spawn stays reserved ("Still starting"). Enrollment doesn't wait on it,
        //    since LaunchServices may never answer, and still admits no peer.
        await start.value
        #expect(host.modules[triggers]?.notice == .stillStarting)
        let resolved = Flag()
        let enrollmentTask = Task {
            let enrollment = await host.resolvePeerEnrollment(for: .triggers)
            resolved.isSet = true
            return enrollment
        }
        await waitUntil("enrollment returns while the spawn is still reserved") { resolved.isSet }
        launchGate.open()
        let reserved = await enrollmentTask.value
        #expect(!reserved.isEnabled, "A reserved launch admits no peer")
        #expect(reserved.trackedProcess == nil)

        // 3. LaunchServices returns an instance Rebrab can't attribute: the slot is idle, `.refused(.untrusted)`, with
        //    `.unownedLaunchReturned`, while the bundle on disk still launches. It admits no peer until a refresh.
        let unownedSystem = ModuleHostTests.FakeSystem()
        unownedSystem.nextPID = 200
        let unownedTriggers = unownedSystem.addModule("triggers")
        unownedSystem.launchOwnership = .unknown
        let unownedProbe = ChannelProbe()
        let unownedHost = makeHost(unownedSystem, probe: unownedProbe)
        await unownedHost.start(unownedTriggers)
        #expect(unownedHost.modules[unownedTriggers]?.state == .refused(.untrusted))
        #expect(unownedHost.modules[unownedTriggers]?.notice == .unownedLaunchReturned(pid: 201))
        #expect(unownedHost.modules[unownedTriggers]?.verdict == .launch, "The bundle on disk still launches")
        #expect(unownedHost.currentEnrollmentStatus(for: .triggers) == .unavailable, "A refused slot admits no peer")
        let refused = await unownedHost.resolvePeerEnrollment(for: .triggers)
        #expect(!refused.isEnabled)
        #expect(refused.trackedProcess == nil)

        unownedHost.refresh()
        let restored = try #require(unownedHost.currentActiveGeneration(for: .triggers), "A refresh clears the refusal")
        #expect(restored.trackedPID == nil)
    }

    @Test("A matched Retry Stop syncs the snapshot and disconnects the role; a stale identity does neither")
    func retryStopDisconnectsTheStoppedRole() async throws {
        let system = ModuleHostTests.FakeSystem()
        system.nextPID = 200
        let triggers = system.addModule("triggers")
        system.instantStopRetries = true
        system.stopRetryDelays = [0.1, 0.1]
        let probe = ChannelProbe()
        let host = makeHost(system, probe: probe)
        await host.start(triggers)
        let identity = try #require(host.runningInstance(for: "triggers")?.identity)

        // Liveness reads unknown, so the stop ends unresolved.
        system.livenessOverrideByPID[201] = .unknown
        await host.setEnabled(false, identifier: "triggers")
        await waitUntil("the stop is unresolved") { host.modules[triggers]?.state == .stopUnresolved(identity) }
        #expect(probe.disconnectedModules == [.triggers])
        #expect(host.currentEnrollmentStatus(for: .triggers) == .unavailable)

        probe.disconnectedModules.removeAll()
        await host.retryUnresolvedStop(identifier: "triggers", identity: identity)
        #expect(probe.disconnectedModules == [.triggers], "A matched Retry Stop disconnects the role")
        #expect(host.currentEnrollmentStatus(for: .triggers) == .unavailable)

        probe.disconnectedModules.removeAll()
        await host.retryUnresolvedStop(identifier: "triggers", identity: ModuleHost.ProcessIdentity(pid: 999, startTime: 1))
        #expect(probe.disconnectedModules.isEmpty, "A Retry Stop for another identity does nothing")
    }

    private func connectUnixSocket(at path: String) -> Int32? {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let flags = fcntl(fd, F_GETFL, 0)
        guard flags != -1, fcntl(fd, F_SETFL, flags | O_NONBLOCK) != -1 else {
            Darwin.close(fd)
            return nil
        }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let offset = MemoryLayout.offset(of: \sockaddr_un.sun_path) ?? 2
        let len = offset + bytes.count + 1
        addr.sun_len = UInt8(len)
        withUnsafeMutableBytes(of: &addr.sun_path) { dest in
            for (idx, b) in bytes.enumerated() { dest[idx] = b }
            dest[bytes.count] = 0
        }
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(len)) }
        }
        guard rc == 0 || errno == EINPROGRESS else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }
}
