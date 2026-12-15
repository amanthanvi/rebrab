//
//  ModuleHostOpenRoutingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawModuleKit

/// #441, the module lifecycle follow-ups from #422. Every start that carries an Open goes through the crash-restart
/// branch, the settings process's included, and an Open still in reopen preflight keeps its foreground request when the
/// exit watch wins, so the window shows once the module restarts. An Open after the policy gave up is still admitted.
@MainActor
@Suite("Module host: Opens around a crash restart", .scratchDefaults)
struct ModuleHostOpenRoutingTests {
    private typealias FakeSystem = ModuleHostTests.FakeSystem
    private typealias TestGate = ModuleHostTests.TestGate

    /// The app's host for widgets, enabled, restarting a crash after 30 s.
    private func appHost(_ system: FakeSystem, maxCrashes: Int = 5) -> ModuleHost {
        system.savedEnabled = ["widgets"]
        let host = ModuleHost(
            environment: system.environment(),
            restartPolicy: ModuleRestartPolicy(maxCrashes: maxCrashes, baseDelay: 30)
        )
        host.remote = { nil }
        host.refresh()
        return host
    }

    private func waitFor(sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async -> Bool {
        for _ in 0 ..< 50000 {
            if condition() { return true }
            await Task.yield()
        }
        Issue.record("The expected lifecycle event did not arrive", sourceLocation: sourceLocation)
        return false
    }

    @Test("A settings-process Open during crash backoff joins the scheduled restart and launches only when it ends")
    func settingsOpenJoinsTheScheduledRestart() async throws {
        let system = FakeSystem()
        let url = system.addModule("widgets")
        let host = appHost(system)
        await host.start(url)
        let releaseBackoff = TestGate()
        let enteredBackoff = TestGate()
        defer { releaseBackoff.open() }
        system.waitTestGate = releaseBackoff
        system.onRestartWait = { enteredBackoff.open() }
        let identity = try #require(host.runningInstance(for: "widgets")?.identity)
        system.exit(identity)
        await enteredBackoff.wait()
        guard case let .idle(.restarting(token, nil), task?, _) = host.slots["widgets"]?.slot else {
            Issue.record("Expected one scheduled restart with no foreground request")
            return
        }

        let feature = SettingsAppFeature.modules(host: host, profiles: ProfilesFeature())
        try feature.commands[ModulesLink.start]?(#require(SettingsLinkPayload.encode(ModulesLink.Start(identifier: "widgets"))))
        _ = await waitFor {
            if case .idle(.restarting(_, _?), _, _) = host.slots["widgets"]?.slot { return true }
            return system.launchesBegun > 1
        }
        guard case let .idle(.restarting(joinedToken, request?), joinedTask, _) = host.slots["widgets"]?.slot else {
            Issue.record("The Open must join the scheduled restart, not start a launch of its own")
            return
        }
        #expect(joinedToken == token)
        #expect(joinedTask == task)
        #expect(!task.isCancelled)
        #expect(request.deadline == system.monotonicClock + .seconds(15))
        #expect(system.launchesBegun == 1, "nothing launches before the backoff ends")
        #expect(system.waits == [30])

        releaseBackoff.open()
        guard await waitFor({ host.modules[url]?.state == .running(102) }) else { return }
        _ = await waitFor { system.reopenEventsSent == [102] }
        #expect(system.launchesBegun == 2)
    }

    @Test("An Open in reopen preflight keeps its foreground request when the exit watch wins, and the window shows after the restart")
    func exitWatchKeepsThePendingOpen() async throws {
        let system = FakeSystem()
        let url = system.addModule("widgets")
        let host = appHost(system)
        await host.start(url)
        let releasePreflight = TestGate()
        let inPreflight = TestGate()
        let releaseBackoff = TestGate()
        let enteredBackoff = TestGate()
        defer {
            releasePreflight.open()
            releaseBackoff.open()
        }
        system.unownedPresenceOverride = { _, _, _ in
            await inPreflight.open()
            await releasePreflight.wait()
            return .absent
        }
        system.waitTestGate = releaseBackoff
        system.onRestartWait = { enteredBackoff.open() }

        let open = Task { await host.openWindow(of: .widgets) }
        await inPreflight.wait()
        guard case let .running(running) = host.slots["widgets"]?.slot, running.pendingReopen != nil else {
            Issue.record("The Open must be waiting in reopen preflight")
            return
        }
        system.exit(running.instance.identity)
        await enteredBackoff.wait()
        await open.value
        guard case let .idle(.restarting(_, request?), task?, _) = host.slots["widgets"]?.slot else {
            Issue.record("The crash restart must keep the Open's foreground request")
            return
        }
        #expect(request.deadline == system.monotonicClock + .seconds(15))
        #expect(!task.isCancelled)
        #expect(system.reopenEventsSent.isEmpty)
        #expect(system.windowsShown.isEmpty)

        releasePreflight.open()
        releaseBackoff.open()
        guard await waitFor({ host.modules[url]?.state == .running(102) }) else { return }
        _ = await waitFor { system.reopenEventsSent == [102] }
        #expect(system.windowsShown == [url])
        #expect(system.launchesBegun == 2)
    }

    @Test("An explicit Open after the crash policy gave up goes through regular admission and starts the module")
    func openAfterGiveUpIsAdmitted() async throws {
        let system = FakeSystem()
        let url = system.addModule("widgets")
        let host = appHost(system, maxCrashes: 1)
        await host.start(url)
        let identity = try #require(host.runningInstance(for: "widgets")?.identity)
        system.exit(identity)
        guard await waitFor({ host.modules[url]?.state == .gaveUp }) else { return }
        #expect(system.waits.isEmpty)

        await host.openWindow(of: .widgets)
        guard await waitFor({ host.modules[url]?.state == .running(102) }) else { return }
        _ = await waitFor { system.reopenEventsSent == [102] }
        #expect(system.launchesBegun == 2)
    }
}
