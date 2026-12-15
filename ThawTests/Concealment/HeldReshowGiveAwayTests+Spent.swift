//
//  HeldReshowGiveAwayTests+Spent.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel
import Testing
@testable import Thaw

/// #494: when the give-away a held-back reshow leaves is spent, ends, or is never set. Stubs only, as the suite.
extension HeldReshowGiveAwayTests {
    // MARK: When the give-away is spent

    @Test("A return the reveal lock refuses spends the give-away: a later return is the hold's")
    func refusedReturnSpendsIt() async throws {
        let setup = try await setUp(locking: [.hidden, .alwaysHidden])
        defer { HeldSectionReveals.current = nil }
        let world = setup.world
        // The unlock running out ends Hidden's grant too.
        await personsHiddenHeldBackByZen(setup, .lapse, unlocking: [.hidden, .alwaysHidden])
        #expect(setup.gate.isLocked(.hidden))
        zenEnds(world)
        #expect(world.controller.revealedSection == nil, "Zen's end: the lock refuses the return")
        // The person turns Hidden's lock off. A grant from a reveal wouldn't outlast the next Zen's start (noteZenStarted).
        setup.gate.setLock(false, .hidden)
        #expect(!setup.gate.isLocked(.hidden))
        zenOnAndOff(world)
        #expect(world.controller.revealedSection == .hidden && world.manager.holdOwnsHiddenReveal, "the later return is the hold's")
        setup.holds.release(for: "com.example.a")
        #expect(world.controller.revealedSection == nil, "the last release closes it")
    }

    @Test("A return a panel holds back again keeps the give-away for the panel's close")
    func keptWhileHeldBackAgain() async throws {
        let setup = try await setUp()
        defer { HeldSectionReveals.current = nil }
        let world = setup.world
        await personsHiddenHeldBackByZen(setup, .lapse)
        let panel = try panelUp(world)
        zenEnds(world)
        #expect(world.controller.revealedSection == nil && setup.holds.waitsBehindPanel, "Zen's end: the return waits behind the panel")
        await panelCloses(panel, setup.holds)
        #expect(world.controller.revealedSection == .hidden && !world.manager.holdOwnsHiddenReveal, "back as the person's")
        setup.holds.release(for: "com.example.a")
        #expect(world.controller.revealedSection == .hidden, "the last release leaves it open")
    }

    @Test("A return that finds Hidden already shown spends the give-away: a later Hidden the hold opened is the hold's (R495 S1)")
    func spentWhenHiddenIsAlreadyShown() async throws {
        let setup = try await setUp()
        defer { HeldSectionReveals.current = nil }
        let world = setup.world
        await personsHiddenHeldBackByZen(setup, .lapse)
        // The person opens Hidden again during Zen; Zen's end finds it shown.
        open(.hidden, world)
        zenEnds(world)
        #expect(world.controller.revealedSection == .hidden && !world.manager.holdOwnsHiddenReveal, "the person's")
        alwaysShowOff(world)
        // The module asks again: Hidden isn't shown, suppressed or parked, so the hold opens it as its own.
        setup.holds.hold(for: "com.example.a")
        #expect(world.controller.revealedSection == .hidden && world.manager.holdOwnsHiddenReveal, "the hold's")
        zenOnAndOff(world)
        #expect(world.controller.revealedSection == .hidden && world.manager.holdOwnsHiddenReveal, "still the hold's after Zen")
        setup.holds.release(for: "com.example.a")
        #expect(world.controller.revealedSection == nil, "the last release closes it")
    }

    @Test("A reshow the lock refuses at the close sets nothing: a later return is the hold's (R495 S2)", arguments: [Cause.lapse, .relock])
    func refusedAtTheCloseSetsNothing(cause: Cause) async throws {
        let setup = try await setUp(locking: [.hidden, .alwaysHidden])
        defer { HeldSectionReveals.current = nil }
        let world = setup.world
        open(.hidden, world)
        setup.holds.hold(for: "com.example.a")
        open(.alwaysHidden, world)
        close(setup, by: cause)
        #expect(setup.gate.isLocked(.hidden) && world.controller.revealedSection == nil, "\(cause): the reshow is refused")
        setup.gate.setLock(false, .hidden)
        zenOnAndOff(world)
        #expect(world.controller.revealedSection == .hidden && world.manager.holdOwnsHiddenReveal, "\(cause): the later return is the hold's")
        setup.holds.release(for: "com.example.a")
        #expect(world.controller.revealedSection == nil, "\(cause): the last release closes it")
    }

    @Test("A reshow made at once sets nothing: a later held-back return is the hold's (R495 S2)")
    func madeAtOnceSetsNothing() async throws {
        let setup = try await setUp()
        defer { HeldSectionReveals.current = nil }
        let world = setup.world
        open(.hidden, world)
        setup.holds.hold(for: "com.example.a")
        open(.alwaysHidden, world)
        close(setup, by: .lapse)
        #expect(world.controller.revealedSection == .hidden && !world.manager.holdOwnsHiddenReveal, "given away at once (#491)")
        alwaysShowOff(world)
        setup.holds.hold(for: "com.example.a")
        #expect(world.manager.holdOwnsHiddenReveal, "the hold opens it as its own")
        zenOnAndOff(world)
        #expect(world.controller.revealedSection == .hidden && world.manager.holdOwnsHiddenReveal, "the later return is the hold's")
        setup.holds.release(for: "com.example.a")
        #expect(world.controller.revealedSection == nil, "the last release closes it")
    }

    /// What ends the give-away before Zen's end.
    enum Clear: String, CaseIterable, Sendable {
        case byHand, lastRelease, withdrawal, alwaysHiddenAgain
    }

    @Test("A close by hand, the last release, a withdrawal or Always Hidden opening again ends the give-away", arguments: Clear.allCases)
    func clearedBeforeTheReturn(clear: Clear) async throws {
        let setup = try await setUp()
        defer { HeldSectionReveals.current = nil }
        let world = setup.world
        await personsHiddenHeldBackByZen(setup, .lapse)
        var holder = "com.example.a"
        switch clear {
        case .byHand:
            world.manager.section(withName: .hidden)?.hideByHand()
        case .lastRelease:
            setup.holds.release(for: holder)
            holder = "com.example.b"
            setup.holds.hold(for: holder)
        case .withdrawal:
            #expect(setup.holds.withdraw(senders: [holder]))
            setup.holds.concealIfUnheld()
            holder = "com.example.b"
            setup.holds.hold(for: holder)
        case .alwaysHiddenAgain:
            // Over a Hidden that isn't showing, and closed again before Zen's end.
            #expect(await setup.gate.unlock([.alwaysHidden]))
            open(.alwaysHidden, world)
            #expect(world.controller.revealedSection == .alwaysHidden)
            setup.gate.relockAndHide()
        }
        #expect(world.controller.revealedSection == nil, "\(clear): nothing shows during Zen")
        zenEnds(world)
        #expect(world.controller.revealedSection == .hidden && world.manager.holdOwnsHiddenReveal, "\(clear): the return is the hold's")
        setup.holds.release(for: holder)
        #expect(world.controller.revealedSection == nil, "\(clear): the last release closes it")
    }
}
