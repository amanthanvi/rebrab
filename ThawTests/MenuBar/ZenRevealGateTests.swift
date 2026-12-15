//
//  ZenRevealGateTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// MB-REV-016, closure item 1: a Touch ID answer that arrives after Zen Mode began reveals nothing. A request made
/// during Zen, and a dialog to turn a lock off, are unaffected.
@MainActor
@Suite("Reveal lock across Zen's start", .timeLimit(.minutes(1)))
struct ZenRevealGateTests {
    private let script = RevealLockScript()
    private let clock = RevealLockClock()
    private let defaults: UserDefaults

    init() throws {
        defaults = try RevealLockFixture.defaults()
    }

    private func gate(locking sections: [MenuBarSectionName] = [.hidden]) -> RevealGate {
        RevealLockFixture.gate(script, clock, defaults, locking: sections)
    }

    @Test("A section's dialog raised before Zen and answered yes after it grants nothing and runs no reveal")
    func sectionAnswerAfterZenStarts() async {
        let gate = gate()
        script.holdsDialog = true
        var retried = 0
        #expect(!gate.admits(revealing: .hidden, origin: .request) { retried += 1 })
        await RevealLockFixture.yield { script.asked == 1 }
        gate.noteZenStarted()
        script.release(.granted)
        await RevealLockFixture.yield { false }
        #expect(retried == 0, "the reveal doesn't run")
        #expect(gate.isLocked(.hidden))
    }

    @Test("An item's dialog raised before Zen and answered yes after it lets the item through nothing")
    func itemAnswerAfterZenStarts() async {
        RevealLockFixture.assign(["com.fx:FX": .hidden], in: defaults)
        let gate = gate()
        script.holdsDialog = true
        let open = Task { await gate.unlockingItem("com.fx:FX", origin: .request) }
        await RevealLockFixture.yield { script.asked == 1 }
        gate.noteZenStarted()
        script.release(.granted)
        #expect(!(await open.value))
        #expect(gate.itemGrants.isEmpty)
    }

    @Test("Settings' Unlock, confirmed by a dialog raised before Zen and answered yes after it, confirms nothing")
    func confirmAfterZenStarts() async {
        let gate = gate()
        script.holdsDialog = true
        let confirm = Task { await gate.confirmsUnlock() }
        await RevealLockFixture.yield { script.asked == 1 }
        gate.noteZenStarted()
        script.release(.granted)
        #expect(!(await confirm.value))
    }

    @Test("A swap's own dialog raised before Zen and answered yes after it authorizes no swap and grants nothing")
    func swapAnswerAfterZenStarts() async {
        let gate = gate()
        script.holdsDialog = true
        let authorization = Task { await gate.authorizeSwap() }
        await RevealLockFixture.yield { script.asked == 1 }
        gate.noteZenStarted()
        script.release(.granted)
        #expect(await authorization.value == nil, "the swap pressed before Zen doesn't run once Zen has started")
        #expect(gate.isLocked(.hidden), "a swap's dialog never grants the section")
    }

    @Test("A request made during Zen doesn't take the answer to a dialog raised before it: it asks for itself")
    func noJoinAcrossZen() async {
        let gate = gate()
        script.holdsDialog = true
        let before = Task { await gate.unlock([.hidden]) }
        await RevealLockFixture.yield { script.asked == 1 }
        gate.noteZenStarted()
        let during = Task { await gate.unlock([.hidden]) }
        await RevealLockFixture.yield { false }
        script.release(.granted)
        #expect(!(await before.value))
        await RevealLockFixture.yield { script.asked == 2 }
        #expect(script.asked == 2, "the request during Zen raised its own dialog")
        #expect(gate.isLocked(.hidden), "nothing is granted by the answer given before")
        script.release(.granted)
        #expect(await during.value)
    }

    @Test("A reveal asked for before Zen, waiting behind another dialog, raises none once Zen has started")
    func noDialogAfterZenStarts() async {
        let gate = gate()
        script.holdsDialog = true
        let turnOff = Task { await gate.mayTurnOff() }
        await RevealLockFixture.yield { script.asked == 1 }
        let reveal = Task { await gate.unlock([.hidden]) }
        await RevealLockFixture.yield { false }
        gate.noteZenStarted()
        script.release(.granted)
        #expect(await turnOff.value)
        await RevealLockFixture.yield { false }
        #expect(script.asked == 1, "no second dialog")
        script.release(.granted)
        #expect(!(await reveal.value))
    }

    @Test("A request made during Zen, through an explicit path, is answered as usual")
    func requestDuringZen() async {
        RevealLockFixture.assign(["com.fx:FX": .hidden], in: defaults)
        let gate = gate()
        gate.noteZenStarted()
        #expect(await gate.unlocking([.hidden], origin: .request))
        #expect(!gate.isLocked(.hidden))
        #expect(await gate.unlockingItem("com.fx:FX", origin: .request))
    }

    @Test("A dialog to turn a lock off still answers across Zen's start")
    func turnOffAcrossZen() async {
        let gate = gate()
        script.holdsDialog = true
        let turnOff = Task { await gate.mayTurnOff() }
        await RevealLockFixture.yield { script.asked == 1 }
        gate.noteZenStarted()
        script.release(.granted)
        #expect(await turnOff.value)
    }
}
