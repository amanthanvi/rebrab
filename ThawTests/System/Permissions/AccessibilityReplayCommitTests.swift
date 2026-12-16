//
//  AccessibilityReplayCommitTests.swift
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
@Suite("Per-app replay commits and handoff", .serialized, .scratchDefaults)
struct AccessibilityReplayCommitTests {
    @Test("An obsolete restore stays confirmed until the current Per-app plan is applied")
    func supersededRestoreKeepsConfirmedValueForPerApp() async throws {
        let rig = try ReplayOrderingRig(mode: .perApp, allowStandard: true)
        defer { rig.cleanUp() }
        let preferences = HeldReplayWrite(base: rig.base, bundleID: rig.bundleA)
        preferences.holdNextSwitchOff()
        defer { preferences.release() }
        let mechanism = rig.makeMechanism(preferences: preferences)
        let controller = rig.makeSectionController(mechanism)
        let replay = mechanism.reserveLeftoverReplay { [weak controller] in controller?.currentPlan().hiddenApps ?? [] }
        try #require(await settingsLinkWait(timeout: .seconds(3)) { preferences.isHolding })
        controller.commit(reapply: false) { $0.setSection(.hidden, identifiers: [rig.itemA], drawn: []) }
        preferences.release()

        try #require(await settingsLinkWait(timeout: .seconds(3)) { preferences.isHoldingSwitchOff })
        let confirmed = mechanism.control.journal.peek()?.tracked[rig.bundleA]
        #expect(confirmed?.lastWritten == .bool(true) && confirmed?.original == .bool(true))
        #expect(preferences.history == [true])
        preferences.release()

        _ = await replay?.value
        await controller.applyNow()
        #expect(preferences.history == [true, false])
        #expect(try rig.switchValue(rig.bundleA) == false)
    }

    @Test("Explicit Standard switch keeps a refused restore journaled until the file can be written")
    func standardSwitchKeepsEntryUntilVerifiedRestore() async throws {
        let rig = try ReplayOrderingRig(mode: .perApp, allowStandard: true)
        defer { rig.cleanUp() }
        let preferences = RefusedReplayWrite(base: rig.base)
        let reactivations = OSAllocatedUnfairLock(initialState: 0)
        let mechanism = rig.makeMechanism(preferences: preferences, reactivate: { _ in
            reactivations.withLock { $0 += 1 }
            return .bookmark(refreshed: true)
        })
        let controller = rig.makeSectionController(mechanism)
        let original = try #require(mechanism.control.journal.load().tracked[rig.bundleA])
        #expect(await mechanism.setMode(.standard))
        await controller.applyNow()
        #expect(try rig.switchValue(rig.bundleA) == false)
        let stillOwed = try mechanism.control.journal.load().tracked[rig.bundleA]
        #expect(stillOwed == original)
        #expect(reactivations.withLock { $0 } == 1 && preferences.writeAttempts == 2)
        #expect(mechanism.pendingLeftoverPerAppReplay && mechanism.lapsedGrants.contains(.tracked))

        // A fresh session has a usable grant again, over the same durable journal and preferences.
        preferences.allowWrites()
        let trustedRetry = rig.makeMechanism(preferences: preferences)
        let controllerAfterGrant = rig.makeSectionController(trustedRetry)
        await MenuBarControlSession(mechanism: trustedRetry).recoverLeftoverPerAppHides(controller: controllerAfterGrant)
        #expect(try rig.switchValue(rig.bundleA) == true)
        #expect(try trustedRetry.control.journal.load().tracked[rig.bundleA] == nil)
    }

    @Test("Standard switch refuses an unusable tracked grant before leaving Per-app")
    func standardSwitchRequiresTrackedGrant() async throws {
        let rig = try ReplayOrderingRig(mode: .perApp, allowStandard: true)
        defer { rig.cleanUp() }
        let mechanism = rig.makeMechanism()
        mechanism.noteAccessLapsed(.tracked)
        #expect(!(await mechanism.setMode(.standard)))
        #expect(mechanism.mode == .perApp && !mechanism.leavingPerAppSignal.isRaised)
        #expect(mechanism.lastHidingError == MenuBarMechanism.trackedGrantMissing)
        #expect(try rig.switchValue(rig.bundleA) == false)
    }

    @Test("Losing a Standard assertion leaves the restored switch in the same state as its peers")
    func standardAssertionLossLeavesSwitchLikePeers() async throws {
        let rig = try ReplayOrderingRig(mode: .standard, allowStandard: true)
        defer { rig.cleanUp() }
        let preferences = HeldReplayWrite(base: rig.base, bundleID: rig.bundleA)
        defer { preferences.release() }
        let mechanism = rig.makeMechanism(preferences: preferences)
        let controller = rig.makeSectionController(mechanism)
        controller.commit(reapply: false) { $0.setSection(.hidden, identifiers: [rig.itemA], drawn: []) }
        await MenuBarControlSession(mechanism: mechanism).recoverLeftoverPerAppHides(controller: controller)
        let apply = Task { @MainActor in await controller.applyNow() }
        try #require(await settingsLinkWait(timeout: .seconds(3)) { preferences.isHolding })
        #expect(mechanism.standard.concealedBundleIDs == [rig.bundleA])
        mechanism.stopHiding()
        preferences.release()
        await apply.value
        #expect(preferences.history == [true])
        #expect(try rig.switchValue(rig.bundleA) == true)
        #expect(!mechanism.standard.isActive)
        #expect(try mechanism.control.journal.load().tracked[rig.bundleA] == nil)
    }

    @Test("A stop retires queued work, but a new request may hide again")
    func stopRetiresOnlyEarlierRequests() async throws {
        let rig = try ReplayOrderingRig(mode: .standard, allowStandard: true)
        defer { rig.cleanUp() }
        let mechanism = rig.makeMechanism()
        defer { mechanism.stopHiding() }
        let controller = rig.makeSectionController(mechanism)
        controller.commit(reapply: false) { $0.setSection(.hidden, identifiers: [rig.itemA], drawn: []) }
        controller.scheduleApply()
        let pending = controller.applyTicket()
        mechanism.stopHiding()
        #expect(await controller.waitForApply(through: pending, within: .seconds(3)))
        #expect(!mechanism.standard.isActive)
        #expect(rig.assessment.activations == 0)
        await controller.applyNow()
        #expect(mechanism.standard.concealedBundleIDs == [rig.bundleA])
        #expect(rig.assessment.activations == 1)
    }

    @Test("Stopping during Standard activation does not request another activation")
    func stopDuringActivation() async throws {
        let rig = try ReplayOrderingRig(mode: .standard, allowStandard: true)
        defer { rig.cleanUp() }
        let mechanism = rig.makeMechanism()
        let controller = rig.makeSectionController(mechanism)
        controller.commit(reapply: false) { $0.setSection(.hidden, identifiers: [rig.itemA], drawn: []) }
        rig.assessment.onActivate = { [weak mechanism, weak rig] in
            rig?.assessment.onActivate = nil
            mechanism?.stopHiding()
        }
        await controller.applyNow()
        #expect(rig.assessment.activations == 1)
        #expect(!mechanism.standard.isActive)
        #expect(try rig.switchValue(rig.bundleA) == false)
        #expect(try mechanism.control.journal.load().tracked[rig.bundleA] != nil)
    }

    @Test("Standard-only events do not undo a coincident Per-app replay")
    func standardEventsDoNotInvalidatePerAppReplay() async throws {
        let rig = try ReplayOrderingRig(mode: .perApp, allowStandard: true)
        defer { rig.cleanUp() }
        let preferences = HeldReplayWrite(base: rig.base, bundleID: rig.bundleA)
        defer { preferences.release() }
        let mechanism = rig.makeMechanism(preferences: preferences)
        let replay = mechanism.reserveLeftoverReplay { [] }
        try #require(await settingsLinkWait(timeout: .seconds(3)) { preferences.isHolding })
        let revision = mechanism.leftoverReplay.version.withLock { $0.generation }
        mechanism.standard.noteAssertionUncertain()
        mechanism.standard.noteAssertionReinstalled()
        mechanism.stopHiding()
        #expect(mechanism.leftoverReplay.version.withLock { $0.generation } == revision)
        preferences.release()
        _ = await replay?.value
        #expect(preferences.history == [true])
        #expect(try rig.switchValue(rig.bundleA) == true)
    }

    enum StandardRoute: CaseIterable, Sendable {
        case startup
        case regain
        case explicitSwitch
        case refused
    }

    @Test("Standard confirms hiding before restoring the old Per-app switch", arguments: StandardRoute.allCases)
    func standardKeepsSwitchOffUntilConfirmation(route: StandardRoute) async throws {
        let rig = try ReplayOrderingRig(mode: route == .explicitSwitch ? .perApp : .standard, allowStandard: true)
        defer { rig.cleanUp() }
        let mechanism = rig.makeMechanism()
        let controller = rig.makeSectionController(mechanism)
        controller.commit(reapply: false) { $0.setSection(.hidden, identifiers: [rig.itemA], drawn: []) }
        let session = MenuBarControlSession(mechanism: mechanism)
        // Regain hands replay a keep-list that reads the app's section controller through a weak AppState. The app's
        // own lives as long as the app, so this one lives to the end of the test, or the keep-list reads empty.
        var regainedApp: AppState?
        defer { withExtendedLifetime(regainedApp) {} }
        switch route {
        case .startup, .refused:
            await session.recoverLeftoverPerAppHides(controller: controller)
        case .regain:
            try await mechanism.standard.apply(hidden: [rig.bundleA], hiddenSystemItems: [], alwaysAllowed: [])
            #expect(mechanism.standard.concealedBundleIDs == [rig.bundleA])
            let app = AppState()
            regainedApp = app
            rig.trust.set(false)
            app.handleAccessibilityRevoked(mechanism: mechanism)
            #expect(!mechanism.standard.isActive)
            await session.recoverLeftoverPerAppHides(controller: controller)
            app.menuBarManager.sectionController = controller
            rig.trust.set(true)
            await app.handleAccessibilityRegained(mechanism: mechanism, runRegainCheck: false)?.value
        case .explicitSwitch:
            #expect(await mechanism.setMode(.standard))
        }
        #expect(mechanism.pendingLeftoverPerAppReplay)
        #expect(try rig.switchValue(rig.bundleA) == false, "the old switch still supplies concealment")
        #expect(!mechanism.standard.isActive)

        let install = HeldReplayActivation()
        rig.assessment.onActivate = {
            await install.wait()
            if route == .refused { throw AssessmentError.activationFailed("fixture refused") }
        }
        defer { install.release() }
        let apply = Task { @MainActor in await controller.applyNow() }
        try #require(await settingsLinkWait(timeout: .seconds(3)) { install.isWaiting })
        #expect(try rig.switchValue(rig.bundleA) == false, "waiting for a reply is not a confirmed assertion")
        install.release()
        await apply.value

        if route == .refused {
            #expect(try rig.switchValue(rig.bundleA) == false)
            #expect(mechanism.pendingLeftoverPerAppReplay)
            #expect(mechanism.hidingProblem?.contains("fixture refused") == true)
        } else {
            #expect(mechanism.standard.concealedBundleIDs == [rig.bundleA])
            #expect(try rig.switchValue(rig.bundleA) == true)
            #expect(!mechanism.pendingLeftoverPerAppReplay)
        }
    }

    @Test("Repeated obsolete plans yield to a queued apply and replay resumes after it")
    func planRetryCapYieldsToApply() async throws {
        let rig = try ReplayOrderingRig(mode: .standard, allowStandard: true)
        defer { rig.cleanUp() }
        let events = OSAllocatedUnfairLock(initialState: [String]())
        let readCount = OSAllocatedUnfairLock(initialState: 0)
        let bump = OSAllocatedUnfairLock(initialState: Optional<@Sendable () -> Void>.none)
        let preferences = OnReadPreferences(base: rig.base) { bump.withLock { $0 }?() }
        let mechanism = rig.makeMechanism(preferences: preferences)
        mechanism.leftoverReplay.recheckSleep = { _ in try await Task.sleep(for: .seconds(60)) }
        defer { mechanism.leftoverReplay.trustRecheck?.cancel() }
        let version = mechanism.leftoverReplay.version
        bump.withLock {
            $0 = {
                readCount.withLock { $0 += 1 }
                version.withLock { $0.generation &+= 1 }
            }
        }
        let controller = rig.makeSectionController(mechanism)
        controller.commit(reapply: false) { $0.setSection(.hidden, identifiers: [rig.itemB], drawn: []) }
        rig.assessment.onActivate = {
            #expect(mechanism.leftoverReplay.yieldedForApply)
            #expect(readCount.withLock { $0 } == 4)
            let switchValue = try rig.switchValue(rig.bundleA)
            #expect(switchValue == false)
            events.withLock { $0.append("apply") }
            bump.withLock { $0 = nil }
        }
        defer { rig.assessment.onActivate = nil }
        // The apply is queued first, so its own plan invalidation lands before replay's first pass takes its revision:
        // every obsolete pass then comes from a read, and the count below is exact.
        let queuedApply = Task { @MainActor in await controller.applyNow() }
        let replay = mechanism.reserveLeftoverReplay { [weak controller] in controller?.currentPlan().hiddenApps ?? [] }
        _ = await replay?.value
        await queuedApply.value
        try #require(await settingsLinkWait(timeout: .seconds(3)) { !mechanism.pendingLeftoverPerAppReplay })
        #expect(events.withLock { $0 } == ["apply"])
        #expect(try rig.switchValue(rig.bundleA) == true)
    }
}

@MainActor
final class HeldReplayActivation {
    private var reply: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { reply != nil }
    func wait() async { await withCheckedContinuation { reply = $0 } }
    func release() {
        let reply = reply
        self.reply = nil
        reply?.resume()
    }
}

final class HeldReplayWrite: PreferenceStore, @unchecked Sendable {
    private let base: InMemoryPreferences
    private let bundleID: String
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var held = false
    private var holdSwitchOff = false
    private var heldSwitchOff = false
    private var historyStorage: [Bool] = []
    let refuseReadAfterSwitchOn = OSAllocatedUnfairLock(initialState: false)

    init(base: InMemoryPreferences, bundleID: String) {
        self.base = base
        self.bundleID = bundleID
    }

    var isHolding: Bool { lock.withLock { held } }
    var isHoldingSwitchOff: Bool { lock.withLock { heldSwitchOff } }
    func holdNextSwitchOff() { lock.withLock { holdSwitchOff = true } }
    var history: [Bool] { lock.withLock { historyStorage } }
    func release() { gate.signal() }

    func read(_ key: String, in container: PreferenceContainer) throws -> PlistValue? {
        if history.last == true, refuseReadAfterSwitchOn.withLock({ $0 }) {
            throw PreferenceError.accessDenied(path: "/nonexistent/replay-fixture")
        }
        return try base.read(key, in: container)
    }

    func write(_ value: PlistValue?, forKey key: String, in container: PreferenceContainer) throws {
        if lock.withLock({ () -> Bool in
            guard !held else { return false }
            held = true
            return true
        }) {
            _ = gate.wait(timeout: .now() + 30)
        }
        let allowed = try TrackedApplications(plist: value).isAllowed(bundleID: bundleID)
        if allowed == false, lock.withLock({ () -> Bool in
            guard holdSwitchOff else { return false }
            holdSwitchOff = false
            heldSwitchOff = true
            return true
        }) {
            _ = gate.wait(timeout: .now() + 30)
        }
        try base.write(value, forKey: key, in: container)
        if let allowed { lock.withLock { historyStorage.append(allowed) } }
    }
}

private final class RefusedReplayWrite: PreferenceStore, @unchecked Sendable {
    private let base: InMemoryPreferences
    private let refuse = OSAllocatedUnfairLock(initialState: true)
    private let attempts = OSAllocatedUnfairLock(initialState: 0)
    var writeAttempts: Int { attempts.withLock { $0 } }

    init(base: InMemoryPreferences) { self.base = base }
    func allowWrites() { refuse.withLock { $0 = false } }

    func read(_ key: String, in container: PreferenceContainer) throws -> PlistValue? {
        try base.read(key, in: container)
    }

    func write(_ value: PlistValue?, forKey key: String, in container: PreferenceContainer) throws {
        attempts.withLock { $0 += 1 }
        if refuse.withLock({ $0 }) { throw PreferenceError.accessDenied(path: "/nonexistent/replay-fixture") }
        try base.write(value, forKey: key, in: container)
    }
}
