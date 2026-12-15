//
//  OwnerHealthTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Combine
import Foundation
import Testing
@testable import Thaw

/// An app with menu bar items that stops responding is offered for force quit, with the user confirming each time
/// (MB-SEC-028), and a stuck MenuBarAgent is restarted when that's turned on (MB-SEC-063).
@MainActor
@Suite("Owner health")
struct OwnerHealthTests {
    private let start = ContinuousClock.now

    @Test("An app is offered once it has missed the walk for 20 s and the window server says it isn't responding")
    func offerRule() {
        var health = OwnerHealth()
        let missed: [pid_t: ContinuousClock.Instant] = [10: start, 11: start + .seconds(15), 12: start]
        let early = health.ownersToOffer(unansweredSince: missed, isUnresponsive: { _ in true }, running: [10, 11, 12], now: start + .seconds(19))
        #expect(early.isEmpty)
        let due = health.ownersToOffer(unansweredSince: missed, isUnresponsive: { $0 != 12 }, running: [10, 11, 12], now: start + .seconds(21))
        #expect(due == [10], "11 missed too recently; 12 still answers the window server")
    }

    @Test("Each process is offered once, until it quits; a new process of the same app can be offered again")
    func offeredOnce() {
        var health = OwnerHealth()
        let missed: [pid_t: ContinuousClock.Instant] = [10: start]
        let first = health.ownersToOffer(unansweredSince: missed, isUnresponsive: { _ in true }, running: [10], now: start + .seconds(30))
        let again = health.ownersToOffer(unansweredSince: missed, isUnresponsive: { _ in true }, running: [10], now: start + .seconds(60))
        #expect(first == [10] && again.isEmpty, "Not Now stands")
        _ = health.ownersToOffer(unansweredSince: [:], isUnresponsive: { _ in true }, running: [], now: start + .seconds(61))
        #expect(health.offered.isEmpty, "the process quit")
        let reused = health.ownersToOffer(unansweredSince: missed, isUnresponsive: { _ in true }, running: [10], now: start + .seconds(90))
        #expect(reused == [10])
    }

    @Test("MenuBarAgent is restarted after 15 s of not responding at every look, only when turned on, once per process")
    func agentRule() {
        var health = OwnerHealth()
        let answers = [0, 14, 16, 40].map { health.shouldRestartAgent(pid: 5, isUnresponsive: true, enabled: true, now: start + .seconds($0)) }
        #expect(answers == [false, false, true, false], "after 15 s, and once per process")
        var off = OwnerHealth()
        let offAnswers = [0, 30].map { off.shouldRestartAgent(pid: 5, isUnresponsive: true, enabled: false, now: start + .seconds($0)) }
        #expect(offAnswers == [false, false], "off by default")
        var recovered = OwnerHealth()
        let looks: [(Int, Bool)] = [(0, true), (10, false), (16, true), (32, true)]
        let recoveredAnswers = looks.map { recovered.shouldRestartAgent(pid: 5, isUnresponsive: $0.1, enabled: true, now: start + .seconds($0.0)) }
        #expect(recoveredAnswers == [false, false, false, true], "a look that answered starts the count again")
    }

    @MainActor
    private final class Calls {
        var asked: [String] = []
        var answer = false
        var quit: [pid_t] = []
        var restarts = 0
        var restartEnabled = false
        var apps: [pid_t: String] = [10: "Stuck", 5: "MenuBarAgent"]
        var scans = 0
        var agentLookups = 0
        var probes = [pid_t]()
        var unresponsive: Set<pid_t> = [10]
        var stoodDown = false
        var now = ContinuousClock.now
        /// When app 10 first missed the walk: fixed, so every monitor in a test sees the same stuck app.
        lazy var missedAt = now
    }

    private func monitor(_ calls: Calls, restarts: Bool = false) -> OwnerHealthMonitor {
        calls.restartEnabled = restarts
        let missedAt = calls.missedAt
        let monitor = OwnerHealthMonitor(environment: .init(
            unansweredSince: { calls.apps[10] == nil ? [:] : [10: missedAt] },
            isUnresponsive: { pid in
                calls.probes.append(pid)
                return calls.unresponsive.contains(pid)
            },
            runningApps: {
                calls.scans += 1
                return calls.apps
            },
            agentPID: {
                calls.agentLookups += 1
                return 5
            },
            restartsMenuBar: { calls.restartEnabled },
            isStoodDown: { calls.stoodDown },
            confirmForceQuit: { name in
                calls.asked.append(name)
                return calls.answer
            },
            forceQuit: { calls.quit.append($0) },
            restartMenuBar: { calls.restarts += 1 },
            now: { calls.now },
            schedule: { _ in AnyCancellable { /* The test drives the looks. */ } }
        ))
        // Started as the session starts it; the looks are the test's own calls.
        monitor.start()
        return monitor
    }

    @Test("A healthy bar with automatic restart off needs no process or Window Server queries")
    func quietLooks() async {
        let calls = Calls()
        calls.apps.removeValue(forKey: 10)
        let monitor = monitor(calls)
        for _ in 0 ..< 4 { await monitor.look() }
        #expect(calls.scans == 0)
        #expect(calls.agentLookups == 0)
        #expect(calls.probes.isEmpty)
    }

    @Test("A short miss needs no probe. A declined offer lasts until the process quits.")
    func waitForOffer() async {
        let calls = Calls()
        let monitor = monitor(calls)
        await monitor.look()
        #expect(calls.probes.isEmpty)
        calls.now += OwnerHealth.offerAfter
        await monitor.look()
        await monitor.look()
        #expect(calls.probes == [10])
        #expect(calls.asked == ["Stuck"])
        calls.apps.removeValue(forKey: 10)
        await monitor.look()
        calls.apps[10] = "New app"
        await monitor.look()
        #expect(calls.asked == ["Stuck", "New app"])
    }

    @Test("Enabling automatic restart starts a fresh observation interval")
    func restartAfterOptIn() async {
        let calls = Calls()
        calls.apps.removeValue(forKey: 10)
        calls.unresponsive = [5]
        let monitor = monitor(calls, restarts: true)
        await monitor.look()
        calls.restartEnabled = false
        calls.now += .seconds(20)
        await monitor.look()
        calls.restartEnabled = true
        await monitor.look()
        #expect(calls.restarts == 0)
        calls.now += OwnerHealth.agentRestartAfter
        await monitor.look()
        #expect(calls.restarts == 1)
    }

    @Test("The user is asked, by the app's name; Not Now quits nothing, and Force Quit quits only the one that's still stuck")
    func monitorAsks() async {
        let calls = Calls()
        let declined = monitor(calls)
        calls.now += .seconds(25)
        await declined.look()
        #expect(calls.asked == ["Stuck"] && calls.quit.isEmpty)
        let accepted = monitor(calls)
        calls.answer = true
        await accepted.look()
        #expect(calls.quit == [10])
        let recovered = monitor(calls)
        calls.quit = []
        calls.unresponsive = []
        await recovered.look()
        #expect(calls.quit.isEmpty, "an app that answers the window server isn't offered or quit")
    }

    @Test("A stuck MenuBarAgent is restarted only with the setting on")
    func monitorRestarts() async {
        let calls = Calls()
        calls.unresponsive = [5]
        let off = monitor(calls)
        await off.look()
        calls.now += .seconds(20)
        await off.look()
        #expect(calls.restarts == 0)
        let on = monitor(calls, restarts: true)
        await on.look()
        calls.now += .seconds(20)
        await on.look()
        #expect(calls.restarts == 1)
    }

    @Test("Stopped, or while Rebrab is stood down, a due owner isn't offered and a stuck agent isn't restarted")
    func stoppedOrStoodDownDoesNothing() async {
        let calls = Calls()
        calls.unresponsive = [10, 5]
        calls.answer = true
        let stopped = monitor(calls, restarts: true)
        await stopped.look()
        calls.now += .seconds(25)
        stopped.stop()
        await stopped.look()
        #expect(calls.asked.isEmpty && calls.quit.isEmpty && calls.restarts == 0, "stopped: Restore and Quit, or quit")
        let standing = monitor(calls, restarts: true)
        calls.stoodDown = true
        await standing.look()
        calls.now += .seconds(20)
        await standing.look()
        #expect(calls.asked.isEmpty && calls.quit.isEmpty && calls.restarts == 0, "stood down: another manager, or a restore")
        calls.stoodDown = false
        await standing.look()
        #expect(calls.asked == ["Stuck"], "back to work once the stand-down ends")
    }

    @Test("The ledger lists every owner that hasn't answered on time since it missed, with when it first missed")
    func ledgerUnanswered() {
        var ledger = SlowResponderLedger()
        ledger.timedOut(10, now: start)
        ledger.timedOut(10, now: start + .seconds(8))
        ledger.stillUnresponsive(11, now: start + .seconds(3))
        #expect(ledger.unansweredSince() == [10: start, 11: start + .seconds(3)])
        ledger.answered(10)
        #expect(ledger.unansweredSince().keys.sorted() == [11])
    }
}
