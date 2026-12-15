//
//  AccessibilityReplayReconcileTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarControlCore
import Testing
@testable import Thaw

/// The tracked-switch states on the replay and ordinary paths: a refusal before effect, a plan still owed after a
/// refused re-hide, one app's failure during replay, the Debug write scope, and the show leg's restore value.
@MainActor
@Suite("Per-app replay reconciliation", .serialized, .scratchDefaults)
struct AccessibilityReplayReconcileTests {
    @Test("A first hide refused at the access check leaves a later System Settings change alone")
    func refusedFirstHideLeavesLaterChangeAlone() throws {
        let rig = try ReplayOrderingRig(mode: .perApp)
        defer { rig.cleanUp() }
        let journal = rig.makeMechanism().control.journal
        try journal.update { $0.tracked.removeValue(forKey: rig.bundleA) }
        try rig.setSwitch(true, for: rig.bundleA)
        let preferences = AccessGatedPreferences(base: rig.base, bundleID: rig.bundleA)
        preferences.refuse(at: .accessCheck, blockingReads: true)
        let control = rig.makeMechanism(preferences: preferences).control
        let refused = MenuBarMechanism.perAppPass(hide: [rig.bundleA], leftAlone: [], control: control)
        #expect(refused.accessLapsed && preferences.history.isEmpty)
        #expect(try journal.load().tracked[rig.bundleA] == nil, "nothing was written, so nothing of the hide is Rebrab's")

        // The person switches A off while Rebrab has no access. Access returns and the plan shows A.
        try rig.setSwitch(false, for: rig.bundleA)
        preferences.restoreAccess()
        let shown = MenuBarMechanism.perAppPass(hide: [], leftAlone: [], control: control)
        let replayed = MenuBarMechanism.replayPass(keeping: [], control: control)
        #expect(shown.failures.isEmpty && replayed.failures.isEmpty)
        #expect(try rig.switchValue(rig.bundleA) == false && preferences.history.isEmpty)
    }

    @Test("A refused re-hide of a confirmed-on switch runs again once the grant is usable")
    func refusedRehideRetriesOnceGrantIsUsable() async throws {
        let rig = try ReplayOrderingRig(mode: .perApp, allowStandard: true)
        defer { rig.cleanUp() }
        let preferences = AccessGatedPreferences(base: rig.base, bundleID: rig.bundleA)
        let mechanism = rig.makeMechanism(preferences: preferences, reactivate: { _ in .bookmark(refreshed: true) })
        // An earlier replay restored A on and confirmed it; the plan now hides A.
        try mechanism.control.journal.update {
            $0.beginTrackedWrite(bundleID: rig.bundleA, previous: false, intended: true)
            $0.verifyTrackedValue(bundleID: rig.bundleA, value: true, resolve: false)
        }
        try rig.setSwitch(true, for: rig.bundleA)
        let confirmedOn = try #require(mechanism.control.journal.load().tracked[rig.bundleA])
        #expect(confirmedOn.lastWritten == .bool(true) && confirmedOn.unconfirmedWrite == nil)
        let controller = rig.makeSectionController(mechanism)
        controller.commit(reapply: false) { $0.setSection(.hidden, identifiers: [rig.itemA], drawn: []) }

        preferences.refuse(at: .accessCheck, blockingReads: false)
        let replay = mechanism.reserveLeftoverReplay { [weak controller] in controller?.currentPlan().hiddenApps ?? [] }
        _ = await replay?.value
        #expect(preferences.accessCheckCount == 2 && preferences.history.isEmpty, "the switch-off and its bookmark retry were refused")
        #expect(try mechanism.control.journal.load().tracked[rig.bundleA] == confirmedOn)
        #expect(mechanism.lapsedGrants.contains(.tracked) && mechanism.pendingLeftoverPerAppReplay)

        mechanism.leftoverReplay.retryNotBefore = .now + .seconds(60)
        preferences.restoreAccess()
        await controller.applyNow()
        #expect(preferences.history == [false])
        #expect(try rig.switchValue(rig.bundleA) == false)
        #expect(!mechanism.lapsedGrants.contains(.tracked))
        let entry = try #require(mechanism.control.journal.load().tracked[rig.bundleA])
        #expect(entry.unconfirmedWrite == nil && entry.lastWritten == .bool(false))
    }

    @Test("One app's failure during replay leaves the other apps to replay")
    func appLocalFailureContinuesReplay() throws {
        let rig = try ReplayOrderingRig(mode: .standard)
        defer { rig.cleanUp() }
        let control = rig.makeMechanism().control
        _ = try control.allowance.setAllowed(false, bundleID: rig.bundleB)
        // A second pair for A whose value isn't a dictionary: A reads off, and the codec refuses to set it.
        let key = TrackedApplications.preferenceKey, container = AccessibilityRegainAndWatchTests.trackedContainer
        var switches = try TrackedApplications(plist: rig.base.read(key, in: container))
        switches.pairs.append(.init(key: .dictionary(["bundle": .dictionary(["_0": .string(rig.bundleA)])]), value: .string("malformed")))
        try rig.base.write(switches.plist(), forKey: key, in: container)

        let outcome = MenuBarMechanism.replayPass(keeping: [], control: control)
        #expect(outcome.failures.count == 1 && outcome.failures.first?.hasPrefix(rig.bundleA) == true)
        #expect(try rig.switchValue(rig.bundleB) == true && rig.switchValue(rig.bundleA) == false)
        let journal = try control.journal.load()
        #expect(journal.tracked[rig.bundleB] == nil && journal.tracked[rig.bundleA] != nil)
    }

    @Test("Replay switches off only apps inside the Debug write scope")
    func replayRespectsTestingWriteScope() async throws {
        let rig = try ReplayOrderingRig(mode: .perApp, allowStandard: true)
        defer { rig.cleanUp() }
        let preferences = AccessGatedPreferences(base: rig.base, bundleID: rig.bundleA)
        let mechanism = rig.makeMechanism(preferences: preferences)
        try mechanism.control.journal.update {
            $0.beginTrackedWrite(bundleID: rig.bundleA, previous: false, intended: true)
            $0.verifyTrackedValue(bundleID: rig.bundleA, value: true, resolve: false)
        }
        try rig.setSwitch(true, for: rig.bundleA)
        let controller = rig.makeSectionController(mechanism)
        controller.commit(reapply: false) { $0.setSection(.hidden, identifiers: [rig.itemA], drawn: []) }
        await TestingWriteScope.$locations.withValue([rig.bundleB]) {
            let replay = mechanism.reserveLeftoverReplay { [weak controller] in controller?.currentPlan().hiddenApps ?? [] }
            _ = await replay?.value
        }
        #expect(try rig.switchValue(rig.bundleA) == true && preferences.history.isEmpty)
    }

    @Test("The ordinary show leg puts back a switch that was off before Rebrab's first write")
    func showLegRestoresOriginallyOffSwitch() throws {
        let rig = try ReplayOrderingRig(mode: .perApp)
        defer { rig.cleanUp() }
        let preferences = AccessGatedPreferences(base: rig.base, bundleID: rig.bundleB)
        let control = rig.makeMechanism(preferences: preferences).control
        // B was off; rebrabctl showed it, and a superseded replay put it back off, which kept the entry.
        try rig.setSwitch(false, for: rig.bundleB)
        try control.journal.update {
            $0.beginTrackedWrite(bundleID: rig.bundleB, previous: false, intended: true)
            $0.verifyTrackedValue(bundleID: rig.bundleB, value: true, resolve: false)
            $0.beginTrackedWrite(bundleID: rig.bundleB, previous: true, intended: false)
            $0.verifyTrackedValue(bundleID: rig.bundleB, value: false, resolve: false)
        }
        #expect(try control.journal.load().tracked[rig.bundleB]?.isAtOriginal == true)
        let outcome = MenuBarMechanism.perAppPass(hide: [rig.bundleA], leftAlone: [], control: control)
        #expect(outcome.failures.isEmpty && preferences.history.isEmpty)
        #expect(try rig.switchValue(rig.bundleB) == false)
        #expect(try control.journal.load().tracked[rig.bundleB] == nil)
    }
}
