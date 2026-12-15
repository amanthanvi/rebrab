//
//  ModuleHostTests+Round10Tests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawModuleKit

extension ModuleHostTests {
    @Test("A direct Open preserves the crash-policy backoff across its deadline", arguments: [false, true], [false, true])
    func directExitLeavesRestartInCharge(expireAtExit: Bool, expireInVerification: Bool) async throws {
        let system = FakeSystem()
        let url = system.addModule("widgets")
        let host = makeHost(system)
        await host.start(url)

        let restart = TestGate()
        let waiting = TestGate()
        let verify = TestGate()
        let verifying = TestGate()
        let timer = TestGate()
        defer {
            restart.open()
            verify.open()
            timer.open()
        }
        system.waitTestGate = restart
        system.onRestartWait = { waiting.open() }
        system.launchTimeoutTestGate = timer
        system.verifyProcessOverride = { _, _, _, _ in
            await verifying.open()
            await verify.wait()
            return .verified
        }

        let deadline = system.monotonicClock + .seconds(15)
        system.onLivenessRead = { pid in
            guard pid == 101 else { return }
            if expireAtExit { system.monotonicClock = deadline }
            system.instances.removeValue(forKey: 101)
        }
        await host.openWindow(of: .widgets)
        guard case let .idle(.restarting(_, request), _, _) = host.slots["widgets"]?.slot else {
            Issue.record("Crash policy must retain its scheduled restart")
            return
        }
        #expect(request?.deadline == (expireAtExit ? nil : deadline))
        await waiting.wait()
        #expect(system.waits == [1])
        #expect(system.launched == [url])
        #expect(system.windowsShown.isEmpty)

        system.monotonicClock += .seconds(1)
        restart.open()
        await verifying.wait()
        if expireInVerification, !expireAtExit { system.monotonicClock = deadline }
        verify.open()
        guard await waitForLifecycle({ host.modules[url]?.state == .running(102) }) else { return }
        if expireAtExit || expireInVerification {
            if case let .running(state) = host.slots["widgets"]?.slot {
                #expect(state.pendingReopen == nil)
            }
            #expect(system.reopenEventsSent.isEmpty)
        } else {
            await waitForLifecycle { system.windowsShown == [url] }
            #expect(system.reopenEventsSent == [102])
        }
        #expect(system.launched == [url, url])
    }

    @Test("A direct Open cannot revive a module at its crash-policy give-up threshold")
    func directExitDoesNotOverrideGiveUp() async {
        let system = FakeSystem()
        let url = system.addModule("widgets")
        system.savedEnabled = ["widgets"]
        let host = ModuleHost(environment: system.environment(), restartPolicy: ModuleRestartPolicy(maxCrashes: 1))
        host.remote = { nil }
        host.refresh()
        await host.start(url)
        system.instances.removeValue(forKey: 101)

        await host.openWindow(of: .widgets)

        #expect(host.modules[url]?.state == .gaveUp)
        #expect(system.launchesBegun == 1)
        #expect(system.waits.isEmpty)
        #expect(system.windowsShown.isEmpty)
    }

    @Test("An Open enables a disabled module and reopens its verified instance")
    func openEnablesAndReopens() async {
        let system = FakeSystem()
        let url = system.addModule("widgets")
        system.savedEnabled = []
        let host = makeHost(system)
        await host.openWindow(ofIdentifier: "widgets")
        #expect(host.modules[url]?.state == .running(101))
        #expect(system.reopenEventsSent == [101])
        #expect(system.windowsShown == [url])
        #expect(host.isEnabled("widgets"))
    }

    @Test("Disable cancels an Open’s pending reopen")
    func disableCancelsPendingOpen() async {
        let system = FakeSystem()
        _ = system.addModule("widgets")
        system.savedEnabled = []
        let host = makeHost(system)
        let preflight = TestGate()
        let entered = TestGate()
        system.unownedPresenceOverride = { _, _, _ in
            await entered.open()
            await preflight.wait()
            return .absent
        }
        let open = Task { await host.openWindow(ofIdentifier: "widgets") }
        await entered.wait()
        await host.setEnabled(false, identifier: "widgets")
        preflight.open()
        await open.value
        #expect(system.reopenEventsSent.isEmpty)
        #expect(system.windowsShown.isEmpty)
    }

    @Test("A pending reopen on an owned running module follows its bundle replacement")
    func runningReopenFollowsBundleReplacement() async {
        let system = FakeSystem()
        let original = system.addModule("widgets")
        let host = makeHost(system)
        await host.start(original)
        let preflight = TestGate()
        let entered = TestGate()
        system.unownedPresenceOverride = { _, _, _ in
            await entered.open()
            await preflight.wait()
            return .absent
        }
        defer { preflight.open() }
        let open = Task { await host.openWindow(of: .widgets) }
        await entered.wait()

        let replacement = URL(filePath: "/Modules/widgets-v2.app")
        system.bundles = [replacement]
        system.infos[replacement] = system.infos[original]
        system.teams[replacement] = "TEAM"
        let deadline = system.monotonicClock + .seconds(15)
        host.refresh()
        guard case let .stopping(stopping) = host.slots["widgets"]?.slot else {
            Issue.record("The predecessor must stop before the replacement starts")
            return
        }
        #expect(stopping.pendingStart?.foreground?.deadline == deadline)
        #expect(system.launchesBegun == 1)
        system.unownedPresenceOverride = nil
        preflight.open()
        system.exit(101)
        await open.value
        await waitForLifecycle { system.windowsShown == [replacement] }
        #expect(system.reopenEventsSent == [102])
    }

    @Test("A starting module settles each Open caller on its own deadline")
    func launchSettlesForegroundWaitersIndependently() async {
        let system = FakeSystem()
        let url = system.addModule("widgets")
        let host = makeHost(system)
        let launch = TestGate()
        let issued = TestGate()
        let timer = TestGate()
        system.launchTestGate = launch
        system.onLaunchStarted = { issued.open() }
        system.launchTimeoutTestGate = timer
        defer {
            launch.open()
            timer.open()
        }

        let firstDeadline = system.monotonicClock + .seconds(5)
        let first = Task {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let waiter = ModuleHost.OnceWaiter(continuation, deadline: firstDeadline)
                host.transition("widgets", on: .startRequested(foreground: .init(deadline: firstDeadline), waiters: [waiter]))
            }
        }
        await issued.wait()
        let second = Task { await host.openWindow(of: .widgets) }
        guard await waitForLifecycle({
            guard case let .launching(attempt) = host.slots["widgets"]?.slot else { return false }
            return attempt.reopenWaiters.count == 2
        }), case let .launching(attempt) = host.slots["widgets"]?.slot else { return }
        system.monotonicClock = firstDeadline
        host.transition("widgets", on: .launchCallerTimedOut(opToken: attempt.opToken))
        if case let .launching(next) = host.slots["widgets"]?.slot {
            #expect(next.reopenWaiters.count == 1)
        } else {
            Issue.record("Foreground expiry must leave the background launch reserved")
        }
        launch.open()
        await first.value
        await second.value
        await waitForLifecycle { system.windowsShown == [url] }
        #expect(system.reopenEventsSent == [101])
    }

    @Test("An Open merged into a launch keeps the later foreground deadline")
    func mergingForegroundKeepsLaterDeadline() async {
        let system = FakeSystem()
        let url = system.addModule("widgets")
        let host = makeHost(system)
        let launch = TestGate()
        let issued = TestGate()
        let timer = TestGate()
        system.launchTestGate = launch
        system.onLaunchStarted = { issued.open() }
        system.launchTimeoutTestGate = timer
        defer {
            launch.open()
            timer.open()
        }
        let firstDeadline = system.monotonicClock + .seconds(5)
        host.transition("widgets", on: .startRequested(foreground: .init(deadline: firstDeadline)))
        await issued.wait()
        let open = Task { await host.openWindow(of: .widgets) }
        guard await waitForLifecycle({
            guard case let .launching(attempt) = host.slots["widgets"]?.slot else { return false }
            return !attempt.reopenWaiters.isEmpty
        }) else { return }
        system.monotonicClock = firstDeadline
        launch.open()
        await open.value
        #expect(host.modules[url]?.state == .running(101))
        #expect(system.reopenEventsSent == [101])
        #expect(system.windowsShown == [url])
    }
}
