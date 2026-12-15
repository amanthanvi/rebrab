//
//  AdapterStartupTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchNowPlaying
import Synchronization
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AdapterStartupTests {
    private final class Clock: Sendable {
        let time = Mutex(ContinuousClock.now)
    }

    @MainActor
    private final class Rig {
        let launcher = FakeLauncher()
        let schedule = ManualSchedule()
        private let clock: Clock
        let supervisor: AdapterSupervisor
        var child: FakeChild { launcher.children[launcher.children.count - 1] }

        init(startImmediately: Bool = true) {
            let clock = Clock()
            self.clock = clock
            supervisor = AdapterSupervisor(
                command: AdapterCommand(executable: "/fixture", arguments: [], environment: [:]),
                codeCheck: .skipped,
                launcher: launcher,
                schedule: schedule.schedule,
                monotonicNow: { clock.time.withLock { $0 } }
            )
            if startImmediately { supervisor.start() }
        }

        func advance(by duration: Duration) {
            clock.time.withLock { $0 = $0.advanced(by: duration) }
        }

        func expire() async {
            schedule.fire(AdapterSupervisor.startupTimeout)
            await settle()
        }
    }

    @Test(arguments: [false, true])
    func interruptingAQueuedWakeCancelsItsOnlyAcquisition(stops: Bool) async {
        let gate = AdapterStreamGate()
        let old = Rig(startImmediately: false)
        old.supervisor.launchGate = gate
        old.supervisor.start()
        let reaping = old.child
        old.supervisor.stop()

        let next = Rig(startImmediately: false)
        next.supervisor.launchGate = gate
        next.supervisor.systemWillSleep()
        next.supervisor.start()
        defer { next.supervisor.stop() }
        next.supervisor.systemDidWake()
        next.supervisor.systemDidWake()
        #expect(gate.pendingAcquisitions == 1)
        #expect(next.launcher.children.isEmpty)

        if stops {
            next.supervisor.stop()
        } else {
            next.supervisor.systemWillSleep()
        }
        #expect(gate.pendingAcquisitions == 0)
        reaping.finish(.exited(0))
        await settle()
        #expect(next.launcher.children.isEmpty)
        #expect(next.supervisor.state == (stops ? .idle : .suspended))

        next.supervisor.systemDidWake()
        #expect(next.launcher.children.count == (stops ? 0 : 1))
    }

    @Test(arguments: [false, true])
    func onTimeSnapshotWinsAgainstQueuedExpiry(late: Bool) async throws {
        let rig = Rig()
        defer { rig.supervisor.stop() }
        let expiry = try #require(rig.schedule.firstWork(after: AdapterSupervisor.startupTimeout))
        var lines = 0
        rig.supervisor.onLine = { _ in lines += 1 }
        rig.advance(by: .seconds(late ? 11 : 9))
        rig.child.emit(String(decoding: streamLine([:]), as: UTF8.self))
        expiry()
        await settle()

        if late {
            #expect(lines == 0)
            #expect(rig.child.stopCount == 1)
            #expect(rig.schedule.pendingHealthyRuns == 0)
        } else {
            #expect(lines == 1)
            #expect(rig.child.stopCount == 0)
            #expect(rig.schedule.pendingHealthyRuns == 1)
            // Firing cancelled work for this same launch is harmless.
            expiry()
            await settle()
            #expect(rig.child.stopCount == 0)
            #expect(rig.supervisor.failures == 0)
        }
    }

    @Test func oversizedFirstLineStartsHealthyRunOnce() async throws {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        defer { controller.stop() }
        let child = try #require(harness.launcher.children.first)
        let expiry = try #require(harness.schedule.firstWork(after: AdapterSupervisor.startupTimeout))
        child.dropLine()
        await settle()
        #expect(harness.schedule.pendingCount(AdapterSupervisor.startupTimeout) == 0)
        #expect(harness.schedule.pendingHealthyRuns == 1)
        expiry()
        await settle()
        #expect(child.stopCount == 0)
        #expect(controller.route == .adapter)
        await harness.emit(samplePayload(), diff: true)
        #expect(controller.track == nil)
        await harness.emit(samplePayload())
        #expect(controller.track?.title == "Song A")
        #expect(harness.schedule.delays.count { $0 == AdapterSupervisor.healthyRun } == 1)
    }

    @Test func anExpiredDeadlineCannotStopAReplacementLaunch() async throws {
        let rig = Rig()
        defer { rig.supervisor.stop() }
        let expiry = try #require(rig.schedule.firstWork(after: AdapterSupervisor.startupTimeout))
        expiry()
        rig.supervisor.stop()
        rig.supervisor.start()
        #expect(rig.launcher.children.count == 2)
        await settle()
        #expect(rig.child.stopCount == 0)
        #expect(rig.supervisor.failures == 0)
    }

    @Test func inWindowReceiptBeatsExpiryWhileRegistering() async throws {
        let initial = ContinuousClock.now
        let hold = Mutex(false)
        let release = DispatchSemaphore(value: 0)
        let entered = AsyncStream.makeStream(of: Bool.self)
        let launcher = FakeLauncher()
        let schedule = ManualSchedule()
        let supervisor = AdapterSupervisor(
            command: AdapterCommand(executable: "/fixture", arguments: [], environment: [:]),
            codeCheck: .skipped, launcher: launcher, schedule: schedule.schedule,
            monotonicNow: {
                guard hold.withLock({ $0 }) else { return initial }
                let receipt = initial.advanced(by: .seconds(9))
                entered.continuation.yield(true)
                _ = release.wait(timeout: .now() + .seconds(5))
                return receipt
            }
        )
        supervisor.start()
        defer { supervisor.stop() }
        let child = try #require(launcher.children.first)
        let expiry = try #require(schedule.firstWork(after: AdapterSupervisor.startupTimeout))
        let line = String(decoding: streamLine([:]), as: UTF8.self)
        hold.withLock { $0 = true }
        DispatchQueue.global().async { child.emit(line) }
        var events = entered.stream.makeAsyncIterator()
        try #require(await events.next() == true)

        // In the mutant expiry returns immediately, allowing its queued work to run while
        // the reader is still paused. The real expiry waits for receipt registration.
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(150)) { release.signal() }
        expiry()
        await settle()
        entered.continuation.finish()
        #expect(child.stopCount == 0)
        #expect(schedule.pendingHealthyRuns == 1)
    }

    @Test func onlyAFullSnapshotCompletesStartup() async {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        defer { controller.stop() }
        let malformed = [
            #"{"type":"data","payload":{}}"#,
            #"{"type":"data","diff":0,"payload":{}}"#,
            #"{"type":"data","diff":"false","payload":{}}"#,
            #"{"type":"data","diff":null,"payload":{}}"#,
        ]
        for line in malformed {
            harness.launcher.children.first?.emit(line)
            await settle()
            #expect(harness.schedule.pendingHealthyRuns == 0)
            #expect(!controller.decoder.saysNothingPlays)
        }
        await harness.emit(samplePayload(), diff: true)
        #expect(controller.track == nil)
        #expect(harness.schedule.pendingHealthyRuns == 0)
        await harness.emit(["canonicalIdentifier": "untitled"])
        #expect(harness.schedule.pendingHealthyRuns == 1)
        #expect(!controller.decoder.saysNothingPlays)
        await harness.emit([:])
        #expect(controller.decoder.saysNothingPlays)
    }

    @Test(arguments: [false, true])
    func wakeWaitsForTimedOutChild(stopAndRestart: Bool) async {
        let rig = Rig()
        defer { rig.supervisor.stop() }
        await rig.expire()
        let old = rig.child
        #expect(old.stopCount == 1)
        #expect(rig.supervisor.failures == 0)
        if stopAndRestart {
            rig.supervisor.stop()
            rig.supervisor.start()
        } else {
            rig.supervisor.systemWillSleep()
            rig.supervisor.systemDidWake()
        }
        #expect(rig.launcher.children.count == 1)
        var lines = 0
        rig.supervisor.onLine = { _ in lines += 1 }
        old.emit(String(decoding: streamLine(samplePayload()), as: UTF8.self))
        old.dropLine()
        await settle()
        #expect(lines == 0)
        #expect(rig.supervisor.droppedLines == 0)
        old.finish(.exited(0))
        await settle()
        if !stopAndRestart {
            #expect(rig.supervisor.failures == 1)
            #expect(rig.schedule.pendingRetries == 1)
            rig.schedule.fireRetries()
        } else {
            #expect(rig.supervisor.failures == 0)
            #expect(rig.schedule.pendingRetries == 0)
        }
        #expect(rig.launcher.children.count == 2)
        old.finish(.exited(0))
        await settle()
        #expect(rig.supervisor.failures == (stopAndRestart ? 0 : 1))
    }

    @Test func silentChildrenExhaustStartupBudget() async {
        let rig = Rig()
        defer { rig.supervisor.stop() }
        for attempt in 1 ... AdapterSupervisor.maxTries {
            let child = rig.child
            await rig.expire()
            #expect(child.stopCount == 1)
            child.finish(.exited(0))
            await settle()
            #expect(rig.supervisor.failures == attempt)
            rig.schedule.fireRetries()
        }
        #expect(rig.supervisor.state == .gaveUp)
        #expect(rig.schedule.retryDelays == AdapterSupervisor.retryDelays)
    }
}
