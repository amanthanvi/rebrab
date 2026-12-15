//
//  AccessibilityReplayRegainDeliveryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import os
import Testing
@testable import Thaw

@MainActor
@Suite("Pending Per-app replay delivery", .serialized, .scratchDefaults)
struct AccessibilityReplayRegainDeliveryTests {
    @Test("An apply queued before watch delivery reserves replay before reading its plan")
    func queuedApplyReservesPendingReplayBeforeWatchDelivers() async throws {
        let rig = try ReplayOrderingRig(mode: .standard, allowStandard: true)
        defer { rig.cleanUp() }
        let preferences = FirstReadBlockingPreferences(base: rig.base)
        defer { preferences.release() }
        let mechanism = rig.makeMechanism(preferences: preferences)
        mechanism.leftoverReplay.recheckSleep = { _ in try await Task.sleep(for: .seconds(60)) }
        defer { mechanism.leftoverReplay.trustRecheck?.cancel() }
        rig.trust.set(false)
        let permissions = makePermissions(trust: rig.trust)
        defer { permissions.stopAllChecks() }
        let watch = makeWatch(permissions: permissions, trust: rig.trust)
        let context = ReplayPlanContext()
        let controller = rig.makeSectionController(mechanism, context: context)
        controller.commit(reapply: false) { $0.setSection(.hidden, identifiers: [rig.itemB], drawn: []) }
        let app = AppState()
        app.menuBarManager.sectionController = controller
        app.wireAccessibilityWatch(watch, mechanism: mechanism, engineIsRunning: { true }, runRegainCheck: false)
        _ = await mechanism.replayLeftoverPerAppHides(keeping: [])
        #expect(mechanism.pendingLeftoverPerAppReplay)

        var reservedOnFirstPlanRead: Bool?
        context.onReadItems = {
            if reservedOnFirstPlanRead == nil { reservedOnFirstPlanRead = mechanism.leftoverReplay.task != nil }
        }
        let waiter = Task { @MainActor in await controller.applyNow() }
        rig.trust.set(true)
        try #require(await settingsLinkWait(timeout: .seconds(3)) { preferences.isBlocked })
        #expect(reservedOnFirstPlanRead == true)
        #expect(rig.assessment.activations == 0)
        watch.readNow(screenRecordingWhileUngranted: false, cause: "fixture restores Accessibility")
        preferences.release()
        await waiter.value
        #expect(controller.appliedPlan.hiddenApps == [rig.bundleB])
        #expect(try rig.switchValue(rig.bundleA) == true)
    }

    @Test("A steady trusted watch reading resumes replay without publishing a transition")
    func steadyTrustedReadReservesPendingReplay() async throws {
        let rig = try ReplayOrderingRig(mode: .standard)
        defer { rig.cleanUp() }
        let permissions = makePermissions(trust: rig.trust)
        defer { permissions.stopAllChecks() }
        let watch = makeWatch(permissions: permissions, trust: rig.trust)
        let mechanism = rig.makeMechanism()
        mechanism.leftoverReplay.recheckSleep = { _ in try await Task.sleep(for: .seconds(60)) }
        defer { mechanism.leftoverReplay.trustRecheck?.cancel() }
        rig.trust.set(false)
        _ = await mechanism.replayLeftoverPerAppHides(keeping: [])
        rig.trust.set(true)
        let app = AppState()
        app.wireAccessibilityWatch(watch, mechanism: mechanism, engineIsRunning: { true }, runRegainCheck: false)
        watch.readNow(screenRecordingWhileUngranted: false, cause: "fixture settle read")
        let replay = try #require(mechanism.leftoverReplay.task)
        _ = await replay.value
        #expect(!mechanism.pendingLeftoverPerAppReplay)
        #expect(try rig.switchValue(rig.bundleA) == true)
    }

    @Test("One settle recheck resumes a replay that finished while trust was briefly false")
    func replayOneSettleRecheckResumesAfterLostTrust() async throws {
        let rig = try ReplayOrderingRig(mode: .standard)
        defer { rig.cleanUp() }
        let fire = OSAllocatedUnfairLock(initialState: true)
        let trust = rig.trust
        let preferences = OnReadPreferences(base: rig.base) {
            let revoke = fire.withLock {
                defer { $0 = false }
                return $0
            }
            if revoke { trust.set(false) }
        }
        let mechanism = rig.makeMechanism(preferences: preferences)
        var rechecks = 0
        mechanism.leftoverReplay.recheckSleep = { _ in
            rechecks += 1
            trust.set(true)
        }
        let result = await mechanism.replayLeftoverPerAppHides(keeping: [])
        #expect(result == MenuBarMechanism.accessibilityMissingReason)
        try #require(await settingsLinkWait(timeout: .seconds(3)) { !mechanism.pendingLeftoverPerAppReplay })
        #expect(rechecks == 1)
        #expect(try rig.switchValue(rig.bundleA) == true)
    }

    @Test("A queued apply releases the yield even when trust goes away as it loops", arguments: [false, true])
    func trustBlipAtCapReleasesYield(controllerOwnsApply: Bool) async throws {
        let rig = try ReplayOrderingRig(mode: .standard, allowStandard: true)
        defer { rig.cleanUp() }
        let mechanism = makeChurningReplay(rig)
        let permissions = makePermissions(trust: rig.trust)
        defer { permissions.stopAllChecks() }
        let watch = makeWatch(permissions: permissions, trust: rig.trust)
        let controller = rig.makeSectionController(mechanism)
        let app = AppState()
        app.menuBarManager.sectionController = controller
        app.wireAccessibilityWatch(watch, mechanism: mechanism, engineIsRunning: { true }, runRegainCheck: false)
        mechanism.leftoverReplay.recheckSleep = { _ in try await Task.sleep(for: .seconds(60)) }
        defer { mechanism.leftoverReplay.trustRecheck?.cancel() }
        mechanism.onStateChange = { [weak mechanism, trust = rig.trust] in
            if mechanism?.leftoverReplay.yieldedForApply == true { trust.set(false) }
        }
        let replay = mechanism.reserveLeftoverReplay { [] }
        let queuedApply = Task { @MainActor in
            if controllerOwnsApply {
                await controller.applyNow()
            } else {
                if await mechanism.apply(HidingPlan(), presenting: []) == .superseded {
                    _ = await mechanism.apply(HidingPlan(), presenting: [])
                }
            }
        }
        _ = await replay?.value
        await queuedApply.value
        #expect(!rig.trust.get())
        #expect(!mechanism.leftoverReplay.yieldedForApply)
        rig.trust.set(true)
        watch.readNow(screenRecordingWhileUngranted: false, cause: "fixture steady trusted reading")
        let retry = try #require(mechanism.leftoverReplay.task)
        _ = await retry.value
        #expect(try rig.switchValue(rig.bundleA) == true)
        #expect(!mechanism.pendingLeftoverPerAppReplay)
    }

    @Test("A yield with no apply ends at its settle recheck")
    func idleYieldResumesReplayAtSettle() async throws {
        let rig = try ReplayOrderingRig(mode: .standard)
        defer { rig.cleanUp() }
        let mechanism = makeChurningReplay(rig)
        let settle = HeldReplayActivation()
        defer { settle.release() }
        mechanism.leftoverReplay.recheckSleep = { _ in await settle.wait() }
        _ = await mechanism.replayLeftoverPerAppHides(keeping: [])
        #expect(mechanism.leftoverReplay.yieldedForApply)
        try #require(await settingsLinkWait(timeout: .seconds(3)) { settle.isWaiting })
        settle.release()
        try #require(await settingsLinkWait(timeout: .seconds(3)) { !mechanism.pendingLeftoverPerAppReplay })
        #expect(!mechanism.leftoverReplay.yieldedForApply)
        #expect(try rig.switchValue(rig.bundleA) == true)
    }

    private func makeChurningReplay(_ rig: ReplayOrderingRig) -> MenuBarMechanism {
        let bump = OSAllocatedUnfairLock(initialState: Optional<@Sendable () -> Void>.none)
        let preferences = OnReadPreferences(base: rig.base) { bump.withLock { $0 }?() }
        let mechanism = rig.makeMechanism(preferences: preferences)
        let version = mechanism.leftoverReplay.version
        let remaining = OSAllocatedUnfairLock(initialState: 4)
        bump.withLock {
            $0 = {
                let change = remaining.withLock {
                    guard $0 > 0 else { return false }
                    $0 -= 1
                    return true
                }
                if change { version.withLock { $0.generation &+= 1 } }
            }
        }
        return mechanism
    }

    private func makePermissions(trust: RegainTrustBox) -> AppPermissions {
        let ax = PermissionStub(
            check: trust.get, request: { $0(false, true) }, asyncCheck: trust.get, openURL: { _ in }
        )
        let denied = PermissionStub(
            check: { false }, request: { $0(false, true) }, asyncCheck: { false }, openURL: { _ in }
        )
        return AppPermissions(
            accessibility: AccessibilityPermission(stub: ax),
            screenRecording: ScreenRecordingPermission(stub: denied),
            fullDiskAccess: FullDiskAccessPermission(stub: denied),
            controlCenterAppList: ControlCenterAppListPermission(stub: denied)
        )
    }

    private func makeWatch(permissions: AppPermissions, trust: RegainTrustBox) -> PermissionWatch {
        PermissionWatch(
            permissions: permissions,
            read: .init(accessibility: trust.get, screenRecordingPreflight: { false }),
            capture: .init(adoptCache: { _ in }, notePreflightSeenTrue: {}, retireAll: {}),
            trustChanged: {}
        )
    }
}
