//
//  HeldHiddenAfterAlwaysHiddenLapseTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel
import Testing
@testable import Thaw

/// #485: Always Hidden's unlock running out, or a relock as the screen locks or the Mac sleeps, closes an inline Always
/// Hidden and the held Hidden with it. The hold shows Hidden again at once, as an automatic reveal the reveal lock may
/// refuse, when it showed under Always Hidden (#482's note). A section's own hide, which a close by hand runs, doesn't.
/// Stubs only: no window, no focus.
@MainActor
@Suite("A held Hidden after Always Hidden's unlock runs out or the screen locks (#485)", .serialized, .scratchDefaults)
struct HeldHiddenAfterAlwaysHiddenLapseTests: HeldHiddenScenario {
    private func hiddenShows(_ world: HeldHiddenWorld) -> Int {
        world.controller.shownSections.filter { $0 == .hidden }.count
    }

    /// Whether a prompt started after the close. A refused reveal starts its prompt in a Task, so the main actor runs
    /// before this answers; a prompt is held, and dismissed when the test ends (R490 S1).
    private func prompted(_ script: RevealLockScript) async -> Bool {
        await script.waitForHeldPrompt(1, timeout: .milliseconds(300))
    }

    @Test("A held, unlocked Hidden comes back at once after Always Hidden closes", arguments: [Cause.lapse, .relock])
    func heldHiddenComesBack(cause: Cause) async throws {
        let setup = try await setUp(locking: [.alwaysHidden])
        defer {
            HeldSectionReveals.current = nil
            setup.script.abort()
        }
        let world = setup.world
        setup.holds.hold(for: "com.example.a")
        open(.alwaysHidden, world)
        #expect(world.controller.revealedSection == .alwaysHidden && hiddenShows(world) == 1)
        let asked = setup.script.asked
        setup.script.holdsDialog = true
        close(setup, by: cause)
        #expect(setup.gate.isLocked(.alwaysHidden), "\(cause): Always Hidden's grant ended")
        #expect(hiddenShows(world) == 2 && world.controller.revealedSection == .hidden, "\(cause): shown again")
        // The reshow runs after the close's desired states, so Rebrab's icon reads Hidden as shown (R490 N1).
        #expect(world.manager.section(withName: .hidden)?.desiredState == .showSection, "\(cause): Hidden reads shown")
        #expect(world.manager.section(withName: .alwaysHidden)?.desiredState == .hideSection, "\(cause): Always Hidden reads hidden")
        #expect(await !prompted(setup.script) && setup.script.asked == asked, "\(cause): nothing asks")
    }

    @Test("A locked Hidden stays dark after Always Hidden closes, and nothing asks", arguments: [Cause.lapse, .relock])
    func lockedHiddenStaysDark(cause: Cause) async throws {
        let setup = try await setUp(locking: [.hidden, .alwaysHidden])
        defer {
            HeldSectionReveals.current = nil
            setup.script.abort()
        }
        let world = setup.world
        setup.holds.hold(for: "com.example.a")
        open(.alwaysHidden, world)
        let asked = setup.script.asked
        setup.script.holdsDialog = true
        close(setup, by: cause)
        #expect(setup.gate.isLocked(.hidden), "\(cause): Hidden's grant ended too")
        #expect(hiddenShows(world) == 1 && world.controller.revealedSection == nil, "\(cause): the automatic reveal is refused")
        #expect(await !prompted(setup.script) && setup.script.asked == asked, "\(cause): nothing asks")
        #expect(setup.holds.isHeld)
    }

    @Test("While Zen is on, a held Hidden stays dark after Always Hidden closes", arguments: [Cause.lapse, .relock])
    func zenKeepsTheHeldHiddenDark(cause: Cause) async throws {
        let setup = try await setUp(locking: [.alwaysHidden])
        let world = setup.world
        defer {
            HeldSectionReveals.current = nil
            world.manager.isZenModeActive = false
        }
        setup.holds.hold(for: "com.example.a")
        open(.alwaysHidden, world)
        #expect(hiddenShows(world) == 1)
        world.manager.isZenModeActive = true
        close(setup, by: cause)
        #expect(hiddenShows(world) == 1 && world.controller.revealedSection == nil, "\(cause): the reshow goes through the hold, which Zen holds back")
        #expect(setup.holds.isHeld)
    }

    @Test("A by-hand close of Always Hidden still leaves the held Hidden closed")
    func handCloseOfAlwaysHiddenStands() async throws {
        let setup = try await setUp(locking: [.alwaysHidden])
        defer { HeldSectionReveals.current = nil }
        let world = setup.world
        setup.holds.hold(for: "com.example.a")
        open(.alwaysHidden, world)
        world.manager.section(withName: .alwaysHidden)?.hideByHand()
        #expect(setup.gate.isLocked(.alwaysHidden), "its own hide ends the grant")
        #expect(hiddenShows(world) == 1 && world.controller.revealedSection == nil, "the person's close stands")
    }

    @Test("A held Hidden the person closed by hand before Always Hidden opened stays closed when the unlock runs out")
    func handClosedHiddenStaysClosed() async throws {
        let setup = try await setUp(locking: [.alwaysHidden])
        defer { HeldSectionReveals.current = nil }
        let world = setup.world
        setup.holds.hold(for: "com.example.a")
        world.manager.section(withName: .hidden)?.hideByHand()
        // That hide ended every grant; the person unlocks Always Hidden again to open it.
        #expect(await setup.gate.unlock([.alwaysHidden]))
        open(.alwaysHidden, world)
        #expect(world.controller.revealedSection == .alwaysHidden)
        close(setup, by: .lapse)
        #expect(hiddenShows(world) == 1 && world.controller.revealedSection == nil, "the person's close stands")
    }
}
