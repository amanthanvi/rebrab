//
//  AccessibilityReplayWriteAheadTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarControlCore
import os
import Testing
@testable import Thaw

@MainActor
@Suite("Per-app replay write-ahead record", .serialized, .scratchDefaults)
struct AccessibilityReplayWriteAheadTests {
    @Test("An empty read is reported and leaves each tracked entry intact")
    func emptyTrackedReadPreservesEveryEntry() throws {
        let rig = try ReplayOrderingRig(mode: .standard)
        defer { rig.cleanUp() }
        let original = rig.makeMechanism().control
        _ = try original.allowance.setAllowed(false, bundleID: rig.bundleB)
        let journal = try original.journal.load()
        #expect(journal.tracked.count == 2)

        let preferences = InMemoryPreferences([:])
        let control = rig.makeMechanism(preferences: preferences).control
        let outcome = MenuBarMechanism.replayPass(keeping: [], control: control)
        #expect(outcome.failures == [WriteError.implausibleTrackedList.description])
        #expect(preferences.writeCount == 0)
        #expect(try control.journal.load() == journal)
    }

    @Test("A missing app in a nonempty read keeps its journal entry")
    func missingTrackedAppRetainsItsEntry() throws {
        let rig = try ReplayOrderingRig(mode: .standard)
        defer { rig.cleanUp() }
        let original = rig.makeMechanism().control
        let journal = try original.journal.load()
        let key = TrackedApplications.preferenceKey
        let container = AccessibilityRegainAndWatchTests.trackedContainer
        var current = try TrackedApplications(plist: rig.base.read(key, in: container))
        current.pairs.removeAll { $0.bundleID == rig.bundleA }
        let preferences = InMemoryPreferences([container: [key: try current.plist()]])
        let control = rig.makeMechanism(preferences: preferences).control
        let outcome = MenuBarMechanism.replayPass(keeping: [], control: control)
        #expect(outcome.failures.isEmpty)
        #expect(preferences.writeCount == 0)
        #expect(try control.journal.load() == journal)
    }

    @Test("Replay preserves a System Settings opt-out through the next apply", arguments: HidingBackendMode.allCases)
    func replayRetiresExternalSwitchAndHonorsOptOut(mode: HidingBackendMode) async throws {
        let rig = try ReplayOrderingRig(mode: mode, allowStandard: true)
        defer { rig.cleanUp() }
        let mechanism = rig.makeMechanism()
        let controller = rig.makeSectionController(mechanism)
        controller.commit(reapply: false) { $0.setSection(.hidden, identifiers: [rig.itemA], drawn: []) }
        try rig.setSwitch(true, for: rig.bundleA)

        let replay = mechanism.reserveLeftoverReplay { [weak controller] in controller?.currentPlan().hiddenApps ?? [] }
        _ = await replay?.value
        #expect(mechanism.perAppLeftAlone == [rig.bundleA])
        #expect(mechanism.perAppChangedExternally == [rig.bundleA])
        #expect(try mechanism.control.journal.load().tracked[rig.bundleA] == nil)

        await controller.applyNow()
        #expect(try rig.switchValue(rig.bundleA) == true)
    }

    @Test("Ordinary Per-app cleanup independently retires a confirmed external change")
    func perAppRetiresConfirmedExternalSwitch() throws {
        let rig = try ReplayOrderingRig(mode: .perApp)
        defer { rig.cleanUp() }
        let control = rig.makeMechanism().control
        try rig.setSwitch(true, for: rig.bundleA)
        let outcome = MenuBarMechanism.perAppPass(hide: [], leftAlone: [rig.bundleA], control: control)
        #expect(outcome.leftAlone == [rig.bundleA])
        #expect(try control.journal.load().tracked[rig.bundleA] == nil)
        #expect(try rig.switchValue(rig.bundleA) == true)
    }

    @Test("The store classifies an external switch even when the requested value already matches")
    func noOpStoreReadRetiresExternalValue() throws {
        let rig = try ReplayOrderingRig(mode: .standard)
        defer { rig.cleanUp() }
        try rig.setSwitch(true, for: rig.bundleA)
        let base = rig.base, bundleID = rig.bundleA
        let key = TrackedApplications.preferenceKey, container = AccessibilityRegainAndWatchTests.trackedContainer
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let preferences = ReplayWritePreferences(base: base, bundleID: bundleID, onRead: {
            let isStoreRead = reads.withLock {
                $0 += 1
                return $0 == 2
            }
            guard isStoreRead else { return }
            var switches = try TrackedApplications(plist: base.read(key, in: container))
            try switches.setAllowed(false, bundleID: bundleID)
            try base.write(switches.plist(), forKey: key, in: container)
        })
        let control = rig.makeMechanism(preferences: preferences).control
        try control.journal.update {
            $0.beginTrackedWrite(bundleID: bundleID, previous: false, intended: true)
            $0.verifyTrackedValue(bundleID: bundleID, value: true, resolve: false)
        }
        let protected = MenuBarMechanism.replayPass(keeping: [bundleID], applyProtectedPlan: true, control: control)
        #expect(protected.leftAlone == [bundleID])
        #expect(try control.journal.load().tracked[bundleID] == nil)

        _ = MenuBarMechanism.replayPass(keeping: [], control: control)
        #expect(try rig.switchValue(bundleID) == false)
        #expect(preferences.history.isEmpty)
    }

    @Test("A System Settings switch after an obsolete restore belongs to the person who changed it")
    func laterSystemSettingsChangeSurvives() throws {
        let rig = try ReplayOrderingRig(mode: .standard)
        defer { rig.cleanUp() }
        let current = OSAllocatedUnfairLock(initialState: true)
        let preferences = ReplayWritePreferences(base: rig.base, bundleID: rig.bundleA, didWrite: { allowed in
            if allowed { current.withLock { $0 = false } }
        })
        let control = rig.makeMechanism(preferences: preferences).control
        let obsolete = MenuBarMechanism.replayPass(keeping: [], control: control, planIsCurrent: { current.withLock { $0 } })
        #expect(obsolete.replayPlanChanged)
        let entry = try #require(control.journal.load().tracked[rig.bundleA])
        #expect(entry.unconfirmedWrite == nil && entry.lastWritten == .bool(true))

        try rig.setSwitch(false, for: rig.bundleA)
        let retry = MenuBarMechanism.replayPass(keeping: [], control: control)
        #expect(retry.leftAlone == [rig.bundleA])
        #expect(try rig.switchValue(rig.bundleA) == false)
        #expect(try control.journal.load().tracked[rig.bundleA] == nil)
    }

    @Test("A failed confirmation leaves a durable intent for a later pass")
    func unwritableJournalKeepsIntentForRetry() throws {
        let rig = try ReplayOrderingRig(mode: .perApp)
        let directory = rig.directory
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            rig.cleanUp()
        }
        let preferences = ReplayWritePreferences(base: rig.base, bundleID: rig.bundleA, didWrite: { allowed in
            if allowed { try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path) }
        })
        let control = rig.makeMechanism(preferences: preferences).control
        let failed = MenuBarMechanism.replayPass(keeping: [], control: control)
        #expect(!failed.failures.isEmpty && preferences.history == [true])
        #expect(control.journal.peek()?.tracked[rig.bundleA]?.unconfirmedWrite?.written == .bool(true))

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        _ = MenuBarMechanism.replayPass(keeping: [rig.bundleA], applyProtectedPlan: true, control: control)
        #expect(preferences.history == [true, false])
        #expect(try control.journal.load().tracked[rig.bundleA]?.unconfirmedWrite == nil)
    }

    @Test("The first write requires a durable intent")
    func unwritableJournalRefusesFirstWrite() throws {
        let rig = try ReplayOrderingRig(mode: .standard)
        let directory = rig.directory
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            rig.cleanUp()
        }
        let control = rig.makeMechanism().control
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        let outcome = MenuBarMechanism.replayPass(keeping: [], control: control)
        #expect(!outcome.failures.isEmpty)
        #expect(try rig.switchValue(rig.bundleA) == false)
        #expect(try control.journal.load().tracked[rig.bundleA]?.unconfirmedWrite == nil)
    }

    @Test("Recovery accepts both values when a process stops before confirming its write", arguments: [false, true])
    func interruptedWriteReconcilesEitherValue(current: Bool) throws {
        let rig = try ReplayOrderingRig(mode: .standard)
        defer { rig.cleanUp() }
        let control = rig.makeMechanism().control
        let original = try #require(control.journal.load().tracked[rig.bundleA])
        try control.journal.update { $0.beginTrackedWrite(bundleID: rig.bundleA, previous: false, intended: true) }
        try rig.setSwitch(current, for: rig.bundleA)

        _ = MenuBarMechanism.replayPass(keeping: [rig.bundleA], applyProtectedPlan: true, control: control)
        #expect(try rig.switchValue(rig.bundleA) == false)
        let repaired = try #require(control.journal.load().tracked[rig.bundleA])
        #expect(repaired.original == original.original && repaired.lastWritten == .bool(false) && repaired.unconfirmedWrite == nil)
    }

    @Test("A write that fails read-back keeps its journal entry")
    func failedReadBackKeepsEntry() throws {
        let rig = try ReplayOrderingRig(mode: .standard)
        defer { rig.cleanUp() }
        let preferences = ReplayWritePreferences(base: rig.base, bundleID: rig.bundleA, acceptsWrite: { _ in false })
        let control = rig.makeMechanism(preferences: preferences).control
        let result = MenuBarMechanism.replayPass(keeping: [], control: control)
        #expect(!result.failures.isEmpty)
        #expect(try rig.switchValue(rig.bundleA) == false)
        let intent = try #require(control.journal.load().tracked[rig.bundleA]?.unconfirmedWrite)
        #expect(intent.previous == .bool(false) && intent.written == .bool(true))
    }

    @Test("A plan change during read-back keeps the confirmed value")
    func revisionDuringReadBackKeepsConfirmedValue() throws {
        let rig = try ReplayOrderingRig(mode: .standard)
        defer { rig.cleanUp() }
        let wrote = OSAllocatedUnfairLock(initialState: false)
        let current = OSAllocatedUnfairLock(initialState: true)
        let preferences = ReplayWritePreferences(base: rig.base, bundleID: rig.bundleA, onRead: {
            if wrote.withLock({ $0 }) { current.withLock { $0 = false } }
        }, didWrite: { allowed in
            wrote.withLock { $0 = allowed }
        })
        let control = rig.makeMechanism(preferences: preferences).control
        let outcome = MenuBarMechanism.replayPass(keeping: [], control: control, planIsCurrent: { current.withLock { $0 } })
        #expect(outcome.replayPlanChanged && preferences.history == [true])
        let confirmed = try #require(control.journal.load().tracked[rig.bundleA])
        #expect(confirmed.lastWritten == .bool(true) && confirmed.unconfirmedWrite == nil)
    }

    @Test("The next trusted Per-app apply verifies and repairs an interrupted write")
    func unconfirmedSwitchBypassesBackoff() async throws {
        let rig = try ReplayOrderingRig(mode: .perApp, allowStandard: true)
        defer { rig.cleanUp() }
        let preferences = HeldReplayWrite(base: rig.base, bundleID: rig.bundleA)
        preferences.refuseReadAfterSwitchOn.withLock { $0 = true }
        defer { preferences.release() }
        let mechanism = rig.makeMechanism(preferences: preferences)
        let controller = rig.makeSectionController(mechanism)
        let replay = mechanism.reserveLeftoverReplay { [weak controller] in controller?.currentPlan().hiddenApps ?? [] }
        try #require(await settingsLinkWait(timeout: .seconds(3)) { preferences.isHolding })
        controller.commit(reapply: false) { $0.setSection(.hidden, identifiers: [rig.itemA], drawn: []) }
        preferences.release()
        _ = await replay?.value
        #expect(preferences.history == [true])
        #expect(mechanism.pendingLeftoverPerAppReplay && mechanism.lapsedGrants.contains(.tracked))
        #expect(mechanism.leftoverReplay.failure == MenuBarMechanism.trackedGrantMissing)

        mechanism.leftoverReplay.retryNotBefore = .now + .seconds(60)
        preferences.refuseReadAfterSwitchOn.withLock { $0 = false }
        preferences.holdNextSwitchOff()
        var applyFinished = false
        let apply = Task { @MainActor in
            await controller.applyNow()
            applyFinished = true
        }
        #expect(await settingsLinkWait(timeout: .seconds(3)) { preferences.isHoldingSwitchOff || applyFinished })
        #expect(preferences.isHoldingSwitchOff && !applyFinished)
        preferences.release()
        await apply.value
        #expect(preferences.history == [true, false])
        #expect(!mechanism.lapsedGrants.contains(.tracked))
        let entry = try #require(mechanism.control.journal.load().tracked[rig.bundleA])
        #expect(entry.unconfirmedWrite == nil && entry.lastWritten == .bool(false))
    }

    enum BookmarkRefusal: CaseIterable, Sendable {
        /// The adapter's access check refuses and reads are refused with it, as ContainerPreferences does.
        case accessCheck
        /// The write call refuses, and a read shows the switch unchanged.
        case writeCallWithReadableList
        /// The write call refuses and reads are refused too: the write's effect can't be determined.
        case writeCallUnreadable
    }

    @Test("An ordinary hide survives a refused write and bookmark reactivation", arguments: BookmarkRefusal.allCases)
    func ordinaryHideRetriesWithoutOptingOut(refusal: BookmarkRefusal) throws {
        let rig = try ReplayOrderingRig(mode: .perApp)
        defer { rig.cleanUp() }
        let journal = rig.makeMechanism().control.journal
        try journal.update { $0.tracked.removeValue(forKey: rig.bundleA) }
        try rig.setSwitch(true, for: rig.bundleA)
        let preferences = AccessGatedPreferences(base: rig.base, bundleID: rig.bundleA)
        preferences.refuse(
            at: refusal == .accessCheck ? .accessCheck : .writeCall, times: 1, blockingReads: refusal != .writeCallWithReadableList
        )
        let bundleID = rig.bundleA
        let atReactivation = OSAllocatedUnfairLock(initialState: Optional<JournalEntry>.none)
        let mechanism = rig.makeMechanism(preferences: preferences, reactivate: { _ in
            atReactivation.withLock { $0 = journal.peek()?.tracked[bundleID] }
            preferences.restoreAccess()
            return .bookmark(refreshed: true)
        })
        let outcome = MenuBarMechanism.perAppPass(hide: [rig.bundleA], leftAlone: [], control: mechanism.control)
        let held = atReactivation.withLock { $0 }
        if refusal == .writeCallUnreadable {
            #expect(held?.unconfirmedWrite?.written == .bool(false), "the effect was unknown, so the intent stayed")
        } else {
            #expect(held == nil, "nothing was written, so the intent was taken back")
        }
        #expect(outcome.leftAlone.isEmpty && outcome.failures.isEmpty)
        #expect(try rig.switchValue(rig.bundleA) == false && preferences.history == [false])
        let entry = try #require(journal.load().tracked[rig.bundleA])
        #expect(entry.lastWritten == .bool(false) && entry.unconfirmedWrite == nil && entry.original == .bool(true))
    }

    @Test("A newer explicit hide wins while replay is processing a second entry")
    func explicitHideSupersedesUnpublishedOptOut() async throws {
        let rig = try ReplayOrderingRig(mode: .perApp, allowStandard: true)
        defer { rig.cleanUp() }
        let original = rig.makeMechanism().control
        _ = try original.allowance.setAllowed(false, bundleID: rig.bundleB)
        try rig.setSwitch(true, for: rig.bundleA)
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let holding = OSAllocatedUnfairLock(initialState: false)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let preferences = ReplayWritePreferences(base: rig.base, bundleID: rig.bundleA, onRead: {
            let second = reads.withLock { $0 += 1; return $0 == 2 }
            if second {
                holding.withLock { $0 = true }
                _ = gate.wait(timeout: .now() + 30)
            }
        })
        let mechanism = rig.makeMechanism(preferences: preferences)
        let controller = rig.makeSectionController(mechanism)
        controller.commit(reapply: false) { $0.setSection(.hidden, identifiers: [rig.itemA], drawn: []) }
        let replay = mechanism.reserveLeftoverReplay { [weak controller] in controller?.currentPlan().hiddenApps ?? [] }
        try #require(await settingsLinkWait(timeout: .seconds(3)) { holding.withLock { $0 } })
        #expect(mechanism.control.journal.peek()?.tracked[rig.bundleA] == nil)
        #expect(mechanism.perAppLeftAlone.isEmpty)
        mechanism.userWantsHidden([rig.bundleA])
        controller.commit(reapply: false) { $0.setSection(.alwaysHidden, identifiers: [rig.itemA], drawn: []) }
        gate.signal()

        _ = await replay?.value
        await controller.applyNow()
        #expect(mechanism.perAppLeftAlone.isEmpty && mechanism.perAppChangedExternally.isEmpty)
        #expect(try rig.switchValue(rig.bundleA) == false)
    }

    @Test("An ordinary Per-app pass stops on an empty first read")
    func emptyOrdinaryReadStopsBeforeLaterWrite() throws {
        let rig = try ReplayOrderingRig(mode: .perApp)
        defer { rig.cleanUp() }
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let preferences = ReplayWritePreferences(base: rig.base, bundleID: rig.bundleB, emptyRead: {
            reads.withLock { $0 += 1; return $0 == 1 }
        })
        let control = rig.makeMechanism(preferences: preferences).control
        let journal = try control.journal.load()
        let result = MenuBarMechanism.perAppPass(hide: [rig.bundleB], leftAlone: [], control: control)
        #expect(result.failures == [WriteError.implausibleTrackedList.description])
        #expect(preferences.history.isEmpty && reads.withLock { $0 } == 1)
        #expect(try control.journal.load() == journal)
    }

    @Test("An unchanged failure without owed work backs off until the keep-list changes")
    func cleanFailureBacksOff() async throws {
        let rig = try ReplayOrderingRig(mode: .standard)
        defer { rig.cleanUp() }
        let preferences = ReplayWritePreferences(base: rig.base, bundleID: rig.bundleA, onRead: { throw CocoaError(.fileReadCorruptFile) })
        let mechanism = rig.makeMechanism(preferences: preferences)
        _ = await mechanism.replayLeftoverPerAppHides(keeping: [])
        #expect(mechanism.leftoverReplay.failure != nil)
        mechanism.leftoverReplay.retryNotBefore = .now + .seconds(60)
        #expect(mechanism.reservePendingLeftoverReplay() == nil)
        let changed = mechanism.reservePendingLeftoverReplay { [bundleID = rig.bundleA] in [bundleID] }
        #expect(changed != nil)
        _ = await changed?.value
    }
}

private final class ReplayWritePreferences: PreferenceStore, Sendable {
    private let base: InMemoryPreferences
    private let bundleID: String
    private let onRead: @Sendable () throws -> Void
    private let acceptsWrite: @Sendable (Bool) throws -> Bool
    private let emptyRead: @Sendable () -> Bool
    private let didWrite: @Sendable (Bool) throws -> Void
    private let writes = OSAllocatedUnfairLock(initialState: [Bool]())

    init(
        base: InMemoryPreferences, bundleID: String,
        onRead: @escaping @Sendable () throws -> Void = {},
        acceptsWrite: @escaping @Sendable (Bool) throws -> Bool = { _ in true },
        emptyRead: @escaping @Sendable () -> Bool = { false },
        didWrite: @escaping @Sendable (Bool) throws -> Void = { _ in }
    ) {
        self.base = base
        self.bundleID = bundleID
        self.onRead = onRead
        self.acceptsWrite = acceptsWrite
        self.emptyRead = emptyRead
        self.didWrite = didWrite
    }

    var history: [Bool] { writes.withLock { $0 } }

    func read(_ key: String, in container: PreferenceContainer) throws -> PlistValue? {
        try onRead()
        if emptyRead() { return nil }
        return try base.read(key, in: container)
    }

    func write(_ value: PlistValue?, forKey key: String, in container: PreferenceContainer) throws {
        guard let allowed = try TrackedApplications(plist: value).isAllowed(bundleID: bundleID), try acceptsWrite(allowed) else { return }
        try base.write(value, forKey: key, in: container)
        writes.withLock { $0.append(allowed) }
        try didWrite(allowed)
    }
}
