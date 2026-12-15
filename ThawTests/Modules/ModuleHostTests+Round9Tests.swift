//
//  ModuleHostTests+Round9Tests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawModuleKit

extension ModuleHostTests {
    @Test("A merged Open keeps its original deadline through replacement", arguments: [false, true])
    func mergedOpenExpiresBeforeReplacement(issued: Bool) async throws {
        let system = FakeSystem()
        let original = system.addModule("widgets")
        let host = makeHost(system)
        let held = TestGate()
        let entered = TestGate()
        let timer = TestGate()
        system.launchTimeoutTestGate = timer
        if issued {
            system.launchTestGate = held
            system.onLaunchStarted = { entered.open() }
        } else {
            system.beforeSpawnDispatchOverride = {
                entered.open()
                await held.wait()
            }
        }
        defer {
            held.open()
            timer.open()
        }
        host.transition("widgets", on: .startRequested())
        await entered.wait()

        system.monotonicClock += .seconds(1)
        let deadline = system.monotonicClock + .seconds(15)
        let open = Task { await host.openWindow(of: .widgets) }
        await waitForLifecycle {
            guard case let .launching(attempt) = host.slots["widgets"]?.slot else { return false }
            return !attempt.reopenWaiters.isEmpty
        }
        if !issued { system.monotonicClock = deadline }
        let replacement = replaceWidgets(original, in: system, host: host)
        system.beforeSpawnDispatchOverride = nil
        system.launchTestGate = nil
        if issued { system.monotonicClock = deadline }
        held.open()
        if issued {
            guard await waitForLifecycle({ system.terminated == [101] }) else { return }
            #expect(system.launchesBegun == 1, "The issued predecessor owns the slot until its exact exit")
            system.exit(101)
        }
        let replacementPID: pid_t = issued ? 102 : 101
        guard await waitForLifecycle({ host.modules[replacement]?.state == .running(replacementPID) }) else { return }
        await open.value
        if case let .running(state) = host.slots["widgets"]?.slot {
            #expect(state.pendingReopen == nil)
        }
        #expect(system.windowsShown.isEmpty)
        #expect(system.reopenEventsSent.isEmpty)
        #expect(system.launched == (issued ? [original, replacement] : [replacement]))
    }

    @Test("Disabling discards the merged Open even if a replacement is found after re-enabling")
    func disablingClearsForegroundBeforeReplacement() async throws {
        let system = FakeSystem()
        let original = system.addModule("widgets")
        let host = makeHost(system)
        let issued = TestGate()
        system.launchTestGate = issued
        defer { issued.open() }
        host.transition("widgets", on: .startRequested())
        guard await waitForLifecycle({ system.launchesBegun == 1 }) else { return }
        let open = Task { await host.openWindow(of: .widgets) }
        await waitForLifecycle {
            guard case let .launching(attempt) = host.slots["widgets"]?.slot else { return false }
            return !attempt.reopenWaiters.isEmpty
        }
        await host.setEnabled(false, identifier: "widgets")
        await open.value
        await host.setEnabled(true, identifier: "widgets")
        let replacement = replaceWidgets(original, in: system, host: host)
        system.launchTestGate = nil
        issued.open()
        guard await waitForLifecycle({ system.terminated == [101] }) else { return }
        system.exit(101)
        guard await waitForLifecycle({ host.modules[replacement]?.state == .running(102) }) else { return }
        if case let .running(state) = host.slots["widgets"]?.slot {
            #expect(state.pendingReopen == nil)
        }
        #expect(system.windowsShown.isEmpty)
    }

    @Test("A foreground deadline expiring in handover preflight leaves the background start intact", arguments: [false, true])
    func foregroundExpiresDuringHandoverPreflight(issued: Bool) async throws {
        let system = FakeSystem()
        let original = system.addModule("widgets")
        let host = makeHost(system)
        let firstGate = TestGate()
        let issuedGate = TestGate()
        let replacementGate = TestGate()
        let timer = TestGate()
        system.launchTimeoutTestGate = timer
        defer {
            firstGate.open()
            issuedGate.open()
            replacementGate.open()
            timer.open()
        }
        if issued { system.launchTestGate = issuedGate }
        system.verifyBundleOverride = { url in
            if url == original, !issued {
                await firstGate.wait()
            } else if url != original {
                await replacementGate.wait()
            }
            let manifest = await MainActor.run { system.infos[url].flatMap(ModuleManifest.init(infoDictionary:)) }
            return ModuleHost.PreLaunchBundleCheck(manifest: manifest, verdict: .launch, teamID: "TEAM", canonicalURL: url)
        }
        host.transition("widgets", on: .startRequested())
        guard await waitForLifecycle({ issued ? system.launchesBegun == 1 : system.preLaunchChecks == [original] }) else { return }
        let deadline = system.monotonicClock + .seconds(15)
        let open = Task { await host.openWindow(of: .widgets) }
        await waitForLifecycle {
            guard case let .launching(attempt) = host.slots["widgets"]?.slot else { return false }
            return !attempt.reopenWaiters.isEmpty
        }

        // Both an in-flight verifier and an issued predecessor hand the request to a new background start.
        system.monotonicClock = deadline - .milliseconds(500)
        let replacement = replaceWidgets(original, in: system, host: host)
        if issued {
            system.launchTestGate = nil
            issuedGate.open()
            guard await waitForLifecycle({ system.terminated == [101] }) else { return }
            system.exit(101)
        }
        firstGate.open()
        guard await waitForLifecycle({ system.preLaunchChecks.contains(replacement) }) else { return }
        guard case let .launching(attempt) = host.slots["widgets"]?.slot else {
            Issue.record("Expected replacement still in preflight")
            return
        }
        #expect(attempt.foreground?.deadline == deadline)
        system.monotonicClock = deadline
        host.transition("widgets", on: .launchCallerTimedOut(opToken: attempt.opToken))
        #expect(host.modules[replacement]?.notice == .stillStarting)
        replacementGate.open()
        let replacementPID: pid_t = issued ? 102 : 101
        guard await waitForLifecycle({ host.modules[replacement]?.state == .running(replacementPID) }) else { return }
        await open.value
        if case let .running(state) = host.slots["widgets"]?.slot {
            #expect(state.pendingReopen == nil)
        }
        #expect(system.windowsShown.isEmpty)
        #expect(system.reopenEventsSent.isEmpty)
    }

    @Test("An expired stale preflight starts the new catalog candidate on either event path", arguments: [false, true])
    func expiredStalePreflightRestarts(timeoutFirst: Bool) async throws {
        let system = FakeSystem()
        let url = system.addModule("widgets")
        let host = makeHost(system)
        let preflight = TestGate()
        let timer = TestGate()
        system.launchTimeoutTestGate = timer
        defer {
            preflight.open()
            timer.open()
        }
        system.verifyBundleOverride = { url in
            let manifest = await MainActor.run { system.infos[url].flatMap(ModuleManifest.init(infoDictionary:)) }
            await preflight.wait()
            return ModuleHost.PreLaunchBundleCheck(manifest: manifest, verdict: .launch, teamID: "TEAM", canonicalURL: url)
        }
        let open = Task { await host.openWindow(of: .widgets) }
        guard await waitForLifecycle({ system.preLaunchChecks == [url] && !system.launchTimeoutWaits.isEmpty }) else { return }
        guard case let .launching(attempt) = host.slots["widgets"]?.slot else {
            Issue.record("Expected held preflight")
            return
        }
        system.infos[url]?["CFBundleName"] = "Replacement Widgets"
        host.refresh()
        system.monotonicClock = attempt.callerDeadline
        if timeoutFirst {
            host.transition("widgets", on: .launchCallerTimedOut(opToken: attempt.opToken))
        }
        preflight.open()
        await open.value
        guard await waitForLifecycle({ host.modules[url]?.state == .running(101) }) else { return }
        #expect(system.preLaunchChecks == [url, url])
        #expect(system.launched == [url])
        #expect(system.windowsShown.isEmpty)
        #expect(host.runningInstance(for: "widgets")?.manifest.name == "Replacement Widgets")
    }

    @Test("A stale same-path restart keeps a live foreground request but launches in the background", arguments: [false, true])
    func staleCandidateRestartsWithForeground(queued: Bool) async throws {
        let system = FakeSystem()
        let url = system.addModule("widgets")
        let host = makeHost(system)
        let held = TestGate()
        let entered = TestGate()
        defer { held.open() }
        if queued {
            system.beforeSpawnDispatchOverride = {
                entered.open()
                await held.wait()
            }
        } else {
            let manifest = try #require(host.installed["widgets"]?.manifest)
            system.verifyBundleOverride = { url in
                await entered.open()
                await held.wait()
                return ModuleHost.PreLaunchBundleCheck(manifest: manifest, verdict: .launch, teamID: "TEAM", canonicalURL: url)
            }
        }

        let deadline = system.monotonicClock + .seconds(15)
        host.transition("widgets", on: .startRequested(foreground: .init(deadline: deadline)))
        await entered.wait()
        system.infos[url]?["CFBundleName"] = "Replacement Widgets"
        host.refresh()
        let reopenGate = TestGate()
        defer { reopenGate.open() }
        system.verifyBundleOverride = { url in
            let manifest = await MainActor.run { system.infos[url].flatMap(ModuleManifest.init(infoDictionary:)) }
            if await MainActor.run(body: { system.preLaunchChecks.count == 3 }) {
                await reopenGate.wait()
            }
            return ModuleHost.PreLaunchBundleCheck(manifest: manifest, verdict: .launch, teamID: "TEAM", canonicalURL: url)
        }
        system.beforeSpawnDispatchOverride = nil
        system.monotonicClock += .seconds(4)
        held.open()
        await waitForLifecycle {
            guard case .running = host.slots["widgets"]?.slot else { return false }
            return system.preLaunchChecks.count == 3
        }
        if case let .running(state) = host.slots["widgets"]?.slot {
            #expect(state.pendingReopen?.deadline == deadline)
        }
        #expect(system.windowsShown.isEmpty, "The spawn itself must run in the background")
        reopenGate.open()
        guard await waitForLifecycle({ !system.windowsShown.isEmpty }) else { return }
        #expect(system.reopenEventsSent == [101], "The foreground request follows the replacement through guarded reopen")
        #expect(system.windowsShown == [url])
        #expect(system.launched == [url])
        #expect(system.preLaunchChecks == [url, url, url])
    }

    @Test("A background start without a foreground request never schedules a reopen")
    func backgroundStartHasNoForegroundRequest() async {
        let system = FakeSystem()
        let url = system.addModule("widgets")
        let host = makeHost(system)
        await host.start(url)
        guard case let .running(state) = host.slots["widgets"]?.slot else {
            Issue.record("Expected the enabled module to run")
            return
        }
        #expect(state.pendingReopen == nil)
        #expect(system.windowsShown.isEmpty)
    }

    @Test("A delayed reopen timer checks its absolute deadline before sleeping")
    func lateReopenTimerEntryNeverSleeps() async throws {
        let system = FakeSystem()
        let url = system.addModule("widgets")
        let host = makeHost(system)
        await host.start(url)
        system.launchTimeoutWaits.removeAll()
        let verifier = TestGate()
        let timer = TestGate()
        defer {
            verifier.open()
            timer.open()
        }
        system.launchTimeoutTestGate = timer
        system.verifyBundleOverride = { _ in
            await verifier.wait()
            return ModuleHost.PreLaunchBundleCheck(manifest: nil, verdict: .untrusted, teamID: nil)
        }
        let deadline = system.monotonicClock + .seconds(15)
        host.transition("widgets", on: .startRequested(foreground: .init(deadline: deadline)))
        system.monotonicClock = deadline
        guard await waitForLifecycle({ host.modules[url]?.notice == .reopenUnavailable }) else { return }
        #expect(system.launchTimeoutWaits.isEmpty)
    }

    @Test("Reopen expiry before preparation skips lookup entirely")
    func expiredReopenSkipsPreparation() {
        let url = URL(filePath: "/Modules/widgets.app")
        var expired = false
        var lookups = 0
        let process = ModuleHost.LaunchedProcess(
            pid: 101,
            bundleIdentifier: "com.thaw.module.widgets",
            bundleURL: url,
            ownerURL: url,
            ownerIdentifier: "widgets",
            startTime: 1_010_000,
            ownership: .positivelyAttributed,
            application: 1,
            lookup: {
                lookups += 1
                return 1
            },
            matches: { $0 == $1 },
            terminate: { _ in false },
            reopen: { _ in false },
            liveness: {
                expired = true
                return .alive
            }
        )
        #expect(process.requestReopen { !expired } == .expiredBeforeSend)
        #expect(lookups == 0)
    }

    @Test("Expiry during live reopen preparation prevents the send", arguments: [false, true])
    func reopenChecksDeadlineAfterPreparation(lookupExpires: Bool) {
        let url = URL(filePath: "/Modules/widgets.app")
        let deadline = ContinuousClock.now + .seconds(15)
        var now = deadline - .seconds(1)
        var lookupCount = 0
        var preparations = 0
        var sends = 0
        let process = ModuleHost.LaunchedProcess(
            pid: 101,
            bundleIdentifier: "com.thaw.module.widgets",
            bundleURL: url,
            ownerURL: url,
            ownerIdentifier: "widgets",
            startTime: 1_010_000,
            ownership: .positivelyAttributed,
            application: 1,
            lookup: {
                lookupCount += 1
                if lookupExpires { now = deadline }
                return 1
            },
            matches: { $0 == $1 },
            terminate: { _ in false },
            reopenAttempt: { _, canCommitSend in
                ModuleHost.dispatchLiveReopenEvent(pid: 101, isTerminated: { false }, canCommitSend: canCommitSend) { _ in
                    preparations += 1
                    if !lookupExpires { now = deadline }
                    return {
                        sends += 1
                        return 0
                    }
                }
            },
            liveness: { .alive }
        )
        #expect(process.requestReopen { now < deadline } == .expiredBeforeSend)
        #expect(lookupCount == 1)
        #expect(preparations == 1)
        #expect(sends == 0)
    }

    @Test("Expiry during launch configuration prevents the workspace call")
    func launchChecksDeadlineAfterConfiguration() async {
        let deadline = ContinuousClock.now + .seconds(15)
        var now = deadline - .seconds(1)
        var configurations = 0
        var openCalls = 0
        await #expect(throws: ModuleHost.LaunchDeadlineExpired.self) {
            try await ModuleHost.issuePreparedLaunch(
                configure: {
                    configurations += 1
                    now = deadline
                    return ModuleHost.launchConfiguration()
                },
                canIssue: { now < deadline },
                open: { _ in openCalls += 1 }
            )
        }
        #expect(configurations == 1)
        #expect(openCalls == 0)
    }

    private func replaceWidgets(_ original: URL, in system: FakeSystem, host: ModuleHost) -> URL {
        let replacement = URL(filePath: "/Modules/widgets-v2.app")
        system.bundles = [replacement]
        system.infos[replacement] = system.infos[original]
        system.teams[replacement] = "TEAM"
        host.refresh()
        return replacement
    }

    @discardableResult
    func waitForLifecycle(
        sourceLocation: SourceLocation = #_sourceLocation,
        _ condition: () -> Bool
    ) async -> Bool {
        for _ in 0 ..< 50_000 {
            if condition() { return true }
            await Task.yield()
        }
        Issue.record("The expected lifecycle event did not arrive", sourceLocation: sourceLocation)
        return false
    }
}
