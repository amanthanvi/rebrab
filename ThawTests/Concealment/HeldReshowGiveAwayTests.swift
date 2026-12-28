//
//  HeldReshowGiveAwayTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// #494: Always Hidden opened inline over the person's held Hidden closes on its own (the rehide, its unlock running out,
/// or a relock) while a panel or Zen holds the hold's reshow back. The return at the panel's close or Zen's end is then
/// the person's, so the last release leaves it open; the hold's own Hidden still closes. Stubs only: an off-screen Bar,
/// no window on any screen, no focus.
@MainActor
@Suite("A held-back reshow after Always Hidden closes on its own comes back as the person's (#494)", .serialized, .scratchDefaults)
struct HeldReshowGiveAwayTests: HeldHiddenScenario {
    /// What a held reshow waits behind.
    enum Front: String, CaseIterable, Sendable {
        /// A Hidden section panel, as Settings' open-bar button shows.
        case sectionPanel
        /// A group's folder, the common route; its close takes the panel's other branch (no relock).
        case folder
    }

    /// A Hidden section panel, or a folder, up over the inline bar.
    func panelUp(_ world: HeldHiddenWorld, _ front: Front = .sectionPanel) throws -> ThawBarPanel {
        let panel = try OffScreenBar.install(in: world.appState)
        let screen = try #require(NSScreen.main)
        switch front {
        case .sectionPanel: #expect(panel.show(section: .hidden, on: screen))
        case .folder: #expect(panel.show(section: .hidden, on: screen, presentation: .folder, folderMembers: []))
        }
        return panel
    }

    /// The panel closes on its own; its close brings a waiting hold back on the next turn. Waits, a bounded number of
    /// turns, until the hold no longer waits.
    func panelCloses(_ panel: ThawBarPanel, _ holds: HeldSectionReveals) async {
        OffScreenBar.remove(panel)
        for _ in 0 ..< 200 where holds.waitsBehindPanel {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(!holds.waitsBehindPanel, "the panel's close brought the hold back")
    }

    /// The person's Hidden comes and goes without a close by hand: turning Always Show off closes what it shows
    /// (`presentAlwaysShowTarget(nil)` → `hideRevealedSections`), which nothing in the holds sees.
    func alwaysShowOff(_ world: HeldHiddenWorld) {
        world.controller.hideRevealedSections()
        #expect(world.controller.revealedSection == nil)
    }

    /// Zen on and off with nothing the person opened during it: Zen's end runs the hold's return.
    func zenOnAndOff(_ world: HeldHiddenWorld) {
        world.manager.activateZenMode()
        zenEnds(world)
    }

    func zenEnds(_ world: HeldHiddenWorld) {
        world.manager.deactivateZenMode(dragging: false)
    }

    /// Zen on, as the person unlocks again what Zen's start locked.
    func zenStarts(_ setup: Setup, unlocking sections: [MenuBarSectionName]) async {
        setup.world.manager.activateZenMode()
        #expect(await setup.gate.unlock(sections), "Zen's start ends every grant")
    }

    /// Zen on, then the person's Hidden, a hold and Always Hidden over it, which closes on its own: Zen holds the reshow
    /// back.
    func personsHiddenHeldBackByZen(
        _ setup: Setup,
        _ cause: Cause,
        unlocking sections: [MenuBarSectionName] = [.alwaysHidden]
    ) async {
        let world = setup.world
        await zenStarts(setup, unlocking: sections)
        open(.hidden, world)
        #expect(world.controller.revealedSection == .hidden && !world.manager.holdOwnsHiddenReveal, "the person's, during Zen")
        setup.holds.hold(for: "com.example.a")
        open(.alwaysHidden, world)
        #expect(world.controller.revealedSection == .alwaysHidden)
        close(setup, by: cause)
        #expect(world.controller.revealedSection == nil, "\(cause): Zen holds the reshow back")
    }

    // MARK: The held-back reshow is the person's

    @Test(
        "Parked: the panel's close brings the person's Hidden back as theirs, and the last release leaves it open",
        arguments: Cause.allCases, Front.allCases
    )
    func parkedReshowIsThePersons(cause: Cause, front: Front) async throws {
        let setup = try await setUp()
        defer { HeldSectionReveals.current = nil }
        let world = setup.world
        open(.hidden, world)
        setup.holds.hold(for: "com.example.a")
        open(.alwaysHidden, world)
        let panel = try panelUp(world, front)
        close(setup, by: cause)
        await panelCloses(panel, setup.holds)
        #expect(world.controller.revealedSection == .hidden, "\(cause), \(front): back after the panel closes")
        #expect(!world.manager.holdOwnsHiddenReveal, "\(cause), \(front): as the person's")
        setup.holds.release(for: "com.example.a")
        #expect(world.controller.revealedSection == .hidden, "\(cause), \(front): the last release leaves it open")
    }

    @Test("Zen held: Zen's end brings the person's Hidden back as theirs, and the last release leaves it open", arguments: Cause.allCases)
    func zenHeldReshowIsThePersons(cause: Cause) async throws {
        let setup = try await setUp()
        defer { HeldSectionReveals.current = nil }
        let world = setup.world
        await personsHiddenHeldBackByZen(setup, cause)
        zenEnds(world)
        #expect(world.controller.revealedSection == .hidden, "\(cause): back at Zen's end")
        #expect(!world.manager.holdOwnsHiddenReveal, "\(cause): as the person's")
        setup.holds.release(for: "com.example.a")
        #expect(world.controller.revealedSection == .hidden, "\(cause): the last release leaves it open")
    }

    // MARK: Controls: the hold's own Hidden

    @Test("Parked: the hold's own Hidden comes back as the hold's, and the last release closes it", arguments: Cause.allCases, Front.allCases)
    func parkedHoldsHiddenStillCloses(cause: Cause, front: Front) async throws {
        let setup = try await setUp()
        defer { HeldSectionReveals.current = nil }
        let world = setup.world
        setup.holds.hold(for: "com.example.a")
        #expect(world.manager.holdOwnsHiddenReveal, "the hold's")
        open(.alwaysHidden, world)
        let panel = try panelUp(world, front)
        close(setup, by: cause)
        await panelCloses(panel, setup.holds)
        #expect(world.controller.revealedSection == .hidden && world.manager.holdOwnsHiddenReveal, "\(cause), \(front): back as the hold's")
        setup.holds.release(for: "com.example.a")
        #expect(world.controller.revealedSection == nil, "\(cause), \(front): the last release closes it")
    }

    @Test(
        "Zen held: a Hidden the hold only owed under Always Hidden comes back as the hold's, and the last release closes it",
        arguments: Cause.allCases
    )
    func zenHeldOwedHiddenStillCloses(cause: Cause) async throws {
        let setup = try await setUp()
        defer { HeldSectionReveals.current = nil }
        let world = setup.world
        // Zen's start hides both sections, so during Zen the holds' Hidden can only be one they owe: the person opens Always
        // Hidden over a closed Hidden, and a hold begins under it.
        await zenStarts(setup, unlocking: [.alwaysHidden])
        open(.alwaysHidden, world)
        #expect(world.controller.revealedSection == .alwaysHidden)
        setup.holds.hold(for: "com.example.a")
        close(setup, by: cause)
        #expect(world.controller.revealedSection == nil, "\(cause): Zen holds the reshow back")
        zenEnds(world)
        #expect(world.controller.revealedSection == .hidden && world.manager.holdOwnsHiddenReveal, "\(cause): back as the hold's")
        setup.holds.release(for: "com.example.a")
        #expect(world.controller.revealedSection == nil, "\(cause): the last release closes it")
    }
}
