//
//  RehideCancelledCountdownTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Testing
@testable import Thaw

/// A section countdown cancelled before its task first runs touches nothing, the clock included (#436). Its controller
/// has already dropped the task, so a caller waiting for the controller to go idle may return before it runs.
@MainActor
@Suite("A rehide countdown cancelled while queued")
struct RehideCancelledCountdownTests {
    @Test("A countdown cancelled while queued never reads the clock", arguments: [RehideStrategy.smart, .timed])
    func cancelledWhileQueuedReadsNoClock(strategy: RehideStrategy) async {
        let world = RehideWorld()
        world.settings.strategy = strategy
        world.controller.revealed(.hidden)
        #expect(world.controller.hasSectionCountdown(.hidden), "a countdown is queued")
        let reads = world.clockReads
        world.controller.hidden(.hidden)
        #expect(!world.controller.hasSectionCountdown(.hidden), "the controller let go of it")
        // The world outlives the cancelled task's run: its first hop is queued ahead of these.
        await world.settle()
        await world.settle()
        #expect(world.clockReads == reads, "the cancelled countdown read the clock")
        #expect(world.sleeps.isEmpty && world.sectionHides.isEmpty)
    }

    /// The control: a countdown left alone reads the clock in its first hop, so the check above isn't vacuous.
    @Test("A queued countdown left alone reads the clock in its first hop", arguments: [RehideStrategy.smart, .timed])
    func queuedCountdownReadsTheClock(strategy: RehideStrategy) async {
        let world = RehideWorld()
        world.settings.strategy = strategy
        world.controller.revealed(.hidden)
        let reads = world.clockReads
        await world.settle()
        #expect(world.clockReads == reads + 1)
        #expect(world.sleeps == [.milliseconds(250)])
        world.controller.hidden(.hidden)
        await world.finishWaits()
        await world.settle()
        #expect(world.sectionHides.isEmpty)
    }
}
