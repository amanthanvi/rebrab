//
//  AppleMenuItemsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import os
import Testing
@testable import Thaw

@MainActor
@Suite("Apple switches in Per-app hiding", .scratchDefaults)
struct AppleMenuItemsTests {
    let siri = "com.apple.systemuiserver:Siri"
    let timeMachine = "com.apple.systemuiserver:com.apple.menuextra.TimeMachine"
    let input = "com.apple.TextInputMenuAgent:Item-0"

    @Test func matchesOnlyKnownItemsAndNeverInfersAnUnnamedSystemItem() {
        #expect(AppleMenuItems.identify(siri) == .siri)
        #expect(AppleMenuItems.identify(timeMachine) == .timeMachine)
        #expect(AppleMenuItems.identify(input) == .textInput)
        #expect(AppleMenuItems.identify("com.apple.MenuBarAgent:com.apple.menuextra.vpn") == .vpn)
        #expect(AppleMenuItems.identify("com.apple.weather.menu:Weather") == .weather)
        #expect(AppleMenuItems.identify("com.apple.Spotlight:Item-0") == .spotlight)
        #expect(AppleMenuItems.identify("com.apple.MenuBarAgent:com.apple.menuextra.textinput") == .textInput)
        #expect(AppleMenuItems.identify("com.apple.MenuBarAgent:com.apple.menuextra.siri") == .siri)
        for identifier in [
            "third.party:Siri", "third.party:com.apple.menuextra.TimeMachine", "com.apple.systemuiserver:Item-0",
            "com.apple.MenuBarAgent:com.apple.menuextra.audiovideo", "com.apple.MenuBarAgent:Clock",
            "com.apple.MenuBarAgent:BentoBox-0", "com.apple.MenuBarAgent:com.apple.menuextra.keyboard-brightness",
            "com.apple.MenuBarAgent:live-activity-pill-1", "com.apple.TextInputMenuAgent:Item-1",
        ] {
            #expect(AppleMenuItems.identify(identifier) == nil)
        }
    }

    @Test func systemUIServerSiblingsAreIndependentAndOnlyVerifiedSwitchesCount() {
        let plan = HidingPlan.make(
            assignment: [siri: .visible, timeMachine: .hidden, input: .alwaysHidden, "example.app:One": .hidden],
            revealed: nil,
            perApp: true
        )
        #expect(plan.hiddenApps == ["example.app"])
        #expect(plan.appleItems.requested == [.timeMachine, .textInput])
        let verified = plan.restricted(toApps: [], apple: [.textInput])
        #expect(!verified.isEmpty && verified.concealedIdentifiers == [input])
        #expect(verified.appleItems.requested == [.textInput])
        #expect(plan.restricted(toApps: []).isEmpty)
    }

    @Test func presentingOrRevealingOneLeavesAlwaysHiddenAlone() {
        let assignment: [String: MenuBarSectionName] = [siri: .hidden, timeMachine: .alwaysHidden]
        for plan in [
            HidingPlan.make(assignment: assignment, revealed: .hidden, perApp: true),
            HidingPlan.make(assignment: assignment, revealed: nil, presentingIdentifiers: [siri], perApp: true),
        ] {
            #expect(plan.appleItems.requested == [.timeMachine])
            #expect(plan.concealedIdentifiers == [timeMachine])
            #expect(TestingWriteScope.scoped(plan, scope: ["example.product"], executableName: { _ in nil }).isEmpty)
        }
        #expect(HidingPlan.make(assignment: assignment, revealed: .alwaysHidden, perApp: true).isEmpty)
    }

    @Test func aVisibleAliasVetoesAHideAndDoesNotHideTheHost() {
        let plan = HidingPlan.make(
            assignment: [siri: .hidden, "com.apple.MenuBarAgent:com.apple.menuextra.siri": .visible],
            revealed: nil,
            perApp: true
        )
        #expect(plan.isEmpty)
        #expect(plan.concealedIdentifiers.isEmpty)
    }

    @Test func aSecondSameNameInstanceMakesTheWholeSwitchAmbiguous() {
        let plan = HidingPlan.make(assignment: [siri: .hidden, siri + ":1": .visible], revealed: nil, perApp: true)
        #expect(plan.isEmpty)
        #expect(AppleMenuItems.identify(siri + ":1") == nil)
    }

    @Test func consentIsSeparateFromBothTheHidingMethodAndOldTakeoverSettings() {
        let settings = LayoutSettings()
        settings.enableNativeAppHiding = true
        settings.enableTimeMachineTakeover = true
        settings.enableTextInputTakeover = true
        #expect(!settings.enablePerAppAppleItems)
        #expect(!AppleMenuItems.hasConsent)
        settings.enablePerAppAppleItems = true
        #expect(AppleMenuItems.hasConsent)
        settings.enableNativeAppHiding = false
        #expect(!AppleMenuItems.hasConsent)
        #expect(settings.enableExperimentalSystemItemHiding)
    }

    private func fixture(directory: URL, preferences: InMemoryPreferences) -> MenuBarController {
        MenuBarController(
            stateDirectory: directory,
            preferences: preferences,
            home: "/nonexistent",
            lock: .at(directory.appending(path: "mechanism.lock")),
            requiresGrants: false
        )
    }

    @Test func currentConsentControlsBothTheHidingPassAndItsUndo() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = PreferenceContainer.controlCenter(home: "/nonexistent")
        let prefs = InMemoryPreferences([container: ["showSiri": .bool(true)]])
        let control = fixture(directory: directory, preferences: prefs)
        Defaults.store.set(HidingBackendMode.perApp.rawValue, forKey: MenuBarMechanism.modeDefaultsKey)
        let mechanism = MenuBarMechanism(testing: control, modeDefaults: Defaults.store, isAccessibilityTrusted: { true }, isHidingAllowed: true)
        let plan = HidingPlan.make(assignment: [siri: .hidden], revealed: nil, perApp: true)
        Defaults.set(true, forKey: .enableNativeAppHiding)
        #expect(await mechanism.apply(plan, presenting: []) == .applied(HidingPlan()))
        #expect(prefs.writeCount == 0)

        Defaults.set(true, forKey: .enablePerAppAppleItems)
        #expect(await mechanism.apply(plan, presenting: []) == .applied(plan))
        #expect(prefs.externalRead("showSiri", in: container) == .bool(false))
        #expect(mechanism.hasJournaledPerAppHides)
        #expect(mechanism.perAppHidden.isEmpty)
        Defaults.set(false, forKey: .enablePerAppAppleItems)
        #expect(await mechanism.apply(plan, presenting: []) == .applied(HidingPlan()))
        #expect(prefs.externalRead("showSiri", in: container) == .bool(true))
        #expect(try control.journal.load().isEmpty)
    }

    @Test func recoverySeparatesSystemSwitchesFromTheirSharedHostAndHonorsTheTestScope() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = PreferenceContainer.controlCenter(home: "/nonexistent")
        let prefs = InMemoryPreferences([container: ["showSiri": .bool(true), "showTimeMachine": .bool(true)]])
        let control = fixture(directory: directory, preferences: prefs)
        _ = try control.reconcileAppleItems(hiding: [.siri, .timeMachine])
        let inventory = try NativeVisibilityRecoveryModel.inventory(tracked: TrackedApplications(pairs: []), journal: control.journal.load())
        let first = AppleMenuItems.recoveryID(.siri), second = AppleMenuItems.recoveryID(.timeMachine)
        #expect(Set(inventory.disabled) == [first, second])
        #expect(Set(inventory.recorded.keys) == [first, second])
        let scoped = MenuBarMechanism.scopedRestore(
            control, scope: .trackedOnly, only: nil, ownerScope: TestingOwnerScope(allowedBundleIDs: [])
        )
        #expect(!scoped.failures.isEmpty)
        #expect(prefs.writeCount == 2)

        let mechanism = MenuBarMechanism(testing: control, modeDefaults: Defaults.store)
        let result = await mechanism.restorePerAppHides(only: [first])
        #expect(result.restoredAppleItems == [.siri])
        #expect(prefs.externalRead("showSiri", in: container) == .bool(true))
        #expect(prefs.externalRead("showTimeMachine", in: container) == .bool(false))
        let paused = try await mechanism.restorePerAppHidesForPermissionReset(isCoexistenceActive: { true })
        #expect(paused == .blockedByCoexistence(bundleIDs: [second]))
        let denied = try await mechanism.restorePerAppHidesForPermissionReset(isCoexistenceActive: { false }, hasTrackedGrantOverride: false)
        #expect(denied == .deferredWithoutGrant(bundleIDs: [second]))
        #expect(prefs.writeCount == 3)
        let restored = try await mechanism.restorePerAppHidesForPermissionReset(isCoexistenceActive: { false })
        #expect(restored == .restored(bundleIDs: [second], replayedCount: 1))
        #expect(prefs.externalRead("showTimeMachine", in: container) == .bool(true))
        #expect(try control.journal.load().isEmpty)
    }

    @Test func theLayoutCheckboxAndDragUseTheSameOptInAndPreserveProtectedItems() {
        let backend = RebrabMenuBarBackend()
        func item(_ tag: MenuBarItemTag) -> MenuBarItem {
            MenuBarItem(tag: tag, windowID: 21, ownerPID: 81, sourcePID: 81, bounds: .zero, title: tag.title, isOnScreen: true)
        }
        let original = item(.siri)
        Defaults.set(true, forKey: .enableNativeAppHiding)
        #expect(LayoutItemVisibility.lockReason(for: original, in: .visible, experimentalSystemItemHiding: false) != nil)
        #expect(!backend.canAssign(original, to: .hidden, experimentalSystemItemHiding: false))
        Defaults.set(true, forKey: .enablePerAppAppleItems)
        #expect(LayoutItemVisibility.lockReason(for: original, in: .visible, experimentalSystemItemHiding: false) == nil)
        #expect(backend.canAssign(original, to: .hidden, experimentalSystemItemHiding: false))
        #expect(!backend.canAssign(item(.clock), to: .hidden, experimentalSystemItemHiding: false))
        #expect(!backend.canAssign(item(.controlCenter), to: .hidden, experimentalSystemItemHiding: false))
    }

    @Test func onlyAConfirmedAppleTileOutlivesItsHelperAndThePressNeedsOneFreshMatch() async {
        let original = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.apple.Spotlight"), title: "Spotlight", instanceIndex: 0),
            windowID: 25, ownerPID: 82, sourcePID: 82, bounds: .zero, title: "Spotlight", isOnScreen: true
        )
        let tile = RebrabSectionController.withoutProcess(original)
        var cache = MenuBarItemCache(displayID: 1)
        cache[.hidden] = [tile]
        #expect(cache.retainingRunningOwners(processIDs: [], bundleIdentifiers: [])[.hidden].isEmpty)
        let filtered = cache.retainingRunningOwners(processIDs: [], bundleIdentifiers: [], withdrawnAppleItems: [tile.canonicalIdentifier])
        #expect(filtered[.hidden] == [tile])
        #expect(MenuBarItemManager.liveItem(matching: tile, in: [tile]) == nil)
        #expect(MenuBarItemManager.liveItem(matching: tile, in: [original, original]) == nil)
        #expect(MenuBarItemManager.liveItem(matching: tile, in: [original]) == original)
        #if DEBUG
        let manager = MenuBarItemManager(barSettling: BarSettling())
        var owned = MenuBarItemManager.OwnedPressRevealState(identifier: tile.uniqueIdentifier, revealToken: 1)
        let target = await ConcealedPress.$runningPIDs.withValue({ _ in [82] }) {
            await ConcealedPress.$freshRead.withValue({ _ in [original] }) {
                await manager.authorizedClickTarget(tile, controller: InertSectionController(), authorization: .unconstrained(), owned: &owned)
            }
        }
        #expect(target == original)
        #endif
    }
}

@MainActor
private final class AppleHandoffAssessment: AssessmentControlling {
    var isActive = false
    var fail = false
    var duringActivation: (() -> Void)?

    func activate(allowedBundleIDs _: [String], systemItems _: [AssessmentSystemItem], timeout _: TimeInterval) async throws {
        await Task.yield()
        duringActivation?()
        if fail { throw AssessmentError.timedOut }
        isActive = true
    }

    func invalidate() { isActive = false }
}

@MainActor
private final class AppleLockContext: SectionControlContext {
    var liveItems: [MenuBarItem] = []
    var savedSectionOrder: [String: [String]] = [:]
    var lockedSections: Set<MenuBarSectionName> = [.alwaysHidden]
    var configuredRevealLocks: Set<MenuBarSectionName> = [.alwaysHidden]
    var isAnyRevealLockOn: Bool { !configuredRevealLocks.isEmpty }
    var granted: Set<String> = []
    let tempShowInterval: TimeInterval = 1

    func allowsMove(_ keys: [String], to section: MenuBarSectionName) -> Bool {
        !lockedSections.contains { locked in
            locked != section && keys.contains { savedSectionOrder[locked.rawValue]?.contains($0) == true }
        }
    }

    func isOpenedItem(_ key: String) -> Bool { granted.contains(key) }
    func isMenuOpen(forItem _: String) async -> Bool { false }
    func hidingDidChange() {}
    func revealWillStart(alreadyRevealed _: Bool) {}
    func restoreOrder(revealing _: MenuBarSectionName) async {}
    func orderDidCommit() {}
}

extension AppleMenuItemsTests {
    private var alias: String { "com.apple.MenuBarAgent:com.apple.menuextra.siri" }

    private func handoff(_ control: MenuBarController, assessment: AppleHandoffAssessment) -> MenuBarMechanism {
        let standard = StandardAllowListHider(assessment: assessment, isTrusted: { true })
        standard.runningBundleIDs = { ["com.apple.systemuiserver"] }
        standard.allRunningBundleIDs = { ["com.apple.systemuiserver"] }
        return MenuBarMechanism(
            testing: control,
            modeDefaults: Defaults.store,
            standard: standard,
            isAccessibilityTrusted: { true },
            isHidingAllowed: true
        )
    }

    @Test("Both Standard failure reports leave Apple switches off until successful activation", arguments: [false, true])
    func failedHandoffAndRetry(wasActive: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = PreferenceContainer.controlCenter(home: "/nonexistent")
        let prefs = InMemoryPreferences([container: ["showSiri": .bool(true)]])
        let control = fixture(directory: directory, preferences: prefs)
        _ = try control.reconcileAppleItems(hiding: [.siri])
        Defaults.store.set(HidingBackendMode.perApp.rawValue, forKey: MenuBarMechanism.modeDefaultsKey)
        Defaults.set(false, forKey: .enableNativeAppHiding)
        let assessment = AppleHandoffAssessment()
        let mechanism = handoff(control, assessment: assessment)
        defer { mechanism.stopHiding() }
        let oldPlan = HidingPlan.make(assignment: [alias: .alwaysHidden], revealed: nil, perApp: true)
        #expect(await mechanism.apply(oldPlan, presenting: []) == .failed)
        #expect(prefs.writeCount == 1)
        #expect(await mechanism.setMode(.standard))
        assessment.isActive = wasActive
        assessment.fail = true
        let plan = HidingPlan.make(assignment: [alias: .alwaysHidden], revealed: nil)
        let failed = await mechanism.apply(plan, presenting: [])
        #expect(failed == (wasActive ? .failed : .applied(HidingPlan())))
        #expect(prefs.externalRead("showSiri", in: container) == .bool(false))
        #expect(try control.journal.load().appleHides[.siri]?.confirmed == true)
        assessment.fail = false
        #expect(await mechanism.apply(plan, presenting: []) == .applied(plan))
        #expect(mechanism.standard.hasReliableAssertion)
        #expect(prefs.externalRead("showSiri", in: container) == .bool(true))
        #expect(try control.journal.load().isEmpty)
    }

    @Test func changedPlanWhileStandardActivatesCannotRestoreThePreviousPlansSwitch() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = PreferenceContainer.controlCenter(home: "/nonexistent")
        let prefs = InMemoryPreferences([container: ["showSiri": .bool(true)]])
        let control = fixture(directory: directory, preferences: prefs)
        _ = try control.reconcileAppleItems(hiding: [.siri])
        let assessment = AppleHandoffAssessment()
        let mechanism = handoff(control, assessment: assessment)
        defer { mechanism.stopHiding() }
        assessment.duringActivation = { [weak mechanism] in mechanism?.invalidateLeftoverReplayPlan() }
        let stale = HidingPlan.make(assignment: [siri: .visible, "com.apple.MenuBarAgent:com.apple.menuextra.wifi": .hidden], revealed: nil)
        #expect(await mechanism.apply(stale, presenting: []) == .superseded)
        #expect(prefs.writeCount == 1)
        #expect(try control.journal.load().appleHides[.siri]?.confirmed == true)
        assessment.duringActivation = nil
        // A second stale operation has already taken the journal lock and read the
        // switch when the layout changes. It must recheck before setting anything.
        let revision = mechanism.leftoverReplay.appleRevision
        prefs.afterRead = { _, key in
            if key == "showSiri" { revision.withLock { $0 &+= 1 } }
        }
        #expect(await mechanism.apply(HidingPlan(), presenting: []) == .superseded)
        #expect(prefs.writeCount == 1)
        #expect(try control.journal.load().appleHides[.siri]?.confirmed == true)
        prefs.afterRead = nil
        _ = await mechanism.apply(HidingPlan(), presenting: [])
        #expect(prefs.externalRead("showSiri", in: container) == .bool(true))
        #expect(try control.journal.load().isEmpty)
    }

    @Test func standardKeepsUncoveredSwitchesUntilAuthorizedRecovery() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = PreferenceContainer.controlCenter(home: "/nonexistent")
        let prefs = InMemoryPreferences([container: ["showSiri": .bool(true), "showTimeMachine": .bool(true)]])
        let control = fixture(directory: directory, preferences: prefs)
        _ = try control.reconcileAppleItems(hiding: [.siri, .timeMachine])
        let mechanism = handoff(control, assessment: AppleHandoffAssessment())
        defer { mechanism.stopHiding() }
        let plan = HidingPlan.make(assignment: [timeMachine: .alwaysHidden, alias: .hidden], revealed: nil)
        _ = await mechanism.apply(plan, presenting: [])
        #expect(mechanism.standard.hasReliableAssertion)
        #expect(prefs.externalRead("showSiri", in: container) == .bool(true))
        #expect(prefs.externalRead("showTimeMachine", in: container) == .bool(false))
        #expect(try Set(control.journal.load().appleHides.keys) == [.timeMachine])
        let recovery = MenuBarMechanism(testing: control, modeDefaults: Defaults.store)
        let report = await recovery.restorePerAppHides(only: [AppleMenuItems.recoveryID(.timeMachine)])
        #expect(report.restoredAppleItems == [.timeMachine])
        #expect(prefs.externalRead("showTimeMachine", in: container) == .bool(true))
        #expect(try control.journal.load().isEmpty)
    }

    @Test("A protected Input menu needs an explicit move after switching to Standard or turning off Apple items", arguments: [false, true])
    func recoveryNeedsAnUnlockedMove(perApp: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = PreferenceContainer.textInputMenu(home: "/nonexistent")
        let prefs = InMemoryPreferences([container: ["visible": .bool(true)]])
        let control = fixture(directory: directory, preferences: prefs)
        _ = try control.reconcileAppleItems(hiding: [.textInput])
        let mode: HidingBackendMode = perApp ? .perApp : .standard
        Defaults.store.set(mode.rawValue, forKey: MenuBarMechanism.modeDefaultsKey)
        Defaults.set(perApp, forKey: .enableNativeAppHiding)
        Defaults.set(false, forKey: .enablePerAppAppleItems)
        let mechanism = handoff(control, assessment: AppleHandoffAssessment())
        defer { mechanism.stopHiding() }
        let context = AppleLockContext()
        let oldAlias = "com.apple.MenuBarAgent:com.apple.menuextra.textinput"
        context.savedSectionOrder = [MenuBarSectionName.alwaysHidden.rawValue: [oldAlias], MenuBarSectionName.hidden.rawValue: [input]]
        let controller = RebrabSectionController(context: context, hider: mechanism, defaults: Defaults.store, ownBundleIDs: [])
        let item = MenuBarItem(
            tag: MenuBarItemTag(namespace: .textInputMenuAgent, title: "Item-0", instanceIndex: 0),
            windowID: 25, ownerPID: 82, sourcePID: 82, bounds: CGRect(x: 80, y: 0, width: 20, height: 24), title: "Input menu", isOnScreen: true
        )
        controller.retained[input] = item
        await controller.applyNow()
        #expect(controller.withdrawnAppleIdentifiers == [input, oldAlias])
        let published = MenuBarItemCache(displayID: 1).rebucketedLive(
            backend: RebrabMenuBarBackend(), hider: controller, allowsAlwaysHidden: true,
            running: RunningApplicationSnapshot(processIDs: [], bundleIdentifiers: [])
        )
        let tile = try #require(published[.alwaysHidden].first)
        #expect(RebrabSectionController.isOwnerless(tile))
        #expect(LayoutItemVisibility.lockReason(for: tile, in: .alwaysHidden, experimentalSystemItemHiding: false) == nil)
        #expect(RebrabMenuBarBackend().canAssign(tile, to: .visible, experimentalSystemItemHiding: false))
        #expect(!controller.setSection(.visible, identifier: input))
        context.granted = [input]
        controller.presenting = [input]
        await controller.applyNow()
        context.lockedSections = []
        controller.revealedSubject.send(.alwaysHidden)
        await controller.applyNow()
        controller.bridgingClock = true
        await controller.applyNow()
        #expect(prefs.writeCount == 1)
        #expect(prefs.externalRead("visible", in: container) == .bool(false))
        #expect(try control.journal.load().appleHides[.textInput]?.confirmed == true)

        controller.bridgingClock = false
        controller.presenting = []
        controller.revealedSubject.send(nil)
        #expect(controller.setSection(.visible, identifier: input))
        await controller.applyNow()
        #expect(controller.authoredSection(for: oldAlias) == .visible)
        #expect(controller.withdrawnAppleIdentifiers.isEmpty)
        #expect(prefs.externalRead("visible", in: container) == .bool(true))
        #expect(try control.journal.load().isEmpty)
    }

    @Test func optOutProtectsOnlyTheConfiguredSectionDuringAWholeBarGrant() {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        Defaults.store.set(HidingBackendMode.perApp.rawValue, forKey: MenuBarMechanism.modeDefaultsKey)
        Defaults.set(true, forKey: .enableNativeAppHiding)
        Defaults.set(false, forKey: .enablePerAppAppleItems)
        let mechanism = handoff(fixture(directory: directory, preferences: InMemoryPreferences()), assessment: AppleHandoffAssessment())
        let context = AppleLockContext()
        context.savedSectionOrder = [MenuBarSectionName.hidden.rawValue: [siri], MenuBarSectionName.alwaysHidden.rawValue: [input]]
        context.lockedSections = []
        let controller = RebrabSectionController(context: context, hider: mechanism, defaults: Defaults.store, ownBundleIDs: [])
        controller.revealedSubject.send(.alwaysHidden)
        #expect(controller.currentPlan().protectedAppleItems == [.textInput])
        context.configuredRevealLocks = []
        #expect(controller.currentPlan().protectedAppleItems.isEmpty)
    }

    @Test func mixedAliasesStayLockedUntilAGrantEvenAcrossConsentScopeAndStandDown() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = PreferenceContainer.controlCenter(home: "/nonexistent")
        let prefs = InMemoryPreferences([container: ["showSiri": .bool(true)]])
        let control = fixture(directory: directory, preferences: prefs)
        _ = try control.reconcileAppleItems(hiding: [.siri])
        Defaults.store.set(HidingBackendMode.perApp.rawValue, forKey: MenuBarMechanism.modeDefaultsKey)
        Defaults.set(true, forKey: .enableNativeAppHiding)
        let mechanism = handoff(control, assessment: AppleHandoffAssessment())
        let context = AppleLockContext()
        context.savedSectionOrder = [MenuBarSectionName.hidden.rawValue: [siri], MenuBarSectionName.alwaysHidden.rawValue: [alias]]
        let controller = RebrabSectionController(context: context, hider: mechanism, defaults: Defaults.store, ownBundleIDs: [])
        controller.revealedSubject.send(.hidden)
        controller.presenting = [siri]
        #expect(RevealLockOwners.needsGrant(siri, in: controller.sectionAssignment, locked: [.alwaysHidden]))
        #expect(controller.unlockedPresenting.isEmpty)
        let locked = controller.currentPlan()
        #expect(locked.appleItems.requested == [.siri])
        #expect(locked.protectedAppleItems == [.siri])
        _ = await mechanism.apply(locked, presenting: [])
        #expect(prefs.writeCount == 1)
        Defaults.set(true, forKey: .enablePerAppAppleItems)
        _ = await mechanism.apply(locked, presenting: [])
        #expect(prefs.writeCount == 1)
        context.granted = [siri]
        let opened = controller.currentPlan()
        #expect(opened.appleItems.requested.isEmpty && opened.protectedAppleItems.isEmpty)
        await TestingWriteScope.$locations.withValue(["test.fixture"]) {
            _ = await mechanism.apply(opened, presenting: [])
        }
        mechanism.standDown(because: "test")
        _ = await mechanism.apply(opened, presenting: [])
        #expect(prefs.externalRead("showSiri", in: container) == .bool(false))
        #expect(try control.journal.load().appleHides[.siri]?.confirmed == true)
        mechanism.resume()
        _ = await mechanism.apply(opened, presenting: [])
        #expect(prefs.externalRead("showSiri", in: container) == .bool(true))
        #expect(try control.journal.load().isEmpty)
        context.granted = []
        _ = await mechanism.apply(controller.currentPlan(), presenting: [])
        #expect(prefs.externalRead("showSiri", in: container) == .bool(false))
    }

    @Test func aRehostedAppleItemStaysInTheLockedBucketAndAnExplicitVisibleAliasVetoesAHide() {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let control = fixture(directory: directory, preferences: InMemoryPreferences())
        let mechanism = MenuBarMechanism(testing: control, modeDefaults: Defaults.store)
        let context = AppleLockContext()
        context.savedSectionOrder = [MenuBarSectionName.alwaysHidden.rawValue: [alias]]
        let controller = RebrabSectionController(context: context, hider: mechanism, defaults: Defaults.store, ownBundleIDs: [])
        let old = MenuBarItem(
            tag: MenuBarItemTag(namespace: .menuBarAgent, title: "com.apple.menuextra.siri", instanceIndex: 0),
            windowID: 20, ownerPID: 81, sourcePID: 81, bounds: .zero, title: "Siri", isOnScreen: true
        )
        let live = MenuBarItem(tag: .siri, windowID: 21, ownerPID: 82, sourcePID: 82, bounds: .zero, title: "Siri", isOnScreen: true)
        controller.retained[alias] = old
        var cache = MenuBarItemCache(displayID: 1)
        cache[.visible] = [live]
        let result = RebrabMenuBarBackend().rebucket(cache, hider: controller, allowsAlwaysHidden: true)
        #expect(result[.visible].isEmpty && result[.alwaysHidden] == [live])
        #expect(controller.section(for: live) == .alwaysHidden)
        #expect(RevealLockOwners.needsGrant(siri, in: controller.sectionAssignment, locked: [.alwaysHidden]))
        var protected = AppleItemPlan()
        let assignment: [String: MenuBarSectionName] = [siri: .visible, alias: .alwaysHidden]
        #expect(protected.protect(assignment: assignment, locked: [.alwaysHidden], opened: []).isEmpty)
        #expect(protected.requested.isEmpty)
        #expect(AppleMenuItems.section(for: siri, in: assignment) == .visible)
    }
}

extension AppleMenuItemsTests {
    private func extra(_ tag: MenuBarItemTag) -> MenuBarItem {
        MenuBarItem(
            tag: tag, windowID: 36, ownerPID: 951, sourcePID: 951,
            bounds: CGRect(x: 204, y: 0, width: 26, height: 24), title: tag.title, isOnScreen: true
        )
    }

    @Test func standardRequiresConsentAndNeverAddressesSystemUIServerAsOneApp() {
        let options = LayoutSettings()
        let backend = RebrabMenuBarBackend()
        let unknown = extra(MenuBarItemTag(namespace: .systemUIServer, title: "Item-0", instanceIndex: 0))
        let vpn = extra(MenuBarItemTag(namespace: .systemUIServer, title: "com.apple.menuextra.vpn", instanceIndex: 0))
        let original = extra(.timeMachine)
        let assignment: [String: MenuBarSectionName] = [timeMachine: .hidden, siri: .hidden, vpn.uniqueIdentifier: .hidden, unknown.uniqueIdentifier: .hidden]
        let before = HidingPlan.make(assignment: assignment, revealed: nil)
        #expect(before.isEmpty && before.hiddenApps.isEmpty)
        #expect(!options.enableStandardAppleItems)
        #expect(!backend.canAssign(original, to: .hidden, experimentalSystemItemHiding: true))
        options.enableStandardAppleItems = true
        #expect(AppleMenuItems.hasStandardConsent && !AppleMenuItems.hasConsent)
        #expect(backend.canAssign(original, to: .hidden, experimentalSystemItemHiding: true))
        #expect(backend.canAssign(extra(.siri), to: .hidden, experimentalSystemItemHiding: true))
        #expect(!backend.canAssign(unknown, to: .hidden, experimentalSystemItemHiding: true))
        #expect(!backend.canAssign(vpn, to: .hidden, experimentalSystemItemHiding: true))
        let plan = HidingPlan.make(assignment: assignment, revealed: nil, standardAppleItems: true)
        #expect(plan.appleItems.requested == [.siri, .timeMachine])
        #expect(plan.hiddenApps.isEmpty && plan.hiddenSystemTitles.isEmpty)
        #expect(plan.concealedIdentifiers == [siri, timeMachine])
        let scoped = TestingWriteScope.scoped(plan, scope: ["example.app"], executableName: { _ in nil })
        #expect(scoped.isEmpty && !scoped.standardAppleItems)
    }

    @Test func standardRevealsAndRehidesTheOriginalThenRestoresOnlyItsSwitchesAtExit() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = PreferenceContainer.controlCenter(home: "/nonexistent")
        let prefs = InMemoryPreferences([container: ["showSiri": .bool(true), "showTimeMachine": .bool(true), "showVPN": .bool(true)]])
        let control = fixture(directory: directory, preferences: prefs)
        let assessment = AppleHandoffAssessment()
        let mechanism = handoff(control, assessment: assessment)
        defer { mechanism.stopHiding() }
        Defaults.set(true, forKey: .enableStandardAppleItems)
        let context = AppleLockContext()
        let weather = extra(MenuBarItemTag(namespace: .weather, title: "Item-0", instanceIndex: 0))
        let vpn = extra(MenuBarItemTag(namespace: .systemUIServer, title: "com.apple.menuextra.vpn", instanceIndex: 0))
        context.savedSectionOrder = [
            MenuBarSectionName.hidden.rawValue: [timeMachine, siri, weather.canonicalIdentifier],
            MenuBarSectionName.visible.rawValue: [vpn.canonicalIdentifier],
        ]
        context.liveItems = [extra(.timeMachine), extra(.siri), weather, vpn]
        let controller = RebrabSectionController(context: context, hider: mechanism, defaults: Defaults.store, ownBundleIDs: [])
        // The public cache still contains the old retained tiles, but the walk
        // has only seen VPN. No switch may be written from that cache alone.
        controller.noteAppleWalk([vpn])
        await controller.applyNow()
        #expect(prefs.writeCount == 0)
        controller.noteAppleWalk(context.liveItems)
        controller.reconcileAppleArrivals(context.liveItems)
        await controller.applyNow()
        #expect(controller.appliedPlan.appleItems.requested == [.siri, .weather, .timeMachine])
        #expect(!assessment.isActive)
        #expect(controller.isRestrictionApplied)
        #expect(!controller.shouldBridgeClockActivation)
        #expect(!controller.beginClockActivationBridge(scope: .global))
        #expect(prefs.externalRead("showVPN", in: container) == .bool(true))
        #expect(prefs.writeCount == 3)
        context.liveItems = [vpn]
        controller.noteAppleWalk(context.liveItems)
        let tile = try #require(controller.snapshot(for: timeMachine))
        #expect(RebrabSectionController.isOwnerless(tile))
        let first = controller.beginTemporaryItemReveal(timeMachine)
        let second = controller.beginTemporaryItemReveal(timeMachine)
        await controller.applyNow()
        #expect(!controller.withdrawnAppleIdentifiers.contains(timeMachine))
        #expect(prefs.externalRead("showTimeMachine", in: container) == .bool(true))
        #expect(prefs.externalRead("showSiri", in: container) == .bool(false))
        #expect(prefs.externalRead("showWeather", in: container) == .bool(false))
        controller.endTemporaryItemReveal(timeMachine, token: first)
        await controller.applyNow()
        #expect(prefs.externalRead("showTimeMachine", in: container) == .bool(true))
        controller.endTemporaryItemReveal(timeMachine, token: second)
        await controller.applyNow()
        #expect(prefs.externalRead("showTimeMachine", in: container) == .bool(false))
        #expect(controller.setSection(.visible, identifier: timeMachine))
        #expect(controller.setSection(.visible, identifier: siri))
        await controller.applyNow()
        #expect(prefs.externalRead("showSiri", in: container) == .bool(true))
        #expect(prefs.externalRead("showTimeMachine", in: container) == .bool(true))
        #expect(prefs.externalRead("showWeather", in: container) == .bool(false))
        #expect(prefs.externalRead("showVPN", in: container) == .bool(true))
        await controller.finishPresentationsForExit()
        #expect(prefs.externalRead("showWeather", in: container) == nil)
        #expect(try control.journal.load().isEmpty)
        await controller.applyNow()
        #expect(prefs.externalRead("showWeather", in: container) == nil)
    }

    @Test("A Clock lift suspends only the assertion and keeps open items, switch evidence and locks")
    func clockWithApplePresentations() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = PreferenceContainer.controlCenter(home: "/nonexistent")
        let prefs = InMemoryPreferences([container: ["showSiri": .bool(true)]])
        let control = fixture(directory: directory, preferences: prefs)
        let assessment = AppleHandoffAssessment()
        let mechanism = handoff(control, assessment: assessment)
        defer { mechanism.stopHiding() }
        Defaults.set(true, forKey: .enableStandardAppleItems)
        let context = AppleLockContext()
        let weather = extra(MenuBarItemTag(namespace: .weather, title: "Item-0", instanceIndex: 0))
        let key = weather.canonicalIdentifier
        context.savedSectionOrder = [
            MenuBarSectionName.hidden.rawValue: [key, "com.fx:FX"],
            MenuBarSectionName.alwaysHidden.rawValue: [siri],
        ]
        context.liveItems = [extra(.siri), weather]
        let controller = RebrabSectionController(context: context, hider: mechanism, defaults: Defaults.store, ownBundleIDs: [])
        controller.noteAppleWalk(context.liveItems)
        await controller.applyNow()
        #expect(!assessment.isActive && !controller.shouldBridgeClockActivation)
        #expect(controller.appliedPlan.hiddenApps == ["com.fx"])
        mechanism.standard.runningBundleIDs = { ["com.fx"] }
        mechanism.standard.allRunningBundleIDs = { ["com.fx"] }
        controller.noteAppleWalk([])
        context.liveItems = []
        let token = controller.beginTemporaryItemReveal(key)
        await controller.applyNow()
        #expect(assessment.isActive && controller.shouldBridgeClockActivation)
        #expect(prefs.externalRead("showWeather", in: container) == nil)
        let writes = prefs.writeCount
        #expect(controller.beginClockActivationBridge(scope: .global))
        #expect(!controller.isReadyForClockReplay)
        await controller.applyNow()
        #expect(controller.isReadyForClockReplay && !assessment.isActive)
        #expect(controller.appliedPlan.concealedIdentifiers == [siri])
        #expect(controller.appliedPlan.configuredAppleLocks == [.siri])
        #expect(controller.currentPlan(ignoreClockBridge: true).hiddenApps == ["com.fx"])
        #expect(mechanism.leftoverReplay.verifiedStandardItems == [.siri, .weather])
        #expect(prefs.writeCount == writes)
        controller.endClockActivationBridge()
        await controller.applyNow()
        #expect(assessment.isActive && !controller.isReadyForClockReplay)
        #expect(controller.presenting == [key])
        #expect(prefs.writeCount == writes)
        controller.endTemporaryItemReveal(key, token: token)
        await controller.applyNow()
        #expect(prefs.externalRead("showWeather", in: container) == .bool(false))
        #expect(prefs.externalRead("showSiri", in: container) == .bool(false))
        #expect(prefs.writeCount == writes + 1)
        await controller.finishPresentationsForExit()
        #expect(try control.journal.load().isEmpty)
    }

    @Test("A sole presented owner can keep an otherwise empty assertion alive")
    func clockWhilePresentingLastOwner() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let prefs = InMemoryPreferences([:])
        let assessment = AppleHandoffAssessment()
        let mechanism = handoff(fixture(directory: directory, preferences: prefs), assessment: assessment)
        defer { mechanism.stopHiding() }
        mechanism.standard.runningBundleIDs = { ["com.fx"] }
        mechanism.standard.allRunningBundleIDs = { ["com.fx"] }
        let context = AppleLockContext()
        context.savedSectionOrder = [MenuBarSectionName.hidden.rawValue: ["com.fx:FX"]]
        let controller = RebrabSectionController(context: context, hider: mechanism, defaults: Defaults.store, ownBundleIDs: [])
        await controller.applyNow()
        let token = controller.beginTemporaryItemReveal("com.fx:FX")
        await controller.applyNow()
        #expect(assessment.isActive && controller.appliedPlan.isEmpty)
        #expect(controller.beginClockActivationBridge(scope: .global))
        await controller.applyNow()
        #expect(!assessment.isActive && controller.isReadyForClockReplay)
        controller.endTemporaryItemReveal("com.fx:FX", token: token)
        await controller.applyNow()
        #expect(!assessment.isActive && controller.presenting.isEmpty)
        controller.endClockActivationBridge()
        await controller.applyNow()
        #expect(assessment.isActive && controller.appliedPlan.hiddenApps == ["com.fx"])
        #expect(prefs.writeCount == 0)
    }

    @Test func standardOptOutHonorsAConfiguredLockAndQuitLeavesPerAppEntriesAlone() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let container = PreferenceContainer.controlCenter(home: "/nonexistent")
        let prefs = InMemoryPreferences([container: ["showSiri": .bool(true), "showTimeMachine": .bool(true), "showVPN": .bool(true)]])
        let control = fixture(directory: directory, preferences: prefs)
        _ = try control.reconcileAppleItems(hiding: [.vpn])
        let mechanism = handoff(control, assessment: AppleHandoffAssessment())
        defer { mechanism.stopHiding() }
        Defaults.set(true, forKey: .enableStandardAppleItems)
        let context = AppleLockContext()
        let vpn = "com.apple.systemuiserver:com.apple.menuextra.vpn"
        context.savedSectionOrder = [MenuBarSectionName.hidden.rawValue: [siri], MenuBarSectionName.alwaysHidden.rawValue: [timeMachine, vpn]]
        context.liveItems = [extra(.timeMachine), extra(.siri)]
        let controller = RebrabSectionController(context: context, hider: mechanism, defaults: Defaults.store, ownBundleIDs: [])
        await controller.applyNow()
        let token = controller.beginTemporaryItemReveal(timeMachine)
        await controller.applyNow()
        #expect(prefs.externalRead("showTimeMachine", in: container) == .bool(false))
        Defaults.set(false, forKey: .enableStandardAppleItems)
        context.lockedSections = []
        await controller.applyNow()
        #expect(prefs.externalRead("showSiri", in: container) == .bool(true))
        #expect(prefs.externalRead("showTimeMachine", in: container) == .bool(false))
        #expect(prefs.externalRead("showVPN", in: container) == .bool(false))
        controller.endTemporaryItemReveal(timeMachine, token: token)
        await controller.finishPresentationsForExit()
        #expect(prefs.externalRead("showTimeMachine", in: container) == .bool(true))
        #expect(prefs.externalRead("showVPN", in: container) == .bool(false))
        #expect(try Set(control.journal.load().appleHides.keys) == [.vpn])
    }
}
