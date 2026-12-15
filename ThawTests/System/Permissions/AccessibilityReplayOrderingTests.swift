//
//  AccessibilityReplayOrderingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import os
import Observation
import Testing
@testable import Thaw

@MainActor
@Suite("Per-app recovery ordering", .serialized, .scratchDefaults)
struct AccessibilityReplayOrderingTests {
    private let fixtures = AccessibilityRegainAndWatchTests()
    private let bundleID = "com.example.a"

    @Test("Moving an app to Hidden while regain replay reads never writes the app back on")
    func planChangeDuringHeldReadPreservesConcealment() async throws {
        let directory = fixtures.makeTempDirectory("replay-plan-change")
        defer { try? FileManager.default.removeItem(at: directory) }
        let base = try journalHiddenApp(in: directory)
        let preferences = FirstReadBlockingPreferences(base: base)
        defer { preferences.release() }
        let control = fixtures.makeController(directory: directory, preferences: preferences)
        let trust = RegainTrustBox(false)
        let suite = ScratchDefaults.name("replay-plan")
        defer { ScratchDefaults.remove(suite) }
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(HidingBackendMode.perApp.rawValue, forKey: MenuBarMechanism.modeDefaultsKey)
        let mechanism = MenuBarMechanism(testing: control, modeDefaults: defaults, isAccessibilityTrusted: trust.get)
        _ = await mechanism.replayLeftoverPerAppHides(keeping: [])

        let app = AppState()
        let controller = RebrabSectionController(context: nil, hider: mechanism, defaults: defaults, ownBundleIDs: [])
        app.menuBarManager.sectionController = controller
        #expect(controller.currentPlan().hiddenApps.isEmpty)

        trust.set(true)
        let regain = app.handleAccessibilityRegained(mechanism: mechanism, runRegainCheck: false)
        try #require(await settingsLinkWait(timeout: .seconds(3)) { preferences.isBlocked })
        let key = MenuBarItemTag(namespace: .string(bundleID), title: "A", instanceIndex: 0).tagIdentifier
        controller.commit(reapply: false) { $0.setSection(.hidden, identifiers: [key], drawn: []) }
        #expect(controller.currentPlan().hiddenApps == [bundleID])
        preferences.release()
        await regain?.value

        #expect(preferences.writeCount == 0, "the replay must never unhide the app while processing a stale plan")
        #expect(try control.allowance.read().isAllowed(bundleID: bundleID) == false)
        #expect(try control.journal.load().tracked[bundleID] != nil)
        #expect(!mechanism.pendingLeftoverPerAppReplay)
    }

    enum RevisionSource: CaseIterable, Sendable {
        case commit
        case recache
        case join
        case mode
    }

    @Test("A superseded controller apply installs the current plan before resuming its waiter", arguments: RevisionSource.allCases)
    func applyWaitsFromSynchronousRegainReservation(source: RevisionSource) async throws {
        let rig = try ReplayOrderingRig(mode: .standard, allowStandard: true)
        defer { rig.cleanUp() }
        let preferences = FirstReadBlockingPreferences(base: rig.base)
        defer { preferences.release() }
        let mechanism = rig.makeMechanism(preferences: preferences)
        let context = ReplayPlanContext()
        let controller = rig.makeSectionController(mechanism, context: context)
        controller.recordApplied(HidingPlan(madeRoom: [rig.itemA]))
        var roomRetries = 0
        controller.roomReleaseRetry.sleep = { _ in
            roomRetries += 1
            try? await Task.sleep(for: .seconds(30))
        }
        defer { controller.roomReleaseRetry.reset() }
        controller.commit(reapply: false) { $0.setSection(.hidden, identifiers: [rig.itemB], drawn: []) }

        rig.trust.set(false)
        _ = await mechanism.replayLeftoverPerAppHides(keeping: [])
        let app = AppState()
        app.menuBarManager.sectionController = controller
        rig.trust.set(true)
        let regain = app.handleAccessibilityRegained(mechanism: mechanism, runRegainCheck: false)
        #expect(mechanism.leftoverReplay.task != nil, "reserve before the actor takes another turn")
        #expect(!preferences.isBlocked)

        let install = HeldReplayActivation()
        rig.assessment.onActivate = { await install.wait() }
        defer { install.release() }
        var applyEntered = false
        var waiterResumed = false
        let waiter = Task { @MainActor in
            applyEntered = true
            await controller.applyNow()
            waiterResumed = true
        }
        try #require(await settingsLinkWait(timeout: .seconds(3)) { applyEntered && !controller.applyAgain && preferences.isBlocked })
        #expect(rig.assessment.activations == 0)
        let revision = mechanism.leftoverReplay.version.withLock { $0.generation }
        switch source {
        case .commit:
            controller.commit(reapply: false) { $0.setSection(.hidden, identifiers: [rig.itemA], drawn: []) }
        case .recache:
            context.liveItems = [rig.makeItem(for: rig.bundleB)]
        case .join:
            _ = mechanism.reserveLeftoverReplay { [weak controller] in controller?.currentPlan().hiddenApps ?? [] }
        case .mode:
            #expect(await mechanism.setMode(.perApp))
            #expect(await mechanism.setMode(.standard))
        }
        #expect(mechanism.leftoverReplay.version.withLock { $0.generation } != revision)
        preferences.release()
        await regain?.value
        try #require(await settingsLinkWait(timeout: .seconds(3)) { install.isWaiting })
        #expect(!waiterResumed && !controller.roomState.lastActivationFailed && roomRetries == 0)
        install.release()
        await waiter.value

        #expect(!controller.roomState.lastActivationFailed && roomRetries == 0)
        #expect(controller.appliedPlan.hiddenApps == controller.currentPlan().hiddenApps)
        #expect(controller.appliedPlan.hiddenApps.contains(rig.bundleB))
        #expect(rig.assessment.activations == 1)
        #expect(mechanism.standard.concealedBundleIDs.contains(rig.bundleB))
    }

    @Test("Recache during a coexistence resume installs the current plan in both backends", arguments: [
        HidingBackendMode.standard, .perApp,
    ])
    func recacheDuringResumeAppliesCurrentConcealment(mode: HidingBackendMode) async throws {
        let rig = try ReplayOrderingRig(mode: mode, allowStandard: true)
        defer { rig.cleanUp() }
        let preferences = FirstReadBlockingPreferences(base: rig.base)
        defer { preferences.release() }
        let mechanism = rig.makeMechanism(preferences: preferences)
        let context = ReplayPlanContext()
        let controller = rig.makeSectionController(mechanism, context: context)
        controller.commit(reapply: false) { $0.setSection(.hidden, identifiers: [rig.itemB], drawn: []) }
        mechanism.standDown(because: "fixture manager running")
        mechanism.onStateChange = { [weak controller] in controller?.scheduleApply() }
        mechanism.resume()
        let replay = mechanism.reserveLeftoverReplay { [weak controller] in controller?.currentPlan().hiddenApps ?? [] }
        try #require(await settingsLinkWait(timeout: .seconds(3)) { preferences.isBlocked && !controller.applyAgain })
        context.liveItems = [rig.makeItem(for: rig.bundleB)]
        preferences.release()
        _ = await replay?.value
        try #require(await settingsLinkWait(timeout: .seconds(3)) { controller.appliedPlan.hiddenApps == [rig.bundleB] })
        #expect(!controller.roomState.lastActivationFailed)
        #expect(try rig.switchValue(rig.bundleB) == (mode == .standard))
        if mode == .standard {
            #expect(mechanism.standard.concealedBundleIDs == [rig.bundleB])
        }
    }

    @Test("Replay retries live refusals beyond four attempts without a permission-watch transition")
    func replayRetriesUnobservedTrustFlickers() async throws {
        let directory = fixtures.makeTempDirectory("replay-live-flicker")
        defer { try? FileManager.default.removeItem(at: directory) }
        let base = try journalHiddenApp(in: directory)
        let trust = RegainTrustBox(true)
        let remainingRefusals = OSAllocatedUnfairLock(initialState: 5)
        let preferences = OnReadPreferences(base: base) {
            let refuse = remainingRefusals.withLock {
                guard $0 > 0 else { return false }
                $0 -= 1
                return true
            }
            if refuse { trust.refuseNextRead() }
        }
        let control = fixtures.makeController(directory: directory, preferences: preferences)
        let suite = ScratchDefaults.name("replay-flicker")
        defer { ScratchDefaults.remove(suite) }
        let defaults = try #require(UserDefaults(suiteName: suite))
        let mechanism = MenuBarMechanism(testing: control, modeDefaults: defaults, isAccessibilityTrusted: trust.get)
        let generation = OSAllocatedUnfairLock(initialState: UInt64(0))
        let replay = await AccessibilityTrustGeneration.$forTesting.withValue(generation) {
            await mechanism.replayLeftoverPerAppHides(keeping: [])
        }
        #expect(replay == nil && !mechanism.pendingLeftoverPerAppReplay)
        #expect(remainingRefusals.withLock { $0 } == 0)
        #expect(generation.withLock { $0 } == 0)
        #expect(try control.allowance.read().isAllowed(bundleID: bundleID) == true)
    }

    private func journalHiddenApp(in directory: URL) throws -> InMemoryPreferences {
        let apps = TrackedApplications(pairs: [fixtures.trackedPair(bundleID, allowed: true)])
        let preferences = InMemoryPreferences([
            AccessibilityRegainAndWatchTests.trackedContainer: [TrackedApplications.preferenceKey: try apps.plist()],
        ])
        let control = fixtures.makeController(directory: directory, preferences: preferences)
        _ = try control.allowance.setAllowed(false, bundleID: bundleID)
        return preferences
    }
}

@MainActor
@Observable
final class ReplayPlanContext: SectionControlContext {
    private var items: [MenuBarItem] = []
    @ObservationIgnored var onReadItems: (() -> Void)?
    var liveItems: [MenuBarItem] {
        get {
            onReadItems?()
            return items
        }
        set { items = newValue }
    }
    var savedSectionOrder: [String: [String]] = [:]
    var tempShowInterval: TimeInterval = 1
    func isMenuOpen(forItem _: String) async -> Bool { false }
    func hidingDidChange() {}
    func revealWillStart(alreadyRevealed _: Bool) {}
    func restoreOrder(revealing _: MenuBarSectionName) async {}
    func orderDidCommit() {}
}

@MainActor
final class ReplayAssessment: AssessmentControlling {
    private(set) var activations = 0
    private(set) var isActive = false
    var onActivate: (() async throws -> Void)?

    func activate(allowedBundleIDs _: [String], systemItems _: [AssessmentSystemItem], timeout _: TimeInterval) async throws {
        activations += 1
        try await onActivate?()
        isActive = true
    }

    func invalidate() { isActive = false }
}
