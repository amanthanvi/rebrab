//
//  TestingScopeJournalEntryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
@_spi(Testing) import MenuBarControlCore
import Testing
@testable import Thaw

/// Two hidden apps, one inside a Debug write scope (the fixture) and one outside it (the real app's own hide): the journal every
/// build shares holds both, so a scoped copy's passes must switch the first back on and leave the second's switch and entry as they are.
@MainActor
final class TestingScopeRig {
    let rig: ReplayOrderingRig
    var inside: String { rig.bundleA }
    var outside: String { rig.bundleB }
    var scope: Set<String> { [inside] }

    init(mode: HidingBackendMode = .perApp) throws {
        rig = try ReplayOrderingRig(mode: mode)
        // The rig hid A (journaled); B is the other app, hidden the same way.
        let control = rig.makeMechanism().control
        _ = try control.allowance.setAllowed(false, bundleID: outside)
    }

    func cleanUp() { rig.cleanUp() }

    func isAllowed(_ bundleID: String) throws -> Bool? {
        let plist = try #require(rig.base.externalRead(TrackedApplications.preferenceKey, in: AccessibilityRegainAndWatchTests.trackedContainer))
        return try TrackedApplications(plist: plist).isAllowed(bundleID: bundleID)
    }

    func entry(_ mechanism: MenuBarMechanism, _ bundleID: String) throws -> JournalEntry? {
        try mechanism.control.journal.load().tracked[bundleID]
    }

    /// The tracked list with exactly these switches.
    func setList(_ apps: [String: Bool]) throws {
        let pairs = apps.sorted { $0.key < $1.key }.map { bundleID, allowed in
            TrackedApplications.Pair(
                key: .dictionary(["bundle": .dictionary(["_0": .string(bundleID)])]),
                value: .dictionary(["isAllowed": .bool(allowed)])
            )
        }
        try rig.base.write(TrackedApplications(pairs: pairs).plist(), forKey: TrackedApplications.preferenceKey, in: AccessibilityRegainAndWatchTests.trackedContainer)
    }
}

@MainActor
@Suite("A Debug write scope leaves a journaled app outside it alone", .serialized, .scratchDefaults)
struct TestingScopeJournalEntryTests {
    @Test("The replay pass switches a scoped app back on and leaves an unscoped one's switch and entry")
    func replayPassSkipsUnscopedEntries() throws {
        let fixture = try TestingScopeRig()
        defer { fixture.cleanUp() }
        let mechanism = fixture.rig.makeMechanism()
        let before = try #require(try fixture.entry(mechanism, fixture.outside))

        let outcome = MenuBarMechanism.replayPass(
            keeping: [], control: mechanism.control, ownerScope: TestingOwnerScope(allowedBundleIDs: fixture.scope)
        )

        #expect(outcome.failures.isEmpty)
        #expect(try fixture.isAllowed(fixture.inside) == true, "the fixture's hide is undone")
        #expect(try fixture.entry(mechanism, fixture.inside) == nil)
        #expect(try fixture.isAllowed(fixture.outside) == false, "the other app stays hidden")
        #expect(try fixture.entry(mechanism, fixture.outside) == before, "and its entry is as it was")
    }

    @Test("Without a scope the same pass restores both: the scope is what leaves the second alone")
    func replayPassWithoutScopeRestoresBoth() throws {
        let fixture = try TestingScopeRig()
        defer { fixture.cleanUp() }
        let mechanism = fixture.rig.makeMechanism()

        _ = MenuBarMechanism.replayPass(keeping: [], control: mechanism.control)

        #expect(try fixture.isAllowed(fixture.inside) == true)
        #expect(try fixture.isAllowed(fixture.outside) == true)
        #expect(try fixture.entry(mechanism, fixture.outside) == nil)
    }

    @Test("A Per-app pass's show leg puts back only the scoped app")
    func perAppPassShowLegIsScoped() throws {
        let fixture = try TestingScopeRig()
        defer { fixture.cleanUp() }
        let mechanism = fixture.rig.makeMechanism()
        let before = try #require(try fixture.entry(mechanism, fixture.outside))

        _ = MenuBarMechanism.perAppPass(
            hide: [], leftAlone: [], control: mechanism.control, ownerScope: TestingOwnerScope(allowedBundleIDs: fixture.scope)
        )

        #expect(try fixture.isAllowed(fixture.inside) == true)
        #expect(try fixture.isAllowed(fixture.outside) == false)
        #expect(try fixture.entry(mechanism, fixture.outside) == before)
    }

    @Test("A Per-app pass retires a scoped app's externally changed entry and keeps an unscoped one's")
    func perAppPassRetireIsScoped() throws {
        let fixture = try TestingScopeRig()
        defer { fixture.cleanUp() }
        let mechanism = fixture.rig.makeMechanism()
        let before = try #require(try fixture.entry(mechanism, fixture.outside))
        // Both switches were turned back on in System Settings: not Rebrab's value any more.
        try fixture.setList([fixture.inside: true, fixture.outside: true])

        let outcome = MenuBarMechanism.perAppPass(
            hide: [], leftAlone: [], control: mechanism.control, ownerScope: TestingOwnerScope(allowedBundleIDs: fixture.scope)
        )

        #expect(outcome.leftAlone == [fixture.inside], "only the scoped app's opt-out is recorded")
        #expect(try fixture.entry(mechanism, fixture.inside) == nil, "its entry is retired")
        #expect(try fixture.entry(mechanism, fixture.outside) == before, "the other's stays, untouched")
    }

    @Test("A Per-app pass that hides the scoped app still does, and never reads the unscoped one into its own hides")
    func perAppPassHidesInScope() throws {
        let fixture = try TestingScopeRig()
        defer { fixture.cleanUp() }
        let mechanism = fixture.rig.makeMechanism()
        // The fixture isn't hidden yet (its earlier hide was undone), so this pass hides it afresh; the other stays as it was.
        try mechanism.control.journal.update { $0.removeTracked(keys: [fixture.inside]) }
        try fixture.setList([fixture.inside: true, fixture.outside: false])

        let outcome = MenuBarMechanism.perAppPass(
            hide: [fixture.inside], leftAlone: [], control: mechanism.control, ownerScope: TestingOwnerScope(allowedBundleIDs: fixture.scope)
        )

        #expect(outcome.failures.isEmpty)
        #expect(try fixture.isAllowed(fixture.inside) == false, "the scoped app is hidden")
        #expect(try fixture.isAllowed(fixture.outside) == false)
        #expect(try fixture.entry(mechanism, fixture.outside) != nil)
    }

    @Test("The mechanism's replay, run under a scope, restores the fixture and leaves the real app's hide", arguments: [HidingBackendMode.perApp, .standard])
    func mechanismReplayUnderAScope(mode: HidingBackendMode) async throws {
        let fixture = try TestingScopeRig(mode: mode)
        defer { fixture.cleanUp() }
        let mechanism = fixture.rig.makeMechanism()
        let before = try #require(try fixture.entry(mechanism, fixture.outside))

        await TestingWriteScope.$locations.withValue(fixture.scope) {
            _ = await mechanism.reserveLeftoverReplay(keeping: { [] })?.value
        }

        #expect(try fixture.isAllowed(fixture.inside) == true)
        #expect(try fixture.isAllowed(fixture.outside) == false)
        #expect(try fixture.entry(mechanism, fixture.outside) == before)
    }

    @Test("The mechanism's Per-app apply, run under a scope, restores the fixture and leaves the real app's hide")
    func mechanismPerAppApplyUnderAScope() async throws {
        let fixture = try TestingScopeRig()
        defer { fixture.cleanUp() }
        let mechanism = fixture.rig.makeMechanism()
        let before = try #require(try fixture.entry(mechanism, fixture.outside))

        await TestingWriteScope.$locations.withValue(fixture.scope) { await mechanism.applyPerApp(hide: []) }

        #expect(try fixture.isAllowed(fixture.inside) == true)
        #expect(try fixture.isAllowed(fixture.outside) == false)
        #expect(try fixture.entry(mechanism, fixture.outside) == before)
    }

    @Test("Unscoped, the mechanism's replay restores both")
    func mechanismReplayWithoutAScope() async throws {
        let fixture = try TestingScopeRig()
        defer { fixture.cleanUp() }
        let mechanism = fixture.rig.makeMechanism()

        _ = await mechanism.reserveLeftoverReplay(keeping: { [] })?.value

        #expect(try fixture.isAllowed(fixture.inside) == true)
        #expect(try fixture.isAllowed(fixture.outside) == true)
    }

    @Test("An unscoped app's unconfirmed intent isn't owed under a scope: no pass starts for it, and its intent is kept")
    func unscopedIntentIsNotOwed() async throws {
        let fixture = try TestingScopeRig()
        defer { fixture.cleanUp() }
        let mechanism = fixture.rig.makeMechanism()
        // The fixture's intent can't be done (its app isn't in the list), so replay stays pending for it, in the backoff; the
        // real app's intent could be, if it were this copy's.
        try mechanism.control.journal.update {
            $0.removeTracked(keys: [fixture.inside, fixture.outside])
            $0.beginTrackedWrite(bundleID: fixture.inside, previous: false, intended: true)
            $0.beginTrackedWrite(bundleID: fixture.outside, previous: false, intended: true)
        }
        try fixture.setList([fixture.outside: false])

        await TestingWriteScope.$locations.withValue(fixture.scope) {
            _ = await mechanism.reserveLeftoverReplay(keeping: { [] })?.value
            #expect(mechanism.pendingLeftoverPerAppReplay, "the fixture's intent keeps replay pending")
            // A reserved pass is a task, which doesn't run before this synchronous loop ends: what shows a reservation is the
            // task it returns and holds, not the lock it would take later.
            for _ in 0 ..< 10 {
                #expect(mechanism.reservePendingLeftoverReplay(keeping: { [] }) == nil, "no pass starts for the real app's intent")
                mechanism.reserveLeftoverReplayForApply(HidingPlan())
                #expect(mechanism.leftoverReplay.task == nil, "none was reserved on the apply's behalf either")
            }
        }
        #expect(try fixture.entry(mechanism, fixture.outside)?.unconfirmedWrite != nil, "its intent is kept")
    }

    @Test("Replay stays pending for an unscoped app only when nothing scopes the run: here it doesn't, so the pass ends clean")
    func unscopedIntentLeavesNothingPending() async throws {
        let fixture = try TestingScopeRig()
        defer { fixture.cleanUp() }
        let mechanism = fixture.rig.makeMechanism()
        try mechanism.control.journal.update {
            $0.removeTracked(keys: [fixture.inside, fixture.outside])
            $0.beginTrackedWrite(bundleID: fixture.outside, previous: false, intended: true)
        }

        await TestingWriteScope.$locations.withValue(fixture.scope) {
            _ = await mechanism.reserveLeftoverReplay(keeping: { [] })?.value
            #expect(!mechanism.pendingLeftoverPerAppReplay, "nothing in scope is owed")
        }
        #expect(try fixture.entry(mechanism, fixture.outside)?.unconfirmedWrite != nil)

        // The same journal with no scope: the pass resolves the intent.
        _ = await mechanism.reserveLeftoverReplay(keeping: { [] })?.value
        #expect(try fixture.entry(mechanism, fixture.outside) == nil)
    }
}
