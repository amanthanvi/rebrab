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
struct HeldHiddenOwnerAfterAlwaysHiddenTests: HeldHiddenScenario {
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
