//
//  ModuleHostTests+Round11Tests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

extension ModuleHostTests {
    @Test("An Open during crash backoff keeps the scheduled restart, even if it expires while saving enabled intent", arguments: [false, true])
    func openAdmissionLeavesScheduledRestartIntact(expireDuringSave: Bool) async throws {
        let system = FakeSystem()
        let url = system.addModule("widgets")
        system.savedEnabled = ["widgets"]
        var environment = system.environment()
        let saveEnabled = environment.saveEnabled
        environment.saveEnabled = { enabled in
            saveEnabled(enabled)
            if expireDuringSave { system.monotonicClock += .seconds(15) }
        }
        let host = ModuleHost(environment: environment, restartPolicy: ModuleRestartPolicy(baseDelay: 30))
        host.remote = { nil }
        host.refresh()
        await host.start(url)

        let releaseBackoff = TestGate()
        let enteredBackoff = TestGate()
        defer { releaseBackoff.open() }
        system.waitTestGate = releaseBackoff
        system.onRestartWait = { enteredBackoff.open() }
        let identity = try #require(host.runningInstance(for: "widgets")?.identity)
        system.instances.removeValue(forKey: identity.pid)
        await host.moduleDidTerminate(identity: identity)
        await enteredBackoff.wait()
        guard case let .idle(.restarting(originalToken, nil), originalTask?, originalNotice) = host.slots["widgets"]?.slot else {
            Issue.record("Expected one scheduled restart with no foreground request")
            return
        }
        let deadline = system.monotonicClock + .seconds(15)

        await host.openWindow(of: .widgets)

        guard case let .idle(.restarting(token, request), task, notice) = host.slots["widgets"]?.slot else {
            Issue.record("Open must leave the crash-policy restart scheduled")
            return
        }
        #expect(token == originalToken)
        #expect(task == originalTask)
        #expect(!originalTask.isCancelled)
        #expect(notice == originalNotice)
        #expect(request?.deadline == (expireDuringSave ? nil : deadline))
        #expect(system.waits == [30])
        #expect(system.launchesBegun == 1)
        releaseBackoff.open()
        await waitForLifecycle { host.modules[url]?.state == .running(102) }
        if expireDuringSave {
            #expect(system.reopenEventsSent.isEmpty)
        } else {
            await waitForLifecycle { system.reopenEventsSent == [102] }
        }
    }

    @Test("The scheduled restart drops an Open that expires during backoff before admitting the launch")
    func restartTimerFiltersExpiredForegroundAtAdmission() async throws {
        let system = FakeSystem()
        let url = system.addModule("widgets")
        let host = makeHost(system)
        await host.start(url)
        let releaseBackoff = TestGate()
        let enteredBackoff = TestGate()
        defer { releaseBackoff.open() }
        system.waitTestGate = releaseBackoff
        system.onRestartWait = { enteredBackoff.open() }
        let identity = try #require(host.runningInstance(for: "widgets")?.identity)
        system.instances.removeValue(forKey: identity.pid)
        await host.moduleDidTerminate(identity: identity)
        await enteredBackoff.wait()
        await host.openWindow(of: .widgets)
        guard case let .idle(.restarting(token, request?), _, _) = host.slots["widgets"]?.slot else {
            Issue.record("The live Open must attach to the scheduled restart")
            return
        }

        system.monotonicClock = request.deadline
        host.transition("widgets", on: .restartTimerFired(opToken: token))
        guard case let .launching(attempt) = host.slots["widgets"]?.slot else {
            Issue.record("The original restart must admit a background launch")
            return
        }
        #expect(attempt.foreground == nil)
        releaseBackoff.open()
        await waitForLifecycle { host.modules[url]?.state == .running(102) }
        #expect(system.windowsShown.isEmpty)
    }
}
