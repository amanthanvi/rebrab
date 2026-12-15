//
//  ZenDeputyReviewFixTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import Foundation
import MenuBarModel
import os
import Testing
@testable import Thaw

/// MB-REV-016b, after review (R444): an Allow that crosses Zen's start is void, the production press wiring refuses an
/// external press before Touch ID, the Zen HUD is rate-limited, and Always Show waits for a drag Zen's end waits for.
@MainActor
@Suite("Zen Mode stands the menu bar deputy down: review fixes", .serialized, .scratchDefaults)
struct ZenDeputyReviewFixTests {
    /// The sections hold their app state weakly: the test keeps each one alive.
    @MainActor
    final class Keep {
        var states: [AppState] = []
    }

    /// Zen as the stand-ins read it, which a dialog's stand-in can turn on.
    @MainActor
    final class ZenFlag {
        var isOn = false
    }

    private let keep = Keep()
    private let script = RevealLockScript()
    private let clock = RevealLockClock()

    /// An app state whose sections run against a recording controller; hidden names the sections that are hidden.
    private func make(hidden: Set<MenuBarSectionName> = Set(MenuBarSectionName.allCases)) -> (AppState, RecordingSectionController) {
        let appState = AppState()
        keep.states.append(appState)
        let controller = RecordingSectionController()
        controller.hiddenSections = hidden
        appState.menuBarManager.sectionController = controller
        appState.menuBarManager.appState = appState
        appState.itemManager.appState = appState
        for section in appState.menuBarManager.sections {
            section.attachForTesting(appState)
        }
        return (appState, controller)
    }

    private func inline(_ body: () -> Void) {
        let capacity = RevealCapacity(available: 4000, answer: .inactive, nativeOverflow: false)
        MenuBarSection.$capacityForTesting.withValue(capacity) {
            MenuBarSection.$rebrabBarForTesting.withValue({ _ in /* Not drawn. */ }) {
                body()
            }
        }
    }

    private static let bundle = "com.example.zenfix"

    private static func item(_ title: String, window: CGWindowID) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(bundle), title: title, windowID: window, instanceIndex: 0),
            windowID: window,
            ownerPID: 7471,
            sourcePID: 7471,
            bounds: CGRect(x: 900, y: 2, width: 28, height: 24),
            title: title,
            isOnScreen: true
        )
    }

    /// A Hidden item behind a lock on Hidden, with the gate the app's manager uses.
    private func lockedWorld() throws -> (AppState, RevealGate, MenuBarItem) {
        let (appState, controller) = make()
        let item = Self.item("Locked", window: 741)
        let defaults = try RevealLockFixture.defaults()
        let gate = RevealLockFixture.gate(script, clock, defaults, locking: [.hidden])
        appState.menuBarManager.revealGate = gate
        gate.attach(appState.menuBarManager)
        controller.itemSections[item.uniqueIdentifier] = .hidden
        appState.itemManager.itemCache[.hidden] = [item]
        RevealLockFixture.assign([item.uniqueIdentifier: .hidden], in: defaults)
        return (appState, gate, item)
    }

    // MARK: F1, an Allow that crosses Zen's start

    private static func query(identifier: String? = nil, callback: String? = nil) -> SettingsURILauncherQuery {
        SettingsURILauncherQuery(identifier: identifier, callback: callback, broadcast: false, requestId: nil, move: nil)
    }

    private static let activate = SettingsURIRequest(route: .launcher(.activateItem, query(identifier: "com.example.x:Item-0")))
    private static let list = SettingsURIRequest(route: .launcher(.listItems, query(callback: "launcher://list")))

    private static let who = SettingsURIApprovalGateTests.sender("com.example.launcher", team: nil, hash: "aa")

    private static func isZenStop(_ admission: SettingsURIHandler.Admission) -> Bool {
        if case let .stop(reason, code) = admission { return reason == SettingsURIHandler.zenRefusal && code == .zenActive }
        return false
    }

    private func admit(_ request: SettingsURIRequest, _ grants: SettingsURIDeputyGrants, zen: ZenFlag, startsZen: Bool) -> SettingsURIHandler.Admission {
        SettingsURIHandler.admit(
            request, identity: Self.who, builtInTrust: { _ in false }, ownBundleID: "com.amanthanvi.rebrab", isZenModeActive: { zen.isOn },
            prompt: { _ in false }, deputyGrants: grants, askDeputy: { _, _ in
                if startsZen { zen.isOn = true }
                return true
            }
        )
    }

    @Test("An Allow given after Zen started while the Menu Bar Access dialog was up is void and keeps no grant")
    func allowAcrossZenStartIsVoid() {
        for request in [Self.list, Self.activate] {
            let grants = SettingsURIDeputyGrants()
            let zen = ZenFlag()
            #expect(Self.isZenStop(admit(request, grants, zen: zen, startsZen: true)), "\(request.route)")
            #expect(grants.count == 0)
            // Positive control: with Zen still off, the same Allow runs and is kept.
            #expect(admit(request, grants, zen: ZenFlag(), startsZen: false) == .run)
            #expect(grants.count == 1)
        }
    }

    @Test("The intents: an Allow that crosses Zen's start is void and keeps no yes")
    func intentAllowAcrossZenStartIsVoid() {
        let grants = SettingsURIDeputyGrants()
        let zen = ZenFlag()
        let crossed = IntentDeputy.admit(.read, grants: grants, session: .open, isZenModeActive: { zen.isOn }) {
            zen.isOn = true
            return true
        }
        #expect(Self.isZenStop(crossed))
        #expect(grants.intentsCount == 0)
        let calm = IntentDeputy.admit(.read, grants: grants, session: .open, isZenModeActive: { false }) { true }
        #expect(calm == .run, "positive control")
        #expect(grants.intentsCount == 1)
    }

    @Test("The intents' dialog closes when Zen starts, and an Allow from it answers no")
    func intentDialogClosesForZen() throws {
        let session = try #require(SettingsURIApprovalGate.ownAuditSession)
        for startsZen in [true, false] {
            let gate = SettingsURIApprovalGateTests.gate(SettingsURIApprovalGateTests.Clock(), session: session)
            let zen = ZenFlag()
            var closedForZen = false
            let allowed = IntentDeputy.ask(gate: gate, grants: SettingsURIDeputyGrants(), session: .open, isZenModeActive: { zen.isOn }) { _, _, shouldClose in
                SettingsURIApprovalAlert.endedByQuit = false
                if startsZen { zen.isOn = true }
                closedForZen = shouldClose()
                return .allow
            }
            #expect(closedForZen == startsZen)
            #expect(allowed == !startsZen)
        }
    }

    // MARK: F2, the production press wiring

    /// Runs body with every press sink a stand-in that counts what reaches it and submits nothing.
    private func quietly<T>(_ submitted: ZenCounter, _ body: () async -> T) async throws -> T {
        let learnedSuiteName = "ZenDeputyReviewFix-\(UUID().uuidString)"
        let learned = try #require(UserDefaults(suiteName: learnedSuiteName))
        defer { learned.removePersistentDomain(forName: learnedSuiteName) }
        let quietPointer = MenuBarItemManager.SyntheticPointerHook(warp: { _ in }, hide: {}, show: {}, settle: {})
        let noHitHooks = MenuBarItemDirectPresser.DirectPressHooks(isTrusted: { true }, hitElement: { _ in nil })
        let emptyReader = ClickBoundsRead.TestReader(
            ownApp: { _ in [] },
            everyApp: { [] },
            drawnBar: { nil },
            displays: { [CGRect(x: 0, y: 0, width: 1440, height: 900)] }
        )
        return await ConcealedPress.$learnedOpenMethodsSuiteName.withValue(learnedSuiteName) {
            await ClickBoundsRead.$testReader.withValue(emptyReader) {
                await MenuBarItemDirectPresser.$testHooks.withValue(noHitHooks) {
                    await MenuBarItemManager.$syntheticPointerOverride.withValue(quietPointer) {
                        await MenuBarItemManager.$sessionEventPostOverride.withValue({ [posts = submitted.posts] _ in posts.withLock { $0 += 1 } }) {
                            await MenuBarItemManager.$eventContinuationRunnerOverride.withValue({ _, _ in }) {
                                await ConcealedPress.$activeMenuBarDisplayID.withValue({ 77 }) {
                                    await ConcealedPress.$ownerMenuWindowIDs.withValue({ _ in [] }) {
                                        await ConcealedPress.$checkAnyMenuOpen.withValue({ false }) {
                                            await ConcealedPress.$waitForDrawn.withValue({ _ in true }) {
                                                await ConcealedPress.$ownOutcome.withValue({ _, _ in submitted.presses += 1; return .notDispatched }) {
                                                    await ConcealedPress.$hostedOutcome.withValue({ _, _ in submitted.presses += 1; return .notDispatched }) {
                                                        await ConcealedPress.$showMenuOutcome.withValue({ _, _, _ in submitted.presses += 1; return .notDispatched }) {
                                                            await body()
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @Test("During Zen an external click of a locked Hidden item fails before Touch ID and submits nothing; an interactive one asks")
    func externalClickRefusedBeforeTouchID() async throws {
        let (appState, gate, item) = try lockedWorld()
        appState.menuBarManager.activateZenMode()
        defer { appState.menuBarManager.deactivateZenMode(dragging: false) }
        let submitted = ZenCounter()
        let outcome = try await quietly(submitted) {
            await appState.itemManager.clickConcealedItem(item: item, with: .left, on: 77, trigger: .external)
        }
        #expect(outcome == .activationFailed)
        #expect(script.asked == 0, "refused before Touch ID or the password is asked")
        #expect(submitted.count == 0, "nothing reaches a press sink")
        #expect(gate.itemGrants.isEmpty)
        // Positive control: the same click from Rebrab's own UI reaches admission and asks.
        _ = try await quietly(submitted) {
            await appState.itemManager.clickConcealedItem(item: item, with: .left, on: 77, trigger: .interactive)
        }
        #expect(script.asked == 1)
    }

    @Test("The live launcher environment refuses, during Zen, an item not on show")
    func liveEnvironmentZenRefuses() {
        let (appState, controller) = make()
        let hidden = Self.item("Hidden", window: 742), shown = Self.item("Shown", window: 743)
        appState.itemManager.itemCache[.hidden] = [hidden]
        appState.itemManager.itemCache[.visible] = [shown]
        controller.itemSections[hidden.uniqueIdentifier] = .hidden
        controller.itemSections[shown.uniqueIdentifier] = .visible
        let environment = SettingsURIHandler.LauncherEnvironment(appState: appState)
        #expect(!environment.zenRefuses(hidden.uniqueIdentifier), "Zen off")
        appState.menuBarManager.activateZenMode()
        defer { appState.menuBarManager.deactivateZenMode(dragging: false) }
        #expect(environment.zenRefuses(hidden.uniqueIdentifier))
        #expect(!environment.zenRefuses(shown.uniqueIdentifier))
    }

    @Test("proxy-press with a lock on and Zen on: one Hidden candidate is refused before Touch ID and not pressed")
    func lockedProxyPressRefusedBeforeTouchID() async throws {
        let (appState, gate, item) = try lockedWorld()
        var pressed: [String?] = []
        appState.menuBarManager.activateZenMode()
        let refused = await AppDelegate.proxyPress(candidates: [item.uniqueIdentifier], bundle: Self.bundle, gate: gate) {
            pressed.append($0)
            return true
        }
        appState.menuBarManager.deactivateZenMode(dragging: false)
        #expect(!refused)
        #expect(pressed.isEmpty)
        #expect(script.asked == 0, "no Touch ID or password prompt")
        // Positive control: outside Zen the same press asks, then presses its one candidate.
        let allowed = await AppDelegate.proxyPress(candidates: [item.uniqueIdentifier], bundle: Self.bundle, gate: gate) {
            pressed.append($0)
            return true
        }
        #expect(allowed)
        #expect(script.asked == 1)
        #expect(pressed == [item.uniqueIdentifier])
    }

    // MARK: F3, the HUD's rate limit

    @Test("The Zen refusal HUD shows once per sender in 10 s; another sender gets its own")
    func hudOncePerSenderPerInterval() {
        var now = ContinuousClock.now
        var shown = 0
        let hud = ZenRefusalHUD(now: { now }, present: { shown += 1 })
        let first = SettingsURIApprovalGateTests.sender("com.example.loop", team: nil, hash: "aa")
        let other = SettingsURIApprovalGateTests.sender("com.example.other", team: "TEAMB00002", hash: nil)
        #expect(hud.show(for: first))
        #expect(!hud.show(for: first), "a repeat at once")
        now = now.advanced(by: .seconds(9))
        #expect(!hud.show(for: first), "a repeat within 10 s")
        #expect(hud.show(for: other))
        now = now.advanced(by: .seconds(1))
        #expect(hud.show(for: first), "10 s after the first")
        #expect(shown == 3)
    }

    // MARK: F5, the design's missing tests

    @Test("During Zen a kept press grant and a built-in sender still reach the press checks, with no dialog")
    func zenLetsGrantedAndBuiltInThrough() {
        let grants = SettingsURIDeputyGrants()
        var asked = 0
        func admit(_ who: SettingsURISender, zen: Bool, builtIn: Bool = false) -> SettingsURIHandler.Admission {
            SettingsURIHandler.admit(
                Self.activate, identity: who, builtInTrust: { _ in builtIn }, ownBundleID: "com.amanthanvi.rebrab", isZenModeActive: { zen },
                prompt: { _ in false }, deputyGrants: grants, askDeputy: { _, _ in asked += 1; return true }
            )
        }
        #expect(admit(Self.who, zen: false) == .run, "the press is allowed and kept")
        #expect(grants.allows(Self.who, .press))
        #expect(admit(Self.who, zen: true) == .run, "the kept press goes on to the press checks")
        let triggers = SettingsURIApprovalGateTests.sender("com.amanthanvi.rebrab.module.triggers", team: "TEAMA00001", hash: nil)
        #expect(admit(triggers, zen: true, builtIn: true) == .run)
        #expect(asked == 1)
    }

    @Test("While Zen's end waits for a drag, Always Show shows nothing on a sync or a display change; the drop shows it")
    func alwaysShowWaitsForTheDrop() {
        let (appState, controller) = make(hidden: [.alwaysHidden])
        let manager = appState.menuBarManager
        var reveals: [MenuBarSectionName?] = []
        let alwaysShow = AlwaysShowHiddenItemsController(
            activeDisplayID: { 1 },
            alwaysShow: { _ in true },
            usesThawBar: { _ in false },
            standsDownForZen: { [weak manager] in manager?.automaticRevealsHeldForZen == true },
            revealedSection: { nil },
            reveal: { reveals.append($0) },
            resetPresentation: {},
            replan: {}
        )
        manager.alwaysShowHiddenItemsController = alwaysShow
        defer { manager.alwaysShowHiddenItemsController = nil }
        let invalidations = PassthroughSubject<Void, Never>(), settlements = PassthroughSubject<EnvironmentChange, Never>()
        alwaysShow.holdDuringDisplayChanges(invalidations: invalidations, settlements: settlements)

        manager.activateZenMode()
        controller.hiddenSections = Set(MenuBarSectionName.allCases)
        manager.deactivateZenMode(dragging: true)
        manager.synchronizeAlwaysShowHiddenItems()
        invalidations.send(())
        settlements.send(.rearranged)
        alwaysShow.finishDisplayChange()
        #expect(reveals.isEmpty, "nothing reaches the bar under the drag")

        inline { manager.finishZenRestoreIfPending() }
        #expect(reveals == [.hidden], "Always Show comes back once, at the drop")
    }
}

/// Counts what reaches a stand-in: the press sinks on the main actor, and the session's event posts from any thread.
@MainActor
final class ZenCounter {
    var presses = 0
    let posts = OSAllocatedUnfairLock(initialState: 0)

    var count: Int {
        presses + posts.withLock { $0 }
    }
}
