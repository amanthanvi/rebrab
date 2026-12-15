//
//  HeldHiddenOwnerAfterAlwaysHiddenTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel
import Testing
@testable import Thaw

/// #491: Always Hidden opened inline over a held Hidden closes on its own (the rehide, its unlock running out, or a relock),
/// and the hold shows Hidden again. A Hidden the person had open comes back as theirs, so the last release leaves it open;
/// one the hold opened comes back as the hold's, so the last release closes it. Stubs only: no window, no focus.
@MainActor
@Suite("Whose held Hidden comes back after Always Hidden closes on its own (#491)", .serialized, .scratchDefaults)
struct HeldHiddenOwnerAfterAlwaysHiddenTests {
    /// What closes the inline Always Hidden on its own.
    enum Cause: String, CaseIterable, Sendable {
        /// The automatic rehide (#482).
        case rehide
        /// Always Hidden's unlock runs out (#485).
        case lapse
        /// Every grant ends, as the screen locks (#485).
        case relock
    }

    private struct Setup {
        let world: HeldHiddenWorld
        let gate: RevealGate
        let clock: RevealLockClock
        let holds: HeldSectionReveals
    }

    /// A bar that follows the controller, a gate locking Always Hidden (unlocked now) attached to the manager, and the
    /// holds' real show.
    private func setUp() async throws -> Setup {
        let world = HeldHiddenWorld()
        world.appState.settings.layout.enableAlwaysHiddenSection = true
        world.controller.onShow = { [unowned world] in world.publish($0) }
        world.controller.onHideRevealedSections = { [unowned world] in world.publish(nil) }
        let clock = RevealLockClock()
        let gate = RevealLockFixture.gate(RevealLockScript(), clock, try RevealLockFixture.defaults(), locking: [.alwaysHidden])
        world.manager.revealGate = gate
        gate.attach(world.manager)
        #expect(await gate.unlock([.alwaysHidden]))
        let holds = HeldSectionReveals.make(for: world.manager)
        holds.makeCurrent()
        return Setup(world: world, gate: gate, clock: clock, holds: holds)
    }

    /// The person opens a section on the bar.
    private func open(_ section: MenuBarSection.Name, _ world: HeldHiddenWorld) {
        world.manager.section(withName: section)?.show(forcingInline: true, origin: .request)
    }

    private func close(_ setup: Setup, by cause: Cause) {
        switch cause {
        case .rehide:
            RehideController.Environment.live(appState: setup.world.appState).hideEverySection()
        case .lapse:
            setup.clock.advance(RevealGate.longestUnlock + .seconds(1))
            setup.gate.expire()
        case .relock:
            setup.gate.relockAndHide()
        }
    }

    @Test("A Hidden the person had open comes back as theirs, and the last release leaves it open", arguments: Cause.allCases)
    func personsHiddenStaysOpen(cause: Cause) async throws {
        let setup = try await setUp()
        defer { HeldSectionReveals.current = nil }
        let world = setup.world
        open(.hidden, world)
        #expect(world.controller.revealedSection == .hidden && !world.manager.holdOwnsHiddenReveal, "the person's")
        setup.holds.hold(for: "com.example.a")
        open(.alwaysHidden, world)
        #expect(world.controller.revealedSection == .alwaysHidden)
        close(setup, by: cause)
        #expect(world.controller.revealedSection == .hidden, "\(cause): shown again")
        #expect(!world.manager.holdOwnsHiddenReveal, "\(cause): as the person's")
        setup.holds.release(for: "com.example.a")
        #expect(world.controller.revealedSection == .hidden, "\(cause): the last release leaves it open")
    }

    @Test("A Hidden the hold opened comes back as the hold's, and the last release closes it", arguments: Cause.allCases)
    func holdsHiddenStillCloses(cause: Cause) async throws {
        let setup = try await setUp()
        defer { HeldSectionReveals.current = nil }
        let world = setup.world
        setup.holds.hold(for: "com.example.a")
        #expect(world.controller.revealedSection == .hidden && world.manager.holdOwnsHiddenReveal, "the hold's")
        open(.alwaysHidden, world)
        close(setup, by: cause)
        #expect(world.controller.revealedSection == .hidden, "\(cause): shown again")
        #expect(world.manager.holdOwnsHiddenReveal, "\(cause): as the hold's")
        setup.holds.release(for: "com.example.a")
        #expect(world.controller.revealedSection == nil, "\(cause): the last release closes it")
    }

    @Test("A hold begun under Always Hidden over a closed Hidden: Hidden comes back as the hold's, and the last release closes it", arguments: Cause.allCases)
    func holdUnderAlwaysHiddenOwnsTheReshow(cause: Cause) async throws {
        let setup = try await setUp()
        defer { HeldSectionReveals.current = nil }
        let world = setup.world
        open(.alwaysHidden, world)
        #expect(world.controller.revealedSection == .alwaysHidden, "Always Hidden opened over a closed Hidden")
        setup.holds.hold(for: "com.example.a")
        close(setup, by: cause)
        #expect(world.controller.revealedSection == .hidden, "\(cause): shown again")
        #expect(world.manager.holdOwnsHiddenReveal, "\(cause): as the hold's, which only owed it")
        setup.holds.release(for: "com.example.a")
        #expect(world.controller.revealedSection == nil, "\(cause): the last release closes it")
    }
}
