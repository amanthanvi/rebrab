//
//  HeldHiddenAfterAlwaysHiddenTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// #482: the automatic rehide that closes an inline Always Hidden closes the held Hidden shown with it, so the hold
/// shows Hidden again, as an automatic reveal the reveal lock may refuse. A Hidden the person closed by hand before
/// Always Hidden opened stays closed, and a by-hand close of Always Hidden stands. Stubs only: no window, no focus.
@MainActor
@Suite("A held Hidden after the rehide closes Always Hidden (#482)", .serialized, .scratchDefaults)
struct HeldHiddenAfterAlwaysHiddenTests {
    /// A world whose bar follows the controller's shows and closes, with Always Hidden turned on.
    private func world() -> HeldHiddenWorld {
        let world = HeldHiddenWorld()
        world.appState.settings.layout.enableAlwaysHiddenSection = true
        world.controller.onShow = { [unowned world] in world.publish($0) }
        world.controller.onHideRevealedSections = { [unowned world] in world.publish(nil) }
        return world
    }

    /// The person opens Always Hidden on the bar, which shows Hidden with it.
    private func openAlwaysHidden(_ world: HeldHiddenWorld) {
        world.manager.section(withName: .alwaysHidden)?.show(forcingInline: true, origin: .request)
    }

    /// The automatic rehide, through the live rehide controller's own closures.
    private func rehide(_ world: HeldHiddenWorld, _ pass: String) {
        let environment = RehideController.Environment.live(appState: world.appState)
        if pass == "every section" {
            environment.hideEverySection()
        } else {
            environment.hideSection(.alwaysHidden)
        }
    }

    @Test("The rehide that closes an inline Always Hidden brings the held Hidden back, once", arguments: ["every section", "Always Hidden"])
    func rehideBringsTheHeldHiddenBack(pass: String) {
        let world = world()
        world.holds.makeCurrent()
        defer { HeldSectionReveals.current = nil }
        world.holds.hold(for: "com.example.a")
        #expect(world.holdShows == 1)
        openAlwaysHidden(world)
        #expect(world.controller.revealedSection == .alwaysHidden)
        rehide(world, pass)
        #expect(world.holdShows == 2 && world.controller.revealedSection == .hidden, "Always Hidden closed; the hold shows Hidden again")
        // The next rehide finds Always Hidden closed: nothing to close, nothing to show again.
        let closes = world.closes
        rehide(world, pass)
        #expect(world.holdShows == 2 && world.closes == closes && world.controller.revealedSection == .hidden)
    }

    @Test("A hold made while Always Hidden is open keeps Hidden after the rehide closes Always Hidden")
    func holdMadeUnderAlwaysHidden() {
        let world = world()
        world.holds.makeCurrent()
        defer { HeldSectionReveals.current = nil }
        openAlwaysHidden(world)
        world.holds.hold(for: "com.example.a")
        #expect(world.holdShows == 0, "Hidden shows already, with Always Hidden")
        rehide(world, "every section")
        #expect(world.holdShows == 1 && world.controller.revealedSection == .hidden)
    }

    @Test("A held Hidden the person closed by hand stays closed after Always Hidden opens and the rehide closes it")
    func handClosedHiddenStaysClosed() {
        let world = world()
        world.holds.makeCurrent()
        defer { HeldSectionReveals.current = nil }
        world.holds.hold(for: "com.example.a")
        world.manager.section(withName: .hidden)?.hideByHand()
        #expect(world.controller.revealedSection == nil)
        openAlwaysHidden(world)
        rehide(world, "every section")
        #expect(world.holdShows == 1 && world.controller.revealedSection == nil, "the person's close stands")
        #expect(world.holds.isHeld)
    }

    @Test("A by-hand close of Always Hidden stands, and a later rehide brings nothing back")
    func handCloseOfAlwaysHiddenStands() {
        let world = world()
        world.holds.makeCurrent()
        defer { HeldSectionReveals.current = nil }
        world.holds.hold(for: "com.example.a")
        openAlwaysHidden(world)
        world.manager.section(withName: .alwaysHidden)?.hideByHand()
        #expect(world.holdShows == 1 && world.controller.revealedSection == nil)
        rehide(world, "every section")
        #expect(world.holdShows == 1 && world.controller.revealedSection == nil)
    }

    @Test("A held Hidden only owed when Always Hidden came back at Zen's end comes back after the rehide closes it (R484 S1)")
    func zenEndRestoresThenRehide() throws {
        let world = world()
        // Any Rebrab Bar Zen's restore might choose stays off the screen (B-W).
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        world.holds.makeCurrent()
        defer { HeldSectionReveals.current = nil }
        world.holds.hold(for: "com.example.a")
        openAlwaysHidden(world)
        world.manager.activateZenMode()
        #expect(world.controller.revealedSection == nil, "Zen hid both")
        // Zen's end shows the inline Always Hidden before the hold's return.
        world.manager.deactivateZenMode(dragging: false)
        #expect(world.controller.revealedSection == .alwaysHidden)
        rehide(world, "every section")
        #expect(world.holdShows == 2 && world.controller.revealedSection == .hidden)
    }

    @Test("A hold waiting behind a panel that Always Hidden closes on opening comes back after the rehide closes it (R484 S1)")
    func parkedHoldThenAlwaysHiddenThenRehide() async throws {
        let world = world()
        let panel = try OffScreenBar.install(in: world.appState)
        defer { OffScreenBar.remove(panel) }
        let screen = try #require(NSScreen.main)
        #expect(panel.show(section: .hidden, on: screen))
        world.holds.makeCurrent()
        defer { HeldSectionReveals.current = nil }
        world.holds.hold(for: "com.example.a")
        #expect(world.holdShows == 0 && world.holds.waitsBehindPanel)
        openAlwaysHidden(world)
        #expect(!panel.isVisible && world.controller.revealedSection == .alwaysHidden)
        // The panel's close reconciles the waiting hold on the next turn.
        try await Task.sleep(for: .milliseconds(100))
        #expect(!world.holds.waitsBehindPanel)
        rehide(world, "every section")
        #expect(world.holdShows == 1 && world.controller.revealedSection == .hidden)
    }

    @Test("Another hold made under Always Hidden after a close by hand keeps Hidden through the rehide (R484 N1)")
    func secondHoldUnderAlwaysHidden() {
        let world = world()
        world.holds.makeCurrent()
        defer { HeldSectionReveals.current = nil }
        world.holds.hold(for: "com.example.a")
        world.manager.section(withName: .hidden)?.hideByHand()
        openAlwaysHidden(world)
        world.holds.hold(for: "com.example.b")
        rehide(world, "every section")
        #expect(world.holdShows == 2 && world.controller.revealedSection == .hidden)
    }

    @Test("The control for the lock: with only Always Hidden locked, the real path shows Hidden again (R484 N2)")
    func realPathShowsHiddenAgain() async throws {
        let world = world()
        let script = RevealLockScript()
        let defaults = try RevealLockFixture.defaults()
        world.manager.revealGate = RevealLockFixture.gate(script, RevealLockClock(), defaults, locking: [.alwaysHidden])
        #expect(await world.manager.revealGate.unlock([.alwaysHidden]))
        let holds = HeldSectionReveals.make(for: world.manager)
        holds.makeCurrent()
        defer { HeldSectionReveals.current = nil }
        holds.hold(for: "com.example.a")
        openAlwaysHidden(world)
        rehide(world, "every section")
        #expect(world.manager.revealGate.isLocked(.alwaysHidden), "Always Hidden's grant ends")
        #expect(world.controller.shownSections.filter { $0 == .hidden }.count == 2, "shown again through the real path")
        #expect(world.controller.revealedSection == .hidden)
    }

    @Test("The reveal lock still wins: Hidden locked again by the close stays dark, and nothing asks")
    func revealLockStillWins() async throws {
        let world = world()
        let script = RevealLockScript()
        let defaults = try RevealLockFixture.defaults()
        world.manager.revealGate = RevealLockFixture.gate(script, RevealLockClock(), defaults, locking: [.hidden, .alwaysHidden])
        #expect(await world.manager.revealGate.unlock([.hidden, .alwaysHidden]))
        let asked = script.asked
        // The holds' real show, through the reveal lock.
        let holds = HeldSectionReveals.make(for: world.manager)
        holds.makeCurrent()
        defer {
            HeldSectionReveals.current = nil
            script.abort()
        }
        holds.hold(for: "com.example.a")
        #expect(world.controller.revealedSection == .hidden)
        openAlwaysHidden(world)
        #expect(world.controller.revealedSection == .alwaysHidden)
        script.holdsDialog = true
        rehide(world, "every section")
        #expect(world.manager.revealGate.isLocked(.hidden), "the close locks again")
        #expect(world.controller.shownSections.filter { $0 == .hidden }.count == 1, "the automatic reveal is refused")
        // A refused reveal starts its prompt in a Task: let the main actor run it before checking (R490 S1).
        let prompted = await script.waitForHeldPrompt(1, timeout: .milliseconds(300))
        #expect(world.controller.revealedSection == nil && !prompted && script.asked == asked)
        #expect(holds.isHeld)
    }
}
