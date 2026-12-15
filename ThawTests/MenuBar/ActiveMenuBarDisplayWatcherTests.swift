//
//  ActiveMenuBarDisplayWatcherTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import Testing
@testable import Thaw

@Suite("Active menu bar display watcher")
@MainActor
struct ActiveMenuBarDisplayWatcherTests {
    @MainActor
    final class Probe {
        var displayID: CGDirectDisplayID? = 1
        var changes = 0
    }

    @Test("A move of the active menu bar to another display is reported once")
    func reportsAMove() {
        let probe = Probe()
        let watcher = ActiveMenuBarDisplayWatcher(readDisplayID: { probe.displayID })
        watcher.onChange = { probe.changes += 1 }
        watcher.check()
        #expect(probe.changes == 0)

        probe.displayID = 2
        watcher.check()
        watcher.check()
        #expect(probe.changes == 1)
    }

    @Test("Losing track of the active display is not a move")
    func ignoresUnknown() {
        let probe = Probe()
        let watcher = ActiveMenuBarDisplayWatcher(readDisplayID: { probe.displayID })
        watcher.onChange = { probe.changes += 1 }
        watcher.check()
        probe.displayID = nil
        watcher.check()
        probe.displayID = 1
        watcher.check()
        #expect(probe.changes == 0)
    }

    @Test("A throttled check reads again only after the throttle interval; a plain one always reads")
    func throttledChecks() {
        let probe = Probe()
        var reads = 0
        let watcher = ActiveMenuBarDisplayWatcher(readDisplayID: { reads += 1; return probe.displayID })
        watcher.onChange = { probe.changes += 1 }
        let start = ContinuousClock.now
        watcher.check(throttled: true, now: start)
        probe.displayID = 2
        watcher.check(throttled: true, now: start + .milliseconds(50))
        #expect(reads == 1)
        #expect(probe.changes == 0, "Too soon to read again")

        watcher.check(throttled: true, now: start + .milliseconds(150))
        #expect(reads == 2)
        #expect(probe.changes == 1)

        watcher.check(now: start + .milliseconds(160))
        #expect(reads == 3, "A click always reads")
    }

    @Test("The one-second check exists only while something needs it and the displays are awake")
    func timerFollowsNeedAndGate() {
        let gate = IdleGate(center: NotificationCenter())
        var isNeeded = false
        let watcher = ActiveMenuBarDisplayWatcher(readDisplayID: { 1 }, idleGate: gate)
        watcher.isNeeded = { isNeeded }
        watcher.updateTimer()
        #expect(!watcher.isTimerArmed)

        isNeeded = true
        watcher.updateTimer()
        #expect(watcher.isTimerArmed)

        gate.note(.displaysSlept)
        watcher.updateTimer()
        #expect(!watcher.isTimerArmed)

        gate.note(.displaysWoke)
        watcher.updateTimer()
        #expect(watcher.isTimerArmed)

        isNeeded = false
        watcher.updateTimer()
        #expect(!watcher.isTimerArmed)
    }

    @Test("Clicks and pointer moves skip display lookups while no visibility rule needs them")
    func eventsFollowDisplayRules() {
        let gate = IdleGate(center: NotificationCenter())
        let probe = Probe()
        var reads = 0
        var settingsReads = 0
        var needed = false
        let watcher = ActiveMenuBarDisplayWatcher(readDisplayID: { reads += 1; return probe.displayID }, idleGate: gate)
        watcher.onChange = { probe.changes += 1 }
        watcher.isNeeded = { settingsReads += 1; return needed }
        watcher.updateTimer()
        for _ in 0 ..< 500 {
            watcher.check()
            watcher.check(throttled: true)
        }
        #expect(reads == 0 && settingsReads == 1)

        needed = true
        watcher.updateTimer()
        #expect(reads == 1)
        probe.displayID = 2
        watcher.check()
        #expect(reads == 2 && probe.changes == 1)
        gate.note(.displaysSlept)
        watcher.updateTimer()
        probe.displayID = 3
        gate.note(.displaysWoke)
        watcher.updateTimer()
        #expect(reads == 3 && probe.changes == 2)

        needed = false
        watcher.updateTimer()
        watcher.check()
        #expect(reads == 3)
    }
}
