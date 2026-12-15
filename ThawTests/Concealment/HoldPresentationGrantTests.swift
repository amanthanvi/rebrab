//
//  HoldPresentationGrantTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 06#8 with #416: a module hold reveals Hidden as an automatic reveal through the reveal lock, so a
/// Layout or preview host's own Unlock never lets it show a locked section, even when the hold begins inside that host's
/// edit scope. The hold runs its real reveal (`HeldSectionReveals.make(for:)`'s own `show`) on a recording controller;
/// nothing is drawn.
@MainActor
@Suite("A hold never reaches a Layout host's own Unlock", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct HoldPresentationGrantTests {
    @Test("A hold, and its reveal again, show nothing of a Hidden unlocked for one host alone; with a real grant they do")
    func holdIgnoresAHostsOwnUnlock() async throws {
        let world = HeldHiddenWorld()
        let clock = RevealLockClock()
        let gate = RevealLockFixture.gate(RevealLockScript(), clock, try RevealLockFixture.defaults(), locking: [.hidden])
        world.manager.revealGate = gate
        let host = UUID()
        gate.presentationOpened(host)
        await gate.unlockForPresentation([.hidden], presentationID: host) {
            RevealGate.UnlockConfirmation(granted: true, deadline: clock.start + clock.elapsed + .seconds(60), lockEpoch: gate.settings.epoch)
        }
        #expect(!gate.isLocked(.hidden, for: host), "the host sees Hidden unlocked")

        let holds = HeldSectionReveals.make(for: world.manager)
        RevealLockPresentationScope.$activeID.withValue(host) {
            #expect(!gate.admits(revealing: .hidden, origin: .automatic) { /* Not run. */ }, "an automatic reveal is refused in the host's scope")
            holds.hold(for: "com.example.a")
            #expect(HeldSectionReveals.revealAgainIfHeld(.hidden, holds: holds))
        }
        #expect(world.controller.shownSections.isEmpty, "neither the hold nor its reveal again shows the locked section")
        holds.release(for: "com.example.a")

        // The same hold with Hidden unlocked for real shows it, so the check above can see a hold's reveal.
        #expect(await gate.unlock([.hidden]))
        let open = HeldSectionReveals.make(for: world.manager)
        open.hold(for: "com.example.b")
        #expect(world.controller.shownSections.contains(.hidden))
        open.release(for: "com.example.b")
    }
}
