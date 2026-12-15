//
//  RevealLockControllerWiringTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 06#1, 06#3: the gate follows the section controller the app installs, its screening revision moves
/// once a turn for commits behind a lock and at once for a switch, a grant or a relock, and the settings process follows
/// the app's revision without ever being granted anything by it.
@MainActor
@Suite("Reveal lock: the live controller and the screening revision", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct RevealLockControllerWiringTests {
    private static let a = "com.example.a:A"
    private static let b = "com.example.b:B"

    /// The app's own setup, as `MenuBarManager.performSetup` does it: the manager made with the inert controller, then the
    /// live one installed.
    private func installLive(in lists: RevealLockListsWorld) -> RebrabSectionController {
        let controller = RebrabSectionController(context: nil, hider: RevealLockListsNoopHider(), defaults: lists.defaults, ownBundleIDs: [])
        lists.appState.menuBarManager.sectionController = controller
        return controller
    }

    private func turns(_ count: Int = 20) async {
        for _ in 0 ..< count {
            await Task.yield()
        }
    }

    @Test("Installing the live controller binds the gate, and commits behind a lock move the revision once, a turn later")
    func installingTheLiveControllerBindsTheGateAndCoalescesCommits() async throws {
        let lists = try RevealLockListsWorld()
        let controller = installLive(in: lists)
        let gate = lists.gate
        let before = gate.screeningRevision

        ExplicitLayoutEdit.perform {
            controller.setSection(.hidden, identifier: Self.a)
            controller.setSection(.visible, identifier: Self.b)
        }
        #expect(gate.isScreened(Self.a), "the live record is read at once")
        #expect(gate.screeningRevision == before, "a commit's bump waits for the next turn")
        await RevealLockFixture.yield { gate.screeningRevision != before }
        await turns()
        #expect(gate.screeningRevision == before + 1, "two commits in one turn move it once")

        _ = ExplicitLayoutEdit.perform { controller.setSection(.visible, identifier: Self.a) }
        await RevealLockFixture.yield { gate.screeningRevision != before + 1 }
        #expect(gate.screeningRevision == before + 2, "a later commit moves it again")
        #expect(!gate.isScreened(Self.a))
    }

    @Test("With no lock on a commit leaves the revision; a switch, a grant and a relock move it at once, taking in a waiting bump")
    func theRevisionIsGatedAndDirectChangesFlushIt() async throws {
        let lists = try RevealLockListsWorld(locking: [])
        let controller = installLive(in: lists)
        let gate = lists.gate
        let start = gate.screeningRevision

        _ = ExplicitLayoutEdit.perform { controller.setSection(.hidden, identifier: Self.a) }
        await turns()
        #expect(gate.screeningRevision == start, "no lock on: nothing a list shows changed")

        gate.setLock(true, .hidden)
        let locked = gate.screeningRevision
        #expect(locked > start, "turning a lock on moves it at once")
        #expect(gate.isScreened(Self.a))

        // A commit's bump is waiting when a relock moves the revision: the relock takes it in.
        _ = ExplicitLayoutEdit.perform { controller.setSection(.visible, identifier: Self.b) }
        gate.relockAndHide(because: "a test")
        let relocked = gate.screeningRevision
        #expect(relocked == locked + 1, "a relock moves it at once")
        await turns()
        #expect(gate.screeningRevision == relocked, "the waiting bump was taken in")

        gate.installSectionGrants(gate.grant(), for: [.hidden])
        #expect(gate.screeningRevision == relocked + 1, "a grant moves it at once")
        #expect(!gate.isScreened(Self.a))
    }

    @Test("The settings process takes the first state as a baseline, relocks on the app's relock, reads again on a revision, and is never granted")
    func settingsLinkStateTakesTheFirstAsBaselineAndNeverGrants() throws {
        let lists = try RevealLockListsWorld()
        let app = lists.gate
        let child = RevealLockFixture.gate(lists.script, lists.clock, lists.defaults, locking: [.hidden])
        let appFeature = RevealLockSettingsLink.app(gate: { app })
        let childFeature = RevealLockSettingsLink.child(gate: { child })
        let send = try #require(appFeature.statuses[RevealLockSettingsLink.state])
        let receive = try #require(childFeature.statuses[RevealLockSettingsLink.state])

        // The baseline: lists read again, nothing granted, nothing relocked.
        let generation = child.securityGeneration
        let settings = child.settingsRevision
        receive(try #require(send()))
        #expect(child.settingsRevision > settings, "the baseline has the lists read again")
        #expect(child.securityGeneration == generation, "a baseline relocks nothing")
        #expect(child.lockedSections == [.hidden], "a state never grants")

        // The child's own preview grant stands through a state whose revision alone moved.
        child.installSectionGrants(child.grant(), for: [.hidden])
        app.noteSettingsChanged()
        let reread = child.settingsRevision
        receive(try #require(send()))
        #expect(child.settingsRevision > reread, "a new revision has the lists read again")
        #expect(child.securityGeneration == generation && child.lockedSections.isEmpty, "and relocks nothing")

        // The app's relock ends it.
        app.relockAndHide(because: "a test")
        receive(try #require(send()))
        #expect(child.securityGeneration > generation, "the app's relock relocks the settings process")
        #expect(child.lockedSections == [.hidden] && child.sectionGrants.isEmpty)

        // A state the child can't read does nothing.
        let after = child.settingsRevision
        receive(Data("not a state".utf8))
        #expect(child.settingsRevision == after)
    }

    @Test("A state whose lock epoch alone moved relocks the settings process")
    func settingsLinkStateRelocksOnAnEpochAlone() throws {
        let lists = try RevealLockListsWorld()
        let child = RevealLockFixture.gate(lists.script, lists.clock, lists.defaults, locking: [.hidden])
        let follower = RevealLockLinkStateFollower()
        var state = RevealLockSettingsLink.LinkState(lists.gate)
        follower.follow(state, gate: child)
        child.installSectionGrants(child.grant(), for: [.hidden])
        let generation = child.securityGeneration

        // Neither the security generation nor the revision moved: only the epoch, as a lock turned on elsewhere moves it.
        state.epoch += 1
        follower.follow(state, gate: child)
        #expect(child.securityGeneration > generation, "the epoch alone relocks")
        #expect(child.lockedSections == [.hidden] && child.sectionGrants.isEmpty)
    }
}
