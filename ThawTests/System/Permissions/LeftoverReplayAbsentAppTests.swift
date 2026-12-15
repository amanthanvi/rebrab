//
//  LeftoverReplayAbsentAppTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
@_spi(Testing) import MenuBarControlCore
import Testing
@testable import Thaw

/// #442: replay treats work as owed (an unconfirmed intent, or a confirmed-on switch the Per-app plan hides) and owed work skips
/// the backoff. For an app the last pass's read did not list that work can't be done, but it stayed owed, so every apply and every
/// watch read started a pass that took the journal lock, loaded the journal and read the list, until the app came back. An app
/// the last read did not list is no longer owed (its entry stays), so it waits under the ordinary backoff; the pass the backoff
/// ends reads the list again, and an app it lists is owed again.
@MainActor
@Suite("Per-app replay and an app missing from the tracked list", .serialized, .scratchDefaults)
struct LeftoverReplayAbsentAppTests {
    private static let container = AccessibilityRegainAndWatchTests.trackedContainer

    /// The tracked list with exactly these apps (bundle ID and switch).
    private func setList(_ rig: ReplayOrderingRig, _ apps: [String: Bool]) throws {
        let pairs = apps.sorted { $0.key < $1.key }.map { bundleID, allowed in
            TrackedApplications.Pair(
                key: .dictionary(["bundle": .dictionary(["_0": .string(bundleID)])]),
                value: .dictionary(["isAllowed": .bool(allowed)])
            )
        }
        try rig.base.write(TrackedApplications(pairs: pairs).plist(), forKey: TrackedApplications.preferenceKey, in: Self.container)
    }

    /// One replay pass, run to its end: the way an apply or a watch read does when it starts one.
    private func runPass(_ mechanism: MenuBarMechanism, keeping: @escaping @MainActor () -> Set<String> = { [] }) async {
        _ = await mechanism.reserveLeftoverReplay(keeping: keeping)?.value
    }

    /// An apply's and a watch read's own reservation, `times` over. Returns whether any of them started a pass.
    private func startsAPass(_ mechanism: MenuBarMechanism, keeping: @escaping @MainActor () -> Set<String> = { [] }, times: Int = 20) -> Bool {
        var started = false
        for _ in 0 ..< times {
            if mechanism.reservePendingLeftoverReplay(keeping: keeping) != nil { started = true }
            mechanism.reserveLeftoverReplayForApply(HidingPlan())
            if mechanism.leftoverReplay.task != nil { started = true }
        }
        return started
    }

    @Test("An unconfirmed intent for an app missing from the list isn't owed: applies and watch reads take the journal lock no more")
    func anUnconfirmedIntentForAnAbsentAppIsNotOwed() async throws {
        let rig = try ReplayOrderingRig(mode: .perApp)
        defer { rig.cleanUp() }
        let mechanism = rig.makeMechanism()
        let lock = mechanism.control.journal.lock
        try mechanism.control.journal.update { $0.beginTrackedWrite(bundleID: rig.bundleA, previous: false, intended: true) }
        try setList(rig, [rig.bundleB: true])
        await runPass(mechanism)
        #expect(mechanism.leftoverReplay.absentFromLastRead == [rig.bundleA], "the pass's read didn't list A")
        #expect(mechanism.pendingLeftoverPerAppReplay, "the intent is kept, so replay stays pending")
        let entry = try #require(mechanism.control.journal.load().tracked[rig.bundleA])
        #expect(entry.unconfirmedWrite != nil, "and so is its entry")

        let before = lock.acquisitionCount
        #expect(!startsAPass(mechanism), "no pass starts ahead of the backoff")
        #expect(lock.acquisitionCount == before, "the journal lock was taken \(lock.acquisitionCount - before) more time(s)")
        #expect(try mechanism.control.journal.load().tracked[rig.bundleA] == entry, "the entry is as it was")
    }

    @Test("A confirmed-on switch the plan hides isn't owed while its app is missing from the list")
    func aPlanReconciliationForAnAbsentAppIsNotOwed() async throws {
        let rig = try ReplayOrderingRig(mode: .perApp)
        defer { rig.cleanUp() }
        let mechanism = rig.makeMechanism()
        let lock = mechanism.control.journal.lock
        try mechanism.control.journal.update {
            $0.beginTrackedWrite(bundleID: rig.bundleA, previous: false, intended: true)
            $0.verifyTrackedValue(bundleID: rig.bundleA, value: true, resolve: false)
        }
        try setList(rig, [rig.bundleB: true])
        let hidden: @MainActor () -> Set<String> = { [rig.bundleA] }
        await runPass(mechanism, keeping: hidden)
        #expect(mechanism.leftoverReplay.absentFromLastRead == [rig.bundleA])
        // Replay stays pending for another reason (an entry the pass keeps), inside its backoff, with nothing changed.
        mechanism.leftoverReplay.pending = true
        mechanism.leftoverReplay.retryNotBefore = .now + .seconds(60)
        mechanism.leftoverReplay.pausedInputs = LeftoverReplayInputs(mode: .perApp, kept: [rig.bundleA])

        let before = lock.acquisitionCount
        #expect(!startsAPass(mechanism, keeping: hidden), "the plan hides A, but A isn't in the list to be switched off")
        #expect(lock.acquisitionCount == before)
    }

    @Test("An app the next pass lists is owed again, and replay runs for it once")
    func anAppThatReturnsIsReplayedOnce() async throws {
        let rig = try ReplayOrderingRig(mode: .perApp)
        defer { rig.cleanUp() }
        let mechanism = rig.makeMechanism()
        let lock = mechanism.control.journal.lock
        try mechanism.control.journal.update { $0.beginTrackedWrite(bundleID: rig.bundleA, previous: false, intended: true) }
        try setList(rig, [rig.bundleB: true])
        await runPass(mechanism)
        #expect(mechanism.leftoverReplay.absentFromLastRead == [rig.bundleA])
        #expect(!startsAPass(mechanism))

        // A is back, and the backoff has ended: the next reservation runs a pass, once.
        try setList(rig, [rig.bundleA: false, rig.bundleB: true])
        mechanism.leftoverReplay.retryNotBefore = .now - .seconds(1)
        let ran = mechanism.reservePendingLeftoverReplay(keeping: { [] })
        #expect(ran != nil, "the backoff ended, so a pass runs")
        _ = await ran?.value
        #expect(mechanism.leftoverReplay.absentFromLastRead.isEmpty, "that pass's read listed A")
        let afterReplay = lock.acquisitionCount

        // A new intent for A, inside a fresh backoff: owed again, so it doesn't wait for the backoff.
        try mechanism.control.journal.update { $0.beginTrackedWrite(bundleID: rig.bundleA, previous: false, intended: true) }
        mechanism.leftoverReplay.pending = true
        mechanism.leftoverReplay.retryNotBefore = .now + .seconds(60)
        mechanism.leftoverReplay.pausedInputs = LeftoverReplayInputs(mode: .perApp, kept: [])
        let again = mechanism.reservePendingLeftoverReplay(keeping: { [] })
        #expect(again != nil, "A is listed, so its intent is owed")
        _ = await again?.value
        #expect(lock.acquisitionCount > afterReplay)
    }
}
