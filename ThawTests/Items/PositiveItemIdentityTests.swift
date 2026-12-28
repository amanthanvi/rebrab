//
//  PositiveItemIdentityTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import ApplicationServices
@preconcurrency import CoreGraphics
import Foundation
import MenuBarControlCore
import MenuBarModel
import os.lock
import Testing
import ThawAXCore
@testable import Thaw

/// Positive item-identity verification across fresh reads, drawn-bar click frames,
/// own-app AX bars, MenuBarAgent hosted bars, stale 30-day record keys, and automatic
/// move guards (wringer 02#5, Carbon 4).
@MainActor
@Suite("Positive item identity", .serialized, .scratchDefaults)
struct PositiveItemIdentityTests {
    @MainActor
    private final class StubSectionHider: SectionHiding {
        var unavailableReason: String?
        var isPerApp: Bool { false }
        var perAppHidden: Set<String> { [] }
        var perAppUntracked: Set<String> { [] }
        var perAppChangedExternally: Set<String> { [] }
        func apply(_ plan: HidingPlan, presenting _: Set<String>) async -> HidingApplyOutcome { .applied(plan) }
        func userWantsHidden(_: Set<String>) {}
    }

    nonisolated private static let multiAppPID: pid_t = 8100
    nonisolated private static let singleAppPID: pid_t = 8200

    private static func item(
        bundle: String,
        title: String,
        pid: pid_t,
        windowID: CGWindowID = 100,
        x: CGFloat = 900,
        instanceIndex: Int = 0
    ) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(
                namespace: .string(bundle),
                title: title,
                windowID: windowID,
                instanceIndex: instanceIndex
            ),
            windowID: windowID,
            ownerPID: pid,
            sourcePID: pid,
            bounds: CGRect(x: x, y: 2, width: 28, height: 24),
            title: title,
            isOnScreen: x >= 0
        )
    }

    // MARK: Fresh item & generic synthetic windowID refusal (M11, Carbon 4)

    @Test("Refuses sibling replacing a departed item in its slot, generic renumbering, and unseen sibling")
    func refusesSiblingReplacingItemInSlotAndUnseenSibling() async {
        // 1. Multi-item app with generic Item-0 / Item-1: Item-0 disappears, Item-1 shifts to Item-0
        // and inherits the exact same synthetic windowID and tag! Generic check must run BEFORE (windowID, tag).
        let item0 = Self.item(bundle: "com.example.multi", title: "Item-0", pid: Self.multiAppPID, windowID: 401, x: 900)
        let shiftedSibling = Self.item(bundle: "com.example.multi", title: "Item-0", pid: Self.multiAppPID, windowID: 401, x: 900)
        #expect(
            PositiveItemIdentity.matchFreshItem(
                for: item0,
                among: [shiftedSibling],
                hasKnownSiblings: true
            ) == nil
        )

        // 2. Named item A disappears and sibling B sits in A's exact slot -> refused.
        let itemA = Self.item(bundle: "com.example.multi", title: "Alpha", pid: Self.multiAppPID, windowID: 402, x: 900)
        let itemBAtASlot = Self.item(bundle: "com.example.multi", title: "Beta", pid: Self.multiAppPID, windowID: 403, x: 900)
        #expect(
            PositiveItemIdentity.matchFreshItem(
                for: itemA,
                among: [itemBAtASlot],
                hasKnownSiblings: false
            ) == nil
        )

        // 3. ClickBoundsRead.bounds (pressBounds) throws EventError.identityUnverified instead of clicking B.
        do {
            _ = try await ClickBoundsRead.bounds(
                for: itemA,
                hasKnownSiblings: true,
                ownApp: { _ in [itemBAtASlot] },
                everyApp: { [itemBAtASlot] }
            )
            Issue.record("Expected EventError.identityUnverified")
        } catch MenuBarItemManager.EventError.identityUnverified {
            // Expected refusal.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        // 3b. Opus B1 / Sol 4: two same-label or collapsed-metric items (e.g. Macs Fan Control "#°C"
        // or duplicate "Status" titles) where index 0 vanishes and index 1 renumbers to index 0 with
        // the EXACT same synthetic windowID and tag -> refused on fresh read AND synthetic right-click.
        let sensor0 = Self.item(bundle: "com.crystalidea.macsfancontrol", title: "45°C", pid: Self.multiAppPID, windowID: 601, x: 900, instanceIndex: 0)
        let sensor1 = Self.item(bundle: "com.crystalidea.macsfancontrol", title: "62°C", pid: Self.multiAppPID, windowID: 602, x: 932, instanceIndex: 1)
        let renumberedSurvivor = Self.item(bundle: "com.crystalidea.macsfancontrol", title: "45°C", pid: Self.multiAppPID, windowID: 601, x: 932, instanceIndex: 0)
        #expect(
            PositiveItemIdentity.matchFreshItem(
                for: sensor0,
                among: [renumberedSurvivor],
                hasKnownSiblings: true,
                hasDuplicateSiblingTitle: true
            ) == nil
        )
        let status0 = Self.item(bundle: "com.example.dup", title: "Status", pid: Self.multiAppPID, windowID: 701, x: 900, instanceIndex: 0)
        let status1 = Self.item(bundle: "com.example.dup", title: "Status", pid: Self.multiAppPID, windowID: 702, x: 932, instanceIndex: 1)
        let renumberedStatus = Self.item(bundle: "com.example.dup", title: "Status", pid: Self.multiAppPID, windowID: 701, x: 932, instanceIndex: 0)
        #expect(
            PositiveItemIdentity.matchFreshItem(
                for: status0,
                among: [renumberedStatus],
                hasKnownSiblings: true,
                hasDuplicateSiblingTitle: true
            ) == nil
        )
        do {
            _ = try await ClickBoundsRead.bounds(
                for: status0,
                hasKnownSiblings: true,
                hasDuplicateSiblingTitle: true,
                ownApp: { _ in [renumberedStatus] },
                everyApp: { [renumberedStatus] }
            )
            Issue.record("Expected EventError.identityUnverified for renumbered duplicate-title survivor")
        } catch MenuBarItemManager.EventError.identityUnverified {
            // Expected refusal.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        // Real synthetic right-click path: cached [sensor0, sensor1] gives siblingIdentityContext,
        // so ClickBoundsRead throws identityUnverified before spending budget or warping the pointer.
        let clickAppState = AppState()
        clickAppState.itemManager.appState = clickAppState
        clickAppState.itemManager.itemCache[.visible] = [sensor0, sensor1, status0, status1]
        let sensorContext = clickAppState.itemManager.siblingIdentityContext(for: sensor0)
        #expect(sensorContext.hasKnownSiblings)
        #expect(sensorContext.hasDuplicateSiblingTitle)
        let synthBudget = OSAllocatedUnfairLock(initialState: 0)
        let synthWarp = OSAllocatedUnfairLock(initialState: 0)
        let synthPosted = OSAllocatedUnfairLock(initialState: 0)
        let sensorReader = ClickBoundsRead.TestReader(
            ownApp: { _ in [renumberedSurvivor] },
            everyApp: { [renumberedSurvivor] },
            drawnBar: { nil },
            displays: { [CGRect(x: 0, y: 0, width: 1440, height: 900)] }
        )
        let sensorPointer = MenuBarItemManager.SyntheticPointerHook(
            warp: { _ in synthWarp.withLock { $0 += 1 } },
            hide: {},
            show: {},
            settle: {}
        )
        do {
            try await ClickBoundsRead.$testReader.withValue(sensorReader) {
                try await MenuBarItemManager.$syntheticBudgetOverride.withValue({
                    synthBudget.withLock { $0 += 1 }
                    return true
                }) {
                    try await MenuBarItemManager.$syntheticPointerOverride.withValue(sensorPointer) {
                        try await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in synthPosted.withLock { $0 += 1 } }) {
                            try await MenuBarItemManager.$eventContinuationRunnerOverride.withValue(
                                Self.makeSafeSyntheticRunner(manager: clickAppState.itemManager, postedCount: synthPosted)
                            ) {
                                try await clickAppState.itemManager.postClickEvents(
                                    item: sensor0,
                                    mouseButton: .right,
                                    modifiers: [],
                                    authorization: .unconstrained()
                                )
                            }
                        }
                    }
                }
            }
            Issue.record("Expected EventError.identityUnverified on synthetic right-click of renumbered survivor")
        } catch MenuBarItemManager.EventError.identityUnverified {
            // Expected refusal.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(synthBudget.withLock { $0 } == 0)
        #expect(synthWarp.withLock { $0 } == 0)
        #expect(synthPosted.withLock { $0 } == 0)

        // 4. Interactive vs external notice plumbing on identityUnverified.
        let appState = AppState()
        appState.itemManager.appState = appState
        let defaults = UserDefaults(suiteName: "PositiveItemIdentityTests-\(UUID().uuidString)") ?? .standard
        let controller = RebrabSectionController(
            context: nil,
            hider: StubSectionHider(),
            defaults: defaults,
            ownBundleIDs: []
        )
        controller.setSection(.hidden, item: itemA)
        controller.setSection(.hidden, item: itemBAtASlot)
        let notices = OSAllocatedUnfairLock<[String]>(initialState: [])
        var token: UInt64?
        var kept = false
        let interactiveOutcome = ConcealedPress.$identityNotice.withValue({ text in
            notices.withLock { $0.append(text) }
        }) {
            appState.itemManager.handleIdentityUnverified(
                for: itemA,
                isConcealed: true,
                authorization: .unconstrained(),
                controller: controller,
                revealToken: &token,
                keptManualReveal: &kept,
                trigger: .interactive
            )
        }
        #expect(interactiveOutcome == .identityUnverified)
        #expect(notices.withLock { $0.count } == 1)
        #expect(kept)

        let externalNotices = OSAllocatedUnfairLock<[String]>(initialState: [])
        var extToken: UInt64?
        var extKept = false
        let externalOutcome = ConcealedPress.$identityNotice.withValue({ text in
            externalNotices.withLock { $0.append(text) }
        }) {
            appState.itemManager.handleIdentityUnverified(
                for: itemA,
                isConcealed: true,
                authorization: .unconstrained(),
                controller: controller,
                revealToken: &extToken,
                keptManualReveal: &extKept,
                trigger: .external
            )
        }
        #expect(externalOutcome == .identityUnverified)
        #expect(externalNotices.withLock { $0.isEmpty }, "external triggers report identityUnverified without HUD toast")
    }

    // MARK: DrawnItemFrame multi-item substitution refusal (M11, Carbon 4)

    @Test("Multi-item app refuses DrawnItemFrame fallback when A is undrawn and B is drawn")
    func refusesDrawnFrameSubstitutionWhenMultiItemAIsUndrawnAndBIsDrawn() {
        let axFrameA = CGRect(x: 900, y: 2, width: 28, height: 24)
        let drawnFrameB = CGRect(x: 960, y: 2, width: 28, height: 24)
        let bar = [
            MenuBarAgentWindow.Entry(ownerPID: Self.multiAppPID, frame: drawnFrameB),
        ]

        // Multi-item app: A is not drawn, B is drawn elsewhere on the display -> MUST return nil, never axFrameA or drawnFrameB!
        #expect(
            DrawnItemFrame.drawnFrame(
                for: axFrameA,
                ownerPID: Self.multiAppPID,
                sourcePID: nil,
                in: bar,
                hasKnownSiblings: true
            ) == nil
        )
        #expect(
            DrawnItemFrame.clickFrame(
                for: axFrameA,
                ownerPID: Self.multiAppPID,
                sourcePID: nil,
                in: bar,
                hasKnownSiblings: true
            ) == nil
        )

        // When A itself is uniquely drawn near axFrameA, multi-item app succeeds.
        let barWithA = [
            MenuBarAgentWindow.Entry(ownerPID: Self.multiAppPID, frame: CGRect(x: 902, y: 2, width: 28, height: 24)),
            MenuBarAgentWindow.Entry(ownerPID: Self.multiAppPID, frame: drawnFrameB),
        ]
        #expect(
            DrawnItemFrame.clickFrame(
                for: axFrameA,
                ownerPID: Self.multiAppPID,
                sourcePID: nil,
                in: barWithA,
                hasKnownSiblings: true
            )?.minX == 902
        )
    }

    // MARK: AXStatusItemMatch, DirectPresser wiring, duplicate labels, and hosted multi-child refusal (M11, Carbon 4)

    @Test("Refuses AX bars with mismatched, unlabeled, or duplicate labels, real DirectPresser mismatches, and hosted multi-child or unlabeled named items")
    func refusesDirectHitTestAndHostedPressOnMismatchedOrDuplicateLabels() async {
        let itemA = Self.item(bundle: "com.example.multi", title: "Alpha", pid: Self.multiAppPID)
        let matchA = AXStatusItemMatch(item: itemA, hasKnownSiblings: true, hasDuplicateSiblingTitle: false)

        // Real MenuBarItemDirectPresser.press path driving the LIVE AXStatusItemMatch.matchesHitTestElement:
        // hit-test returns a confirmed same-PID sibling container whose label ("Beta") disagrees ->
        // refused with .identityUnverified and performPress count == 0.
        let directPerformCalls = OSAllocatedUnfairLock(initialState: 0)
        let directHooks = MenuBarItemDirectPresser.DirectPressHooks(
            isTrusted: { true },
            pressPoint: { _, _, _ in .point(CGPoint(x: 914, y: 14), hasKnownSiblings: true, hasDuplicateSiblingTitle: false) },
            hitElement: { _ in (AXUIElementCreateApplication(Self.multiAppPID), Self.multiAppPID) },
            inspectElement: { _ in
                AXStatusItemMatch.HitTestInspection(
                    isConfirmedContainer: true,
                    containerLabels: AXRawElementLabels(title: "Beta"),
                    leafLabels: nil,
                    barChildrenLabels: [AXRawElementLabels(title: "Alpha"), AXRawElementLabels(title: "Beta")],
                    containerBarIndex: 1
                )
            },
            performPress: { _, _, _, _, _ in
                directPerformCalls.withLock { $0 += 1 }
                return .opened(.itemChanged)
            }
        )
        let directOutcome = await MenuBarItemDirectPresser.$testHooks.withValue(directHooks) {
            await MenuBarItemDirectPresser.press(
                item: itemA,
                hasKnownSiblings: true,
                hasDuplicateSiblingTitle: false,
                authorization: .unconstrained()
            )
        }
        if case .refused(.identityUnverified) = directOutcome {
            // Expected refusal.
        } else {
            Issue.record("Expected DirectPresser.press to return .refused(.identityUnverified), got \(directOutcome)")
        }
        #expect(directPerformCalls.withLock { $0 } == 0)

        // Extras bar has only sibling B -> notFound.
        let onlyB = [AXRawElementLabels(title: "Beta")]
        #expect(matchA.selectUniqueIndex(in: onlyB) == .notFound)

        // Duplicate identical labels -> ambiguous (never picks first by geometry).
        let duplicateAlphas = [AXRawElementLabels(title: "Alpha"), AXRawElementLabels(title: "Alpha")]
        #expect(matchA.selectUniqueIndex(in: duplicateAlphas) == .ambiguous)

        // Multi-item collapsed dynamic metric (e.g. two "#°C" sensors) -> refused via hasDuplicateSiblingTitle.
        let sensor1 = Self.item(bundle: "com.crystalidea.macsfancontrol", title: "45°C", pid: Self.multiAppPID, windowID: 1, instanceIndex: 0)
        let sensor2 = Self.item(bundle: "com.crystalidea.macsfancontrol", title: "62°C", pid: Self.multiAppPID, windowID: 2, instanceIndex: 1)
        #expect(
            PositiveItemIdentity.hasDuplicateSiblingTitle(
                for: sensor1,
                liveItems: [sensor1, sensor2],
                pid: { $0.ownerPID }
            )
        )
        let duplicateMetricMatch = AXStatusItemMatch(
            item: sensor1,
            hasKnownSiblings: true,
            hasDuplicateSiblingTitle: true
        )
        #expect(duplicateMetricMatch.selectUniqueIndex(in: [AXRawElementLabels(title: "45°C")]) == .notFound)

        // Multi-item volatile-title app (e.g. Dato with two menu-bar clocks) -> refused in AXStatusItemMatch.
        let volatileItem = Self.item(bundle: "com.sindresorhus.Dato", title: "10:30", pid: Self.multiAppPID)
        let multiVolatileMatch = AXStatusItemMatch(item: volatileItem, hasKnownSiblings: true)
        #expect(multiVolatileMatch.selectUniqueIndex(in: [AXRawElementLabels(title: "10:31")]) == .notFound)

        // Hosted press refuses when MenuBarAgent lists >1 child for PID, label disagrees,
        // or a named target meets a wholly unlabeled sole hosted child (Sol 4).
        #expect(
            InProcessPressExecutor.verifyHostedChild(
                matchingChildrenCount: 2,
                labels: AXRawElementLabels(title: "Alpha"),
                match: matchA
            ) == .identityUnverified
        )
        let singleMatch = AXStatusItemMatch(item: itemA, hasKnownSiblings: false)
        #expect(
            InProcessPressExecutor.verifyHostedChild(
                matchingChildrenCount: 1,
                labels: AXRawElementLabels(title: "Beta"),
                match: singleMatch
            ) == .identityUnverified
        )
        #expect(
            InProcessPressExecutor.verifyHostedChild(
                matchingChildrenCount: 1,
                labels: AXRawElementLabels(),
                match: singleMatch
            ) == .identityUnverified,
            "named target must not press a wholly unlabeled hosted child"
        )
    }

    // MARK: Positive fixtures & stale 30-day record keys

    @Test("Named, single-item volatile, and single-item unnamed fixtures pass positive identity through dispatch")
    func positiveFixturesNamedVolatileAndUnnamedOpenThroughDispatch() async {
        // 1. Named item among siblings matches uniquely by canonical title / AXIdentifier.
        let named = Self.item(bundle: "com.example.multi", title: "Alerts", pid: Self.multiAppPID)
        let sibling = Self.item(bundle: "com.example.multi", title: "Status", pid: Self.multiAppPID, windowID: 101)
        #expect(
            PositiveItemIdentity.matchFreshItem(
                for: named,
                among: [sibling, named],
                hasKnownSiblings: true
            ) == named
        )
        let namedMatch = AXStatusItemMatch(item: named, hasKnownSiblings: true)
        #expect(
            namedMatch.selectUniqueIndex(in: [
                AXRawElementLabels(identifier: "Status"),
                AXRawElementLabels(identifier: "Alerts"),
            ]) == .matched(1)
        )

        // 2. Single-item volatile-title app (Dato) succeeds when it has no siblings.
        let datoOld = Self.item(bundle: "com.sindresorhus.Dato", title: "10:30", pid: Self.singleAppPID)
        let datoNew = Self.item(bundle: "com.sindresorhus.Dato", title: "10:31", pid: Self.singleAppPID)
        #expect(
            PositiveItemIdentity.matchFreshItem(
                for: datoOld,
                among: [datoNew],
                hasKnownSiblings: false
            ) == datoNew
        )
        let datoMatch = AXStatusItemMatch(item: datoOld, hasKnownSiblings: false)
        #expect(datoMatch.selectUniqueIndex(in: [AXRawElementLabels(title: "10:31")]) == .matched(0))

        // 3. Single-item unnamed Item-0 succeeds when no siblings exist and sole element is unnamed.
        let unnamed = Self.item(bundle: "com.example.solo", title: "Item-0", pid: Self.singleAppPID)
        let unnamedMatch = AXStatusItemMatch(item: unnamed, hasKnownSiblings: false)
        #expect(unnamedMatch.selectUniqueIndex(in: [AXRawElementLabels()]) == .matched(0))
        #expect(
            InProcessPressExecutor.verifyHostedChild(
                matchingChildrenCount: 1,
                labels: AXRawElementLabels(),
                match: unnamedMatch
            ) == nil
        )

        // 4. Exercise real concealed dispatch for all three positive fixtures.
        let appState = AppState()
        appState.itemManager.appState = appState
        let defaults = UserDefaults(suiteName: "PositiveDispatch-\(UUID().uuidString)") ?? .standard
        let controller = RebrabSectionController(
            context: nil,
            hider: StubSectionHider(),
            defaults: defaults,
            ownBundleIDs: []
        )
        appState.menuBarManager.sectionController = controller
        let fixtures = [named, datoOld, unnamed]
        appState.itemManager.itemCache[.hidden] = [sibling] + fixtures
        for fixture in fixtures {
            var token: UInt64?
            let dispatched = OSAllocatedUnfairLock(initialState: 0)
            let result = await ConcealedPress.$checkAnyMenuOpen.withValue({ false }) {
                await ConcealedPress.$waitForDrawn.withValue({ _ in true }) {
                    await ConcealedPress.$ownOutcome.withValue({ pressedItem, _ in
                        #expect(pressedItem.uniqueIdentifier == fixture.uniqueIdentifier)
                        dispatched.withLock { $0 += 1 }
                        return .delivered(reactionObserved: true)
                    }) {
                        await appState.itemManager.revealAndPressConcealedItemOutcome(
                            fixture,
                            method: .pressInPlace,
                            controller: controller,
                            wasOwnerless: false,
                            authorization: .unconstrained(),
                            revealToken: &token
                        )
                    }
                }
            }
            #expect(result == .opened(.pressInPlace))
            #expect(dispatched.withLock { $0 } == 1)
        }
    }

    @Test("Stale 30-day record keys and prior-PID snapshots do not poison hasKnownSiblings after relaunch")
    func singleItemRelaunchRenumberingItem0ToItem3StillOpens() {
        let relaunched = Self.item(bundle: "com.example.solo", title: "Item-3", pid: Self.singleAppPID)
        // Retained snapshot from an earlier PID or ownerless snapshot must be ignored.
        let priorPIDSnapshot = Self.item(bundle: "com.example.solo", title: "Item-0", pid: Self.singleAppPID - 50)
        let ownerlessSnapshot = Self.item(bundle: "com.example.solo", title: "Item-0", pid: 0)
        let snapshotBar = MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [
            DrawnItem(kind: .statusItem, frame: CGRect(x: 900, y: 2, width: 28, height: 24), ownerPID: Self.singleAppPID, childIndex: 0),
        ])

        #expect(
            !PositiveItemIdentity.hasKnownSiblings(
                for: relaunched,
                liveItems: [relaunched],
                retainedSnapshots: [priorPIDSnapshot, ownerlessSnapshot],
                pid: { $0.ownerPID },
                lastRead: snapshotBar
            )
        )
        #expect(
            HostedPressRule.hasPositiveIdentity(
                relaunched,
                among: [relaunched],
                retainedSnapshots: [priorPIDSnapshot, ownerlessSnapshot],
                pid: { $0.ownerPID },
                read: snapshotBar
            )
        )
    }

    // MARK: Move guard bounds preservation

    @Test("moveGuardBounds still detects a parked multi-item live-titled item")
    func moveGuardBoundsStillDetectsParkedMultiItemLiveTitledItem() throws {
        let parked = Self.item(
            bundle: "com.example.multi",
            title: "CPU 45%",
            pid: Self.multiAppPID,
            windowID: 500,
            x: -1
        )
        let freshParked = Self.item(
            bundle: "com.example.multi",
            title: "CPU 72%",
            pid: Self.multiAppPID,
            windowID: 500,
            x: -1
        )
        let bounds = try MenuBarItemManager.moveGuardBounds(for: parked, among: [freshParked])
        #expect(bounds.minX == -1, "moveGuardBounds must preserve parked detection for automatic layout passes")
    }

    // MARK: Addendum: A1/A2 same-label sibling refusal on direct-press, synthetic, and fallback paths

    private static func makeSafeSyntheticRunner(
        manager: MenuBarItemManager,
        postedCount: OSAllocatedUnfairLock<Int>,
        onEnter: (@Sendable (MenuBarItemManager.EventContinuationContext) -> Void)? = nil,
        onPostedEvent: (@Sendable (CGEvent) -> Void)? = nil
    ) -> @Sendable (
        MenuBarItemManager.EventContinuationContext,
        MenuBarItemManager.EventContinuationState
    ) async throws -> Void {
        { context, state in
            onEnter?(context)
            let entryTap = manager.makeInertEntryEventTapForTesting(context: context, state: state)
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                state.outcome.setContinuation(continuation)
                MenuBarItemManager.$entryTapPostOverride.withValue({
                    postedCount.withLock { $0 += 1 }
                    onPostedEvent?(context.event)
                }) {
                    _ = entryTap.invokeCallbackForTesting(context.entryEvent)
                }
                if state.didPost.withLock({ $0 }) {
                    _ = entryTap.invokeCallbackForTesting(context.exitEvent)
                }
            }
        }
    }

    private func makeVisibleTileWorld(
        items: [MenuBarItem]
    ) throws -> (appState: AppState, controller: RebrabSectionController) {
        let appState = AppState()
        appState.itemManager.appState = appState
        let defaults = try RevealLockFixture.defaults()
        let gate = RevealLockFixture.gate(RevealLockScript(), RevealLockClock(), defaults, locking: [])
        appState.menuBarManager.revealGate = gate
        let controller = RebrabSectionController(
            context: nil,
            hider: StubSectionHider(),
            defaults: defaults,
            ownBundleIDs: []
        )
        for item in items { controller.setSection(.visible, item: item) }
        appState.menuBarManager.sectionController = controller
        appState.itemManager.itemCache[.visible] = items
        gate.attach(appState.menuBarManager)
        return (appState, controller)
    }

    @Test("Same-label siblings A1/A2: when A2 disappears or moves after listing, no activation reaches A1 on direct-press, synthetic, or fallback paths")
    func sameLabelSiblingsA1A2RefuseActivationOfA1OnDirectPressSyntheticAndFallbackPaths() async throws {
        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
        // A2 is index 0 at x=900; A1 is index 1 at x=860. When A2 disappears during waitForClose,
        // A1 renumbers to index 0 (inheriting A2's exact windowID/tag) and stays drawn or takes x=900.
        let a2 = Self.item(bundle: "com.example.dup", title: "Status", pid: Self.multiAppPID, windowID: 901, x: 900, instanceIndex: 0)
        let a1 = Self.item(bundle: "com.example.dup", title: "Status", pid: Self.multiAppPID, windowID: 902, x: 860, instanceIndex: 1)
        let a1Renumbered = Self.item(bundle: "com.example.dup", title: "Status", pid: Self.multiAppPID, windowID: 901, x: 860, instanceIndex: 0)
        let a1AtStaleSeat = Self.item(bundle: "com.example.dup", title: "Status", pid: Self.multiAppPID, windowID: 901, x: 900, instanceIndex: 0)
        let a2Moved = Self.item(bundle: "com.example.dup", title: "Status", pid: Self.multiAppPID, windowID: 901, x: 940, instanceIndex: 0)

        let scenarios: [(String, [MenuBarItem], [MenuBarAgentWindow.Entry])] = [
            ("A2 vanished, A1 sole drawn", [a1Renumbered], [MenuBarAgentWindow.Entry(ownerPID: Self.multiAppPID, frame: a1Renumbered.bounds)]),
            ("A2 vanished, A1 took stale seat", [a1AtStaleSeat], [MenuBarAgentWindow.Entry(ownerPID: Self.multiAppPID, frame: a1AtStaleSeat.bounds)]),
            ("A2 moved, A1 took stale seat", [a1AtStaleSeat, a2Moved], [
                MenuBarAgentWindow.Entry(ownerPID: Self.multiAppPID, frame: a1AtStaleSeat.bounds),
                MenuBarAgentWindow.Entry(ownerPID: Self.multiAppPID, frame: a2Moved.bounds),
            ]),
        ]

        for (label, freshItems, drawnEntries) in scenarios {
            let reader = ClickBoundsRead.TestReader(
                ownApp: { _ in freshItems },
                everyApp: { freshItems },
                drawnBar: { drawnEntries },
                displays: { [display] }
            )

            let safePointer = MenuBarItemManager.SyntheticPointerHook(
                warp: { _ in },
                hide: {},
                show: {},
                settle: {}
            )
            let synthPostedCount = OSAllocatedUnfairLock(initialState: 0)
            let makeSafeRunner: (MenuBarItemManager) -> @Sendable (
                MenuBarItemManager.EventContinuationContext,
                MenuBarItemManager.EventContinuationState
            ) async throws -> Void = { manager in
                { context, state in
                    let entryTap = manager.makeInertEntryEventTapForTesting(context: context, state: state)
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                        state.outcome.setContinuation(continuation)
                        MenuBarItemManager.$entryTapPostOverride.withValue({
                            synthPostedCount.withLock { $0 += 1 }
                        }) {
                            _ = entryTap.invokeCallbackForTesting(context.entryEvent)
                        }
                        if state.didPost.withLock({ $0 }) {
                            _ = entryTap.invokeCallbackForTesting(context.exitEvent)
                        }
                    }
                }
            }

            // 1. Direct AX press path (ThawBarItemView.performClick -> clickVisibleItemAtFrame -> click -> DirectPresser.press).
            //    Uses live AXStatusItemMatch.matchesHitTestElement via inspectElement (no replacement matcher).
            let (directState, _) = try makeVisibleTileWorld(items: [a2, a1])
            // A press opened A2 before, so the press runs before any click.
            directState.itemManager.learnedOpenMethods.record(
                .pressInPlace, for: directState.itemManager.openMethodIdentity(for: a2), clickedWith: .left
            )
            let directPresses = OSAllocatedUnfairLock(initialState: 0)
            let directNotices = OSAllocatedUnfairLock<[String]>(initialState: [])
            let liveChildrenLabels = freshItems.map { AXRawElementLabels(title: $0.title) }
            let directHooks = MenuBarItemDirectPresser.DirectPressHooks(
                isTrusted: { true },
                pressPoint: nil,
                hitElement: { _ in (AXUIElementCreateApplication(Self.multiAppPID), Self.multiAppPID) },
                inspectElement: { _ in
                    AXStatusItemMatch.HitTestInspection(
                        isConfirmedContainer: true,
                        containerLabels: AXRawElementLabels(title: "Status"),
                        leafLabels: nil,
                        barChildrenLabels: liveChildrenLabels,
                        containerBarIndex: 0
                    )
                },
                performPress: { _, _, _, _, _ in
                    directPresses.withLock { $0 += 1 }
                    return .opened(.itemChanged)
                }
            )
            let directOutcome = await ConcealedPress.$skipInputPause.withValue(true) {
                await ConcealedPress.$identityNotice.withValue({ msg in directNotices.withLock { $0.append(msg) } }) {
                    await MenuBarItemManager.$syntheticPointerOverride.withValue(safePointer) {
                        await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in synthPostedCount.withLock { $0 += 1 } }) {
                            await MenuBarItemManager.$eventContinuationRunnerOverride.withValue(makeSafeRunner(directState.itemManager)) {
                                await ClickBoundsRead.$testReader.withValue(reader) {
                                    await MenuBarItemDirectPresser.$testHooks.withValue(directHooks) {
                                        await ThawBarItemView.performClick(
                                            item: a2, button: .left, displayID: MenuBarItemManager.currentActiveMenuBarDisplayID, foldedOrigin: false,
                                            itemManager: directState.itemManager, isConcealed: false
                                        ) {
                                            // Cache refreshes during waitForClose so A1 alone (renumbered) or moved A2 remains.
                                            directState.itemManager.itemCache[.visible] = freshItems
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            #expect(directOutcome == .identityUnverified, "direct-press (\(label)) must refuse with .identityUnverified")
            #expect(directPresses.withLock { $0 } == 0, "direct-press (\(label)) must never press A1")
            #expect(synthPostedCount.withLock { $0 } == 0, "direct-press (\(label)) must never post synthetic input")
            #expect(directNotices.withLock { $0.count } == 1, "direct-press (\(label)) must surface a visible refusal reason")

            // 2. Synthetic click path (right-click bypasses direct press -> postClickEvents -> verifiedClickAim).
            let (synthState, _) = try makeVisibleTileWorld(items: [a2, a1])
            let synthNotices = OSAllocatedUnfairLock<[String]>(initialState: [])
            let synthOutcome = await ConcealedPress.$skipInputPause.withValue(true) {
                await ConcealedPress.$identityNotice.withValue({ msg in synthNotices.withLock { $0.append(msg) } }) {
                    await MenuBarItemManager.$syntheticPointerOverride.withValue(safePointer) {
                        await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in synthPostedCount.withLock { $0 += 1 } }) {
                            await MenuBarItemManager.$eventContinuationRunnerOverride.withValue(makeSafeRunner(synthState.itemManager)) {
                                await ClickBoundsRead.$testReader.withValue(reader) {
                                    await MenuBarItemDirectPresser.$testHooks.withValue(directHooks) {
                                        await ThawBarItemView.performClick(
                                            item: a2, button: .right, displayID: MenuBarItemManager.currentActiveMenuBarDisplayID, foldedOrigin: false,
                                            itemManager: synthState.itemManager, isConcealed: false
                                        ) {
                                            synthState.itemManager.itemCache[.visible] = freshItems
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            #expect(synthOutcome == .identityUnverified, "synthetic (\(label)) must refuse with .identityUnverified")
            #expect(synthPostedCount.withLock { $0 } == 0, "synthetic (\(label)) must never post input to A1")
            #expect(synthNotices.withLock { $0.count } == 1, "synthetic (\(label)) must surface a visible refusal reason")

            // 3. Fallback path (direct press returns .unavailable/.notOpened -> click falls back to synthetic verifiedClickAim).
            let (fallbackState, _) = try makeVisibleTileWorld(items: [a2, a1])
            // A press opened A2 before, so the press runs before any click.
            fallbackState.itemManager.learnedOpenMethods.record(
                .pressInPlace, for: fallbackState.itemManager.openMethodIdentity(for: a2), clickedWith: .left
            )
            let fallbackNotices = OSAllocatedUnfairLock<[String]>(initialState: [])
            let fallbackHooks = MenuBarItemDirectPresser.DirectPressHooks(
                isTrusted: { true },
                pressPoint: { _, _, _ in .unavailable },
                hitElement: { _ in (AXUIElementCreateApplication(Self.multiAppPID), Self.multiAppPID) },
                inspectElement: { _ in
                    AXStatusItemMatch.HitTestInspection(
                        isConfirmedContainer: true,
                        containerLabels: AXRawElementLabels(title: "Status"),
                        leafLabels: nil,
                        barChildrenLabels: liveChildrenLabels,
                        containerBarIndex: 0
                    )
                },
                performPress: { _, _, _, _, _ in .notOpened }
            )
            let fallbackOutcome = await ConcealedPress.$skipInputPause.withValue(true) {
                await ConcealedPress.$identityNotice.withValue({ msg in fallbackNotices.withLock { $0.append(msg) } }) {
                    await MenuBarItemManager.$syntheticPointerOverride.withValue(safePointer) {
                        await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in synthPostedCount.withLock { $0 += 1 } }) {
                            await MenuBarItemManager.$eventContinuationRunnerOverride.withValue(makeSafeRunner(fallbackState.itemManager)) {
                                await ClickBoundsRead.$testReader.withValue(reader) {
                                    await MenuBarItemDirectPresser.$testHooks.withValue(fallbackHooks) {
                                        await ThawBarItemView.performClick(
                                            item: a2, button: .left, displayID: MenuBarItemManager.currentActiveMenuBarDisplayID, foldedOrigin: false,
                                            itemManager: fallbackState.itemManager, isConcealed: false
                                        ) {
                                            fallbackState.itemManager.itemCache[.visible] = freshItems
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            #expect(fallbackOutcome == .identityUnverified, "fallback (\(label)) must refuse with .identityUnverified")
            #expect(synthPostedCount.withLock { $0 } == 0, "fallback (\(label)) must never post input to A1")
            #expect(fallbackNotices.withLock { $0.count } == 1, "fallback (\(label)) must surface a visible refusal reason")
        }
    }

    @Test("DirectPresser and DrawnItemFrame revalidate the current target after waits and never re-aim to a sibling by PID or stale seat")
    func directPresserAndDrawnFrameRevalidateTargetAfterWaitsWithoutPIDFallback() async throws {
        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let staleA2 = Self.item(bundle: "com.example.multi", title: "Beta", pid: Self.multiAppPID, windowID: 801, x: 900)
        let a1AtStaleSeat = Self.item(bundle: "com.example.multi", title: "Alpha", pid: Self.multiAppPID, windowID: 802, x: 900)
        let a2Moved = Self.item(bundle: "com.example.multi", title: "Beta", pid: Self.multiAppPID, windowID: 801, x: 940)

        // 1. DrawnItemFrame refuses duplicate sibling titles even when a drawn entry sits on the exact seat.
        let barAtStaleSeat = [MenuBarAgentWindow.Entry(ownerPID: Self.multiAppPID, frame: staleA2.bounds)]
        #expect(
            DrawnItemFrame.drawnFrame(
                for: staleA2.bounds, ownerPID: Self.multiAppPID, sourcePID: nil,
                in: barAtStaleSeat, displays: [display], hasKnownSiblings: true, hasDuplicateSiblingTitle: true
            ) == nil
        )
        #expect(
            DrawnItemFrame.clickFrame(
                for: staleA2.bounds, ownerPID: Self.multiAppPID, sourcePID: nil,
                in: barAtStaleSeat, displays: [display], hasKnownSiblings: true, hasDuplicateSiblingTitle: true
            ) == nil
        )

        // 2. DirectPresser.resolveCurrentPressPoint revalidates via ClickBoundsRead after waits:
        //    A2 disappeared and A1 moved into A2's stale seat -> refused, NEVER aims at A1's seat.
        let vanishedReader = ClickBoundsRead.TestReader(
            ownApp: { _ in [a1AtStaleSeat] },
            everyApp: { [a1AtStaleSeat] },
            drawnBar: { barAtStaleSeat },
            displays: { [display] }
        )
        let vanishedPoint = await ClickBoundsRead.$testReader.withValue(vanishedReader) {
            await MenuBarItemDirectPresser.resolveCurrentPressPoint(
                for: staleA2, hasKnownSiblings: true, hasDuplicateSiblingTitle: false
            )
        }
        #expect(vanishedPoint == .refused(.identityUnverified))

        // 3. A2 moved to x=940 while A1 took A2's stale seat x=900 -> aims at A2's FRESH x=940, never stale x=900.
        let movedReader = ClickBoundsRead.TestReader(
            ownApp: { _ in [a1AtStaleSeat, a2Moved] },
            everyApp: { [a1AtStaleSeat, a2Moved] },
            drawnBar: { [
                MenuBarAgentWindow.Entry(ownerPID: Self.multiAppPID, frame: a1AtStaleSeat.bounds),
                MenuBarAgentWindow.Entry(ownerPID: Self.multiAppPID, frame: a2Moved.bounds),
            ] },
            displays: { [display] }
        )
        let movedPoint = await ClickBoundsRead.$testReader.withValue(movedReader) {
            await MenuBarItemDirectPresser.resolveCurrentPressPoint(
                for: staleA2, hasKnownSiblings: true, hasDuplicateSiblingTitle: false
            )
        }
        #expect(movedPoint == .point(a2Moved.bounds.center, hasKnownSiblings: true, hasDuplicateSiblingTitle: false))

        // 4. Synthetic clickFrame refuses when DrawnItemFrame.clickFrame rejects a multi-item undrawn target (M11h).
        //    Supply a matching "Beta" container in DirectPressHooks so ONLY DrawnItemFrame.clickFrame blocks it,
        //    and inject full synthetic sinks so a mutant never posts real HID input.
        let (appState, _) = try makeVisibleTileWorld(items: [a1AtStaleSeat, a2Moved])
        let undrawnA2Reader = ClickBoundsRead.TestReader(
            ownApp: { _ in [a1AtStaleSeat, a2Moved] },
            everyApp: { [a1AtStaleSeat, a2Moved] },
            drawnBar: { [MenuBarAgentWindow.Entry(ownerPID: Self.multiAppPID, frame: a1AtStaleSeat.bounds)] },
            displays: { [display] }
        )
        let matchingBetaHooks = MenuBarItemDirectPresser.DirectPressHooks(
            isTrusted: { true },
            pressPoint: nil,
            hitElement: { _ in (AXUIElementCreateApplication(Self.multiAppPID), Self.multiAppPID) },
            inspectElement: { _ in
                AXStatusItemMatch.HitTestInspection(
                    isConfirmedContainer: true,
                    containerLabels: AXRawElementLabels(title: "Beta"),
                    leafLabels: nil,
                    barChildrenLabels: [AXRawElementLabels(title: "Alpha"), AXRawElementLabels(title: "Beta")],
                    containerBarIndex: 1
                )
            },
            performPress: nil
        )
        let budgetCount = OSAllocatedUnfairLock(initialState: 0)
        let postedCount = OSAllocatedUnfairLock(initialState: 0)
        let quietPointer = MenuBarItemManager.SyntheticPointerHook(warp: { _ in }, hide: {}, show: {}, settle: {})
        do {
            try await ClickBoundsRead.$testReader.withValue(undrawnA2Reader) {
                try await MenuBarItemDirectPresser.$testHooks.withValue(matchingBetaHooks) {
                    try await MenuBarItemManager.$syntheticBudgetOverride.withValue({
                        budgetCount.withLock { $0 += 1 }
                        return true
                    }) {
                        try await MenuBarItemManager.$syntheticPointerOverride.withValue(quietPointer) {
                            try await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in postedCount.withLock { $0 += 1 } }) {
                                try await MenuBarItemManager.$eventContinuationRunnerOverride.withValue(
                                    Self.makeSafeSyntheticRunner(manager: appState.itemManager, postedCount: postedCount)
                                ) {
                                    try await appState.itemManager.postClickEvents(
                                        item: a2Moved,
                                        mouseButton: .right,
                                        modifiers: [],
                                        authorization: .unconstrained()
                                    )
                                }
                            }
                        }
                    }
                }
            }
            Issue.record("Expected EventError.identityUnverified when multi-item target is not drawn")
        } catch MenuBarItemManager.EventError.identityUnverified {
            // Expected refusal.
        }
        #expect(budgetCount.withLock { $0 } == 0)
        #expect(postedCount.withLock { $0 } == 0)
    }

    // MARK: R2 Item 3: Phantom-seat synthetic probe (Opus S1), fresh sibling discovery, unsettled bar, live hit-test, and reflow before mouse-down

    @Test("Synthetic path refuses phantom AX frame on sibling seat, newly discovered siblings, and unsettled drawn bar (Opus S1, Sol #3)")
    func syntheticPathRefusesPhantomSiblingSeatFreshSiblingAndUnsettledBar() async throws {
        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
        // Opus S1 probe: target B ("Beta") reports phantom AX frame at x=900 (sibling A "Alpha"'s drawn seat).
        let siblingA = Self.item(bundle: "com.example.multi", title: "Alpha", pid: Self.multiAppPID, windowID: 701, x: 900)
        let phantomB = Self.item(bundle: "com.example.multi", title: "Beta", pid: Self.multiAppPID, windowID: 702, x: 900)
        let seatA = MenuBarAgentWindow.Entry(ownerPID: Self.multiAppPID, frame: CGRect(x: 900, y: 0, width: 28, height: 24))
        let seatB = MenuBarAgentWindow.Entry(ownerPID: Self.multiAppPID, frame: CGRect(x: 940, y: 0, width: 28, height: 24))

        // 1. DrawnItemFrame refuses when chosen entry also agrees with a sibling's fresh AX frame.
        #expect(
            DrawnItemFrame.drawnFrame(
                for: phantomB.bounds,
                ownerPID: Self.multiAppPID,
                sourcePID: nil,
                in: [seatA, seatB],
                displays: [display],
                hasKnownSiblings: true,
                siblingAXFrames: [siblingA.bounds]
            ) == nil
        )
        #expect(
            DrawnItemFrame.clickFrame(
                for: phantomB.bounds,
                ownerPID: Self.multiAppPID,
                sourcePID: nil,
                in: [seatA, seatB],
                displays: [display],
                hasKnownSiblings: true,
                siblingAXFrames: [siblingA.bounds]
            ) == nil
        )

        // 2. DrawnItemFrame refuses absent or unsettled bar reads whenever hasKnownSiblings is true (Sol #3).
        #expect(
            DrawnItemFrame.clickFrame(
                for: phantomB.bounds,
                ownerPID: Self.multiAppPID,
                sourcePID: nil,
                in: nil,
                displays: [display],
                hasKnownSiblings: true
            ) == nil
        )
        let unsettledBar = [MenuBarAgentWindow.Entry(ownerPID: Self.multiAppPID, frame: CGRect(x: 0, y: 0, width: 28, height: 24))]
        #expect(
            DrawnItemFrame.clickFrame(
                for: phantomB.bounds,
                ownerPID: Self.multiAppPID,
                sourcePID: nil,
                in: unsettledBar,
                displays: [display],
                hasKnownSiblings: true
            ) == nil
        )

        // 3. Fresh sibling discovery (Sol #3): cache knows ONLY B (hasKnownSiblings == false), while fresh AX
        //    read discovers newly drawn sibling A at x=900 and B reports a phantom frame at x=860 ->
        //    fresh sibling evidence is preserved so DrawnItemFrame never re-aims to A's sole drawn entry.
        //    Even with a matching "Beta" hit hook, DrawnItemFrame refuses before budget/warp/post.
        let phantomBOffSeat = Self.item(bundle: "com.example.multi", title: "Beta", pid: Self.multiAppPID, windowID: 702, x: 860)
        let (staleCacheState, _) = try makeVisibleTileWorld(items: [phantomBOffSeat])
        let freshSiblingReader = ClickBoundsRead.TestReader(
            ownApp: { _ in [siblingA, phantomBOffSeat] },
            everyApp: { [siblingA, phantomBOffSeat] },
            drawnBar: { [seatA] },
            displays: { [display] }
        )
        let budgetCount = OSAllocatedUnfairLock(initialState: 0)
        let postedCount3 = OSAllocatedUnfairLock(initialState: 0)
        let matchingBetaHooks = MenuBarItemDirectPresser.DirectPressHooks(
            isTrusted: { true },
            pressPoint: nil,
            hitElement: { _ in (AXUIElementCreateApplication(Self.multiAppPID), Self.multiAppPID) },
            inspectElement: { _ in
                AXStatusItemMatch.HitTestInspection(
                    isConfirmedContainer: true,
                    containerLabels: AXRawElementLabels(title: "Beta"),
                    leafLabels: nil,
                    barChildrenLabels: [AXRawElementLabels(title: "Alpha"), AXRawElementLabels(title: "Beta")],
                    containerBarIndex: 1
                )
            },
            performPress: nil
        )
        let quietPointer = MenuBarItemManager.SyntheticPointerHook(warp: { _ in }, hide: {}, show: {}, settle: {})
        do {
            try await ClickBoundsRead.$testReader.withValue(freshSiblingReader) {
                try await MenuBarItemDirectPresser.$testHooks.withValue(matchingBetaHooks) {
                    try await MenuBarItemManager.$syntheticBudgetOverride.withValue({
                        budgetCount.withLock { $0 += 1 }
                        return true
                    }) {
                        try await MenuBarItemManager.$syntheticPointerOverride.withValue(quietPointer) {
                            try await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in postedCount3.withLock { $0 += 1 } }) {
                                try await MenuBarItemManager.$eventContinuationRunnerOverride.withValue(
                                    Self.makeSafeSyntheticRunner(manager: staleCacheState.itemManager, postedCount: postedCount3)
                                ) {
                                    try await staleCacheState.itemManager.postClickEvents(
                                        item: phantomBOffSeat,
                                        mouseButton: .right,
                                        modifiers: [],
                                        authorization: .unconstrained()
                                    )
                                }
                            }
                        }
                    }
                }
            }
            Issue.record("Expected EventError.identityUnverified when fresh read reveals sibling A")
        } catch MenuBarItemManager.EventError.identityUnverified {
            // Expected refusal.
        }
        #expect(budgetCount.withLock { $0 } == 0)
        #expect(postedCount3.withLock { $0 } == 0)

        // 4. Opus S1 live hit-test on synthetic click: even when sibling A has NO AX frame at x=900
        //    (so DrawnItemFrame alone cannot tell seatA is A), live AX hit-test at x=900 sees "Alpha" != "Beta"
        //    and refuses BEFORE spending click budget or warping the pointer.
        let (s1State, _) = try makeVisibleTileWorld(items: [phantomB])
        let s1Reader = ClickBoundsRead.TestReader(
            ownApp: { _ in [phantomB] },
            everyApp: { [phantomB] },
            drawnBar: { [seatA] },
            displays: { [display] }
        )
        let mismatchedAlphaHooks = MenuBarItemDirectPresser.DirectPressHooks(
            isTrusted: { true },
            pressPoint: nil,
            hitElement: { _ in (AXUIElementCreateApplication(Self.multiAppPID), Self.multiAppPID) },
            inspectElement: { _ in
                AXStatusItemMatch.HitTestInspection(
                    isConfirmedContainer: true,
                    containerLabels: AXRawElementLabels(title: "Alpha"),
                    leafLabels: nil,
                    barChildrenLabels: [AXRawElementLabels(title: "Alpha"), AXRawElementLabels(title: "Beta")],
                    containerBarIndex: 0
                )
            },
            performPress: nil
        )
        let s1Warps = OSAllocatedUnfairLock(initialState: 0)
        let postedCount4 = OSAllocatedUnfairLock(initialState: 0)
        let s1Pointer = MenuBarItemManager.SyntheticPointerHook(
            warp: { _ in s1Warps.withLock { $0 += 1 } },
            hide: {},
            show: {},
            settle: {}
        )
        do {
            try await ClickBoundsRead.$testReader.withValue(s1Reader) {
                try await MenuBarItemDirectPresser.$testHooks.withValue(mismatchedAlphaHooks) {
                    try await MenuBarItemManager.$syntheticBudgetOverride.withValue({
                        budgetCount.withLock { $0 += 1 }
                        return true
                    }) {
                        try await MenuBarItemManager.$syntheticPointerOverride.withValue(s1Pointer) {
                            try await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in postedCount4.withLock { $0 += 1 } }) {
                                try await MenuBarItemManager.$eventContinuationRunnerOverride.withValue(
                                    Self.makeSafeSyntheticRunner(manager: s1State.itemManager, postedCount: postedCount4)
                                ) {
                                    try await s1State.itemManager.postClickEvents(
                                        item: phantomB,
                                        mouseButton: .right,
                                        modifiers: [],
                                        authorization: .unconstrained()
                                    )
                                }
                            }
                        }
                    }
                }
            }
            Issue.record("Expected EventError.identityUnverified when live hit-test at aim point reads sibling Alpha")
        } catch MenuBarItemManager.EventError.identityUnverified {
            // Expected refusal.
        }
        #expect(budgetCount.withLock { $0 } == 0)
        #expect(s1Warps.withLock { $0 } == 0)
        #expect(postedCount4.withLock { $0 } == 0)
    }

    @Test("Live AXStatusItemMatch.matchesHitTest requires confirmed container and live bar-child uniqueness (Sol #3)")
    func liveHitTestRequiresConfirmedContainerAndActualBarChildren() {
        let volatileItem = Self.item(bundle: "com.sindresorhus.Dato", title: "14:22", pid: Self.multiAppPID)
        let volatileMatch = AXStatusItemMatch(item: volatileItem, hasKnownSiblings: false, hasDuplicateSiblingTitle: false)

        let genericItem = Self.item(bundle: "com.example.generic", title: "Item-0", pid: Self.multiAppPID)
        let genericMatch = AXStatusItemMatch(item: genericItem, hasKnownSiblings: false, hasDuplicateSiblingTitle: false)

        let namedItem = Self.item(bundle: "com.example.named", title: "Alpha", pid: Self.multiAppPID)
        let namedMatch = AXStatusItemMatch(item: namedItem, hasKnownSiblings: false, hasDuplicateSiblingTitle: false)

        // 1. Unconfirmed container (not AXMenuBarItem / child of AXMenuBar) refused for all target kinds.
        //    Give it a matching containerBarIndex: 0 so ONLY isConfirmedContainer rejects it (M11m isolation, Blocking 8).
        let unconfirmed = AXStatusItemMatch.HitTestInspection(
            isConfirmedContainer: false,
            containerLabels: AXRawElementLabels(title: "Alpha"),
            leafLabels: nil,
            barChildrenLabels: [AXRawElementLabels(title: "Alpha")],
            containerBarIndex: 0
        )
        #expect(!volatileMatch.matchesHitTest(unconfirmed))
        #expect(!genericMatch.matchesHitTest(unconfirmed))
        #expect(!namedMatch.matchesHitTest(unconfirmed))

        // 2. Volatile / generic with stale hasKnownSiblings == false MUST still refuse when live bar has 2 children
        //    or when bar children could not be read (nil).
        let twoChildren = AXStatusItemMatch.HitTestInspection(
            isConfirmedContainer: true,
            containerLabels: AXRawElementLabels(),
            leafLabels: nil,
            barChildrenLabels: [AXRawElementLabels(), AXRawElementLabels()]
        )
        #expect(!volatileMatch.matchesHitTest(twoChildren))
        #expect(!genericMatch.matchesHitTest(twoChildren))

        let unreadableChildren = AXStatusItemMatch.HitTestInspection(
            isConfirmedContainer: true,
            containerLabels: AXRawElementLabels(),
            leafLabels: nil,
            barChildrenLabels: nil
        )
        #expect(!volatileMatch.matchesHitTest(unreadableChildren))
        #expect(!genericMatch.matchesHitTest(unreadableChildren))

        // 3. Confirmed container with sole bar child succeeds for volatile and unlabeled generic when CFEqual matches.
        let soleUnlabeled = AXStatusItemMatch.HitTestInspection(
            isConfirmedContainer: true,
            containerLabels: AXRawElementLabels(),
            leafLabels: nil,
            barChildrenLabels: [AXRawElementLabels()],
            containerBarIndex: 0
        )
        #expect(volatileMatch.matchesHitTest(soleUnlabeled))
        #expect(genericMatch.matchesHitTest(soleUnlabeled))

        // 3b. Simplification 5 (Opus S3): unlabeled container without CFEqual membership, or whose leaf matches
        //     a DIFFERENT bar child, MUST refuse.
        let soleUnlabeledNoCFEqual = AXStatusItemMatch.HitTestInspection(
            isConfirmedContainer: true,
            containerLabels: AXRawElementLabels(),
            leafLabels: nil,
            barChildrenLabels: [AXRawElementLabels()],
            containerBarIndex: nil
        )
        #expect(!volatileMatch.matchesHitTest(soleUnlabeledNoCFEqual), "unlabeled container without CFEqual index must refuse")
        #expect(!genericMatch.matchesHitTest(soleUnlabeledNoCFEqual), "unlabeled generic container without CFEqual index must refuse")

        let unlabeledC1LeafMatchesC2 = AXStatusItemMatch.HitTestInspection(
            isConfirmedContainer: true,
            containerLabels: AXRawElementLabels(),
            leafLabels: AXRawElementLabels(title: "Alpha"),
            barChildrenLabels: [AXRawElementLabels(), AXRawElementLabels(title: "Alpha")],
            containerBarIndex: 0
        )
        #expect(
            !namedMatch.matchesHitTest(unlabeledC1LeafMatchesC2),
            "unlabeled container C1 whose leaf matches bar child C2 must refuse via CFEqual index mismatch"
        )

        // 4. Named target with stale hasDuplicateSiblingTitle == false refuses when live bar has 2 "Alpha" children.
        let liveDuplicateNamed = AXStatusItemMatch.HitTestInspection(
            isConfirmedContainer: true,
            containerLabels: AXRawElementLabels(title: "Alpha"),
            leafLabels: nil,
            barChildrenLabels: [AXRawElementLabels(title: "Alpha"), AXRawElementLabels(title: "Alpha")],
            containerBarIndex: 0
        )
        #expect(!namedMatch.matchesHitTest(liveDuplicateNamed))

        // 5. Blocking 3 / Sol B4 / Simplification 5: container takes precedence over leaf, and conflicting
        //    explicit leaf labels are refused for EVERY owner kind (volatile owners included).
        let namedContainerUnlabeledLeaf = AXStatusItemMatch.HitTestInspection(
            isConfirmedContainer: true,
            containerLabels: AXRawElementLabels(title: "Beta"),
            leafLabels: AXRawElementLabels(),
            barChildrenLabels: [AXRawElementLabels(title: "Beta")],
            containerBarIndex: 0
        )
        #expect(!genericMatch.matchesHitTest(namedContainerUnlabeledLeaf), "generic target must refuse named container even when leaf is unlabeled")

        let conflictingContainerMatchingLeaf = AXStatusItemMatch.HitTestInspection(
            isConfirmedContainer: true,
            containerLabels: AXRawElementLabels(title: "Beta"),
            leafLabels: AXRawElementLabels(title: "Alpha"),
            barChildrenLabels: [AXRawElementLabels(title: "Alpha"), AXRawElementLabels(title: "Beta")],
            containerBarIndex: 1
        )
        #expect(!namedMatch.matchesHitTest(conflictingContainerMatchingLeaf), "matching leaf must never override a conflicting container")

        let matchingContainerConflictingLeaf = AXStatusItemMatch.HitTestInspection(
            isConfirmedContainer: true,
            containerLabels: AXRawElementLabels(title: "Alpha"),
            leafLabels: AXRawElementLabels(title: "Beta"),
            barChildrenLabels: [AXRawElementLabels(title: "Alpha"), AXRawElementLabels(title: "Beta")],
            containerBarIndex: 0
        )
        #expect(!namedMatch.matchesHitTest(matchingContainerConflictingLeaf), "conflicting explicit leaf label must be refused (M11o)")

        let matchingContainerUnlabeledLeaf = AXStatusItemMatch.HitTestInspection(
            isConfirmedContainer: true,
            containerLabels: AXRawElementLabels(title: "Alpha"),
            leafLabels: AXRawElementLabels(),
            barChildrenLabels: [AXRawElementLabels(title: "Alpha"), AXRawElementLabels(title: "Beta")],
            containerBarIndex: 0
        )
        #expect(namedMatch.matchesHitTest(matchingContainerUnlabeledLeaf), "matching container with unlabeled leaf passes")

        // 5b. R3 (Blocking 4, Sol B3, Opus N4): Explicit identity beats volatile canonicalization.
        //     - expectedExplicitIdentifier derives only from an explicit identifier source (not tag title).
        //     - Collect EVERY present stable ID across expectation/aim-pin, container, matched member,
        //       and leaf: any two that differ refuse BEFORE any title comparison.
        //     - Title change with consistent explicit IDs still matches.
        //     - Dato container "14:22" vs leaf "Battery" without IDs still conflicts before volatile canonicalization.
        #expect(volatileMatch.expectedExplicitIdentifier == nil, "tag title alone must not seed expectedExplicitIdentifier (Opus N4)")
        let volatileConflictingLeaf = AXStatusItemMatch.HitTestInspection(
            isConfirmedContainer: true,
            containerLabels: AXRawElementLabels(title: "14:22"),
            leafLabels: AXRawElementLabels(title: "Battery"),
            barChildrenLabels: [AXRawElementLabels(title: "14:22")],
            containerBarIndex: 0
        )
        #expect(!volatileMatch.matchesHitTest(volatileConflictingLeaf), "volatile owner must refuse explicit conflicting leaf label (R3)")

        let volatileMatchingLeaf = AXStatusItemMatch.HitTestInspection(
            isConfirmedContainer: true,
            containerLabels: AXRawElementLabels(title: "14:23"),
            leafLabels: AXRawElementLabels(title: "14:23"),
            barChildrenLabels: [AXRawElementLabels(title: "14:23")],
            containerBarIndex: 0
        )
        #expect(volatileMatch.matchesHitTest(volatileMatchingLeaf), "volatile owner with valid live-text tick passes (R3)")

        // Production volatile tag (`MenuBarItemTag.volatileTitlePlaceholder` == "Item") pinned through aim:
        let productionVolatileItem = Self.item(
            bundle: "com.sindresorhus.Dato",
            title: MenuBarItemTag.volatileTitlePlaceholder,
            pid: Self.multiAppPID
        )
        let unpinnedProductionVolatile = AXStatusItemMatch(
            item: productionVolatileItem,
            hasKnownSiblings: false,
            hasDuplicateSiblingTitle: false
        )
        let pinnedProductionVolatile = unpinnedProductionVolatile.pinningExplicitIdentifier("dato.clock")
        #expect(pinnedProductionVolatile.expectedExplicitIdentifier == "dato.clock")
        #expect(
            !pinnedProductionVolatile.matchesElement(
                rawLabels: AXRawElementLabels(identifier: "dato.calendar", title: "14:23"),
                siblingCount: 1
            ),
            "conflicting explicit AXIdentifier must refuse on volatile owner before canonicalization (M11u)"
        )
        #expect(
            pinnedProductionVolatile.matchesElement(
                rawLabels: AXRawElementLabels(identifier: "dato.clock", title: "14:23"),
                siblingCount: 1
            ),
            "matching explicit AXIdentifier with volatile title tick passes"
        )
        #expect(
            pinnedProductionVolatile.matchesElement(
                rawLabels: AXRawElementLabels(title: "14:23"),
                siblingCount: 1
            ),
            "live-text tick without AXIdentifier passes"
        )
        #expect(
            !unpinnedProductionVolatile.matchesElement(
                rawLabels: AXRawElementLabels(identifier: "dato.clock", childIdentifier: "dato.calendar", title: "14:23"),
                siblingCount: 1
            ),
            "disagreeing container vs child explicit AXIdentifiers must refuse"
        )

        // Isolated negative A (Sol B3): aim pinned "dato.clock"; container and matched member omit ID
        // while leaf carries "dato.calendar" with matching title "14:23" -> MUST refuse!
        let missingContainerIDConflictingLeaf = AXStatusItemMatch.HitTestInspection(
            isConfirmedContainer: true,
            containerLabels: AXRawElementLabels(title: "14:23"),
            leafLabels: AXRawElementLabels(identifier: "dato.calendar", title: "14:23"),
            barChildrenLabels: [AXRawElementLabels(title: "14:23")],
            containerBarIndex: 0
        )
        #expect(
            !pinnedProductionVolatile.matchesHitTest(missingContainerIDConflictingLeaf),
            "missing container ID with conflicting leaf ID must refuse against pinned expectation (Sol B3)"
        )

        // Isolated negative B (Sol B3): unpinned production volatile tag where the two reads of the
        // matched member disagree (container says "dato.clock", bar child says "dato.calendar") -> MUST refuse!
        let disagreeingMatchedMemberReads = AXStatusItemMatch.HitTestInspection(
            isConfirmedContainer: true,
            containerLabels: AXRawElementLabels(identifier: "dato.clock", title: "14:23"),
            leafLabels: nil,
            barChildrenLabels: [AXRawElementLabels(identifier: "dato.calendar", title: "14:23")],
            containerBarIndex: 0
        )
        #expect(
            !unpinnedProductionVolatile.matchesHitTest(disagreeingMatchedMemberReads),
            "two reads of the matched member with disagreeing explicit IDs must refuse (Sol B3)"
        )

        // Container ID vs leaf ID conflict when both are present:
        let volatileConflictingIDLeaf = AXStatusItemMatch.HitTestInspection(
            isConfirmedContainer: true,
            containerLabels: AXRawElementLabels(identifier: "dato.clock", title: "14:23"),
            leafLabels: AXRawElementLabels(identifier: "dato.calendar", title: "14:23"),
            barChildrenLabels: [AXRawElementLabels(identifier: "dato.clock", title: "14:23")],
            containerBarIndex: 0
        )
        #expect(!pinnedProductionVolatile.matchesHitTest(volatileConflictingIDLeaf), "conflicting leaf explicit ID must refuse on volatile owner")

        // Positive control (Blocking 4): title changes ("14:22" vs "14:23") while all present explicit IDs agree on "dato.clock"!
        let consistentIDsWithTitleTick = AXStatusItemMatch.HitTestInspection(
            isConfirmedContainer: true,
            containerLabels: AXRawElementLabels(identifier: "dato.clock", title: "14:22"),
            leafLabels: AXRawElementLabels(identifier: "dato.clock", title: "14:23"),
            barChildrenLabels: [AXRawElementLabels(identifier: "dato.clock", title: "14:22")],
            containerBarIndex: 0
        )
        #expect(
            pinnedProductionVolatile.matchesHitTest(consistentIDsWithTitleTick),
            "live title tick with consistent explicit IDs must pass (Blocking 4)"
        )

        // 6. Live AXStatusItemMatch.inspectHitTestNode & verifyContainerInTap (R1 + R2 + Blocking 3):
        //    inert primitive seam recording every message and armed timeout, 3-message frame fallback,
        //    below-floor refusal without rounding up, failing setter, and isolated in-tap guards.
        struct FakeAXNode {
            let id: Int
            let role: String
            let parentID: Int?
            let pid: pid_t
            let labels: AXRawElementLabels
            let childIDs: [Int]
            let frame: CGRect
        }
        let defaultFrame = CGRect(x: 900, y: 2, width: 28, height: 24)
        let sharedBar = FakeAXNode(id: 1, role: kAXMenuBarRole, parentID: nil, pid: 100, labels: .init(), childIDs: [2, 3], frame: .zero)
        let ownItem = FakeAXNode(id: 2, role: kAXMenuBarItemRole, parentID: 1, pid: Self.multiAppPID, labels: .init(title: "Alpha"), childIDs: [4], frame: defaultFrame)
        let foreignItem = FakeAXNode(id: 3, role: kAXMenuBarItemRole, parentID: 1, pid: 9999, labels: .init(title: "Other"), childIDs: [], frame: CGRect(x: 860, y: 2, width: 28, height: 24))
        let midGroup = FakeAXNode(id: 4, role: kAXGroupRole, parentID: 2, pid: Self.multiAppPID, labels: .init(), childIDs: [5], frame: defaultFrame)
        let leaf = FakeAXNode(id: 5, role: kAXImageRole, parentID: 4, pid: Self.multiAppPID, labels: .init(title: "Alpha"), childIDs: [], frame: defaultFrame)
        let nodes = [1: sharedBar, 2: ownItem, 3: foreignItem, 4: midGroup, 5: leaf]
        let baseNow = ContinuousClock.now
        let virtualNow = OSAllocatedUnfairLock(initialState: baseNow)
        func makeReader(
            table: [Int: FakeAXNode],
            extrasBar: @escaping (FakeAXNode) -> AXReadResult<FakeAXNode>,
            appElementOverride: ((pid_t) -> FakeAXNode)? = nil,
            roleOverride: ((FakeAXNode) -> AXReadResult<String>)? = nil,
            parentOverride: ((FakeAXNode) -> AXReadResult<FakeAXNode>)? = nil,
            pidOverride: ((FakeAXNode) -> AXReadResult<pid_t>)? = nil,
            childrenOverride: ((FakeAXNode) -> AXReadResult<[FakeAXNode]>)? = nil,
            axFrameOverride: ((FakeAXNode) -> AXFrameReadResult)? = nil,
            positionOverride: ((FakeAXNode) -> AXReadResult<CGPoint>)? = nil,
            sizeOverride: ((FakeAXNode) -> AXReadResult<CGSize>)? = nil,
            labelsOverride: ((FakeAXNode, Float?, ContinuousClock.Instant?) -> AXLabelReadOutcome)? = nil,
            setTimeoutOverride: ((FakeAXNode, Float) -> AXError)? = nil
        ) -> AXStatusItemMatch.HitTestTreeReader<FakeAXNode> {
            AXStatusItemMatch.HitTestTreeReader<FakeAXNode>(
                isEqual: { $0.id == $1.id },
                role: { roleOverride?($0) ?? .value($0.role) },
                parent: { node in
                    if let parentOverride { return parentOverride(node) }
                    return node.parentID.flatMap { table[$0] }.map(AXReadResult.value) ?? .absent
                },
                pid: { pidOverride?($0) ?? .value($0.pid) },
                children: { node in
                    if let childrenOverride { return childrenOverride(node) }
                    return .value(node.childIDs.compactMap { table[$0] })
                },
                axFrame: { axFrameOverride?($0) ?? .value($0.frame) },
                position: { positionOverride?($0) ?? .value($0.frame.origin) },
                size: { sizeOverride?($0) ?? .value($0.frame.size) },
                applicationElement: { pid in
                    if let appElementOverride { return appElementOverride(pid) }
                    return FakeAXNode(
                        id: -Int(pid),
                        role: kAXApplicationRole,
                        parentID: nil,
                        pid: pid,
                        labels: .init(),
                        childIDs: [],
                        frame: .zero
                    )
                },
                extrasBar: extrasBar,
                extractLabels: { node, timeout, deadline in
                    labelsOverride?(node, timeout, deadline) ?? .labels(node.labels)
                },
                setMessagingTimeout: { setTimeoutOverride?($0, $1) ?? .success },
                now: { virtualNow.withLock { $0 } }
            )
        }

        let reader = makeReader(table: nodes, extrasBar: { _ in .value(sharedBar) })
        let walked = AXStatusItemMatch.inspectHitTestNode(leaf, reader: reader)
        #expect(walked.isConfirmedContainer)
        #expect(walked.containerLabels.title == "Alpha")
        #expect(walked.leafLabels?.title == "Alpha")
        #expect(walked.containerBarIndex == 0)
        #expect(!walked.usedDetachedFallback)
        #expect(walked.failure == nil)
        #expect(walked.barChildrenLabels == [AXRawElementLabels(title: "Alpha")], "shared-bar walk must filter out unrelated PIDs")
        #expect(namedMatch.matchesHitTest(walked))

        // 6b. Detached extras-bar fallback (successful absence of AXParent -> .absent -> uses extrasBar):
        //     approves CFEqual member and refuses non-member.
        let detachedItem = FakeAXNode(id: 10, role: kAXMenuBarItemRole, parentID: nil, pid: Self.multiAppPID, labels: .init(), childIDs: [], frame: defaultFrame)
        let detachedNonMember = FakeAXNode(id: 12, role: kAXMenuBarItemRole, parentID: nil, pid: Self.multiAppPID, labels: .init(title: "Alpha"), childIDs: [], frame: defaultFrame)
        let detachedNamedInBar = FakeAXNode(id: 13, role: kAXMenuBarItemRole, parentID: nil, pid: Self.multiAppPID, labels: .init(title: "Alpha"), childIDs: [], frame: defaultFrame)
        let ownBar = FakeAXNode(id: 11, role: kAXMenuBarRole, parentID: nil, pid: Self.multiAppPID, labels: .init(), childIDs: [10], frame: .zero)
        let namedBar = FakeAXNode(id: 14, role: kAXMenuBarRole, parentID: nil, pid: Self.multiAppPID, labels: .init(), childIDs: [13], frame: .zero)
        let detachedNodes = [10: detachedItem, 11: ownBar, 12: detachedNonMember, 13: detachedNamedInBar, 14: namedBar]
        let detachedReader = makeReader(table: detachedNodes, extrasBar: { app in app.pid == Self.multiAppPID ? .value(ownBar) : .absent })
        let detachedWalk = AXStatusItemMatch.inspectHitTestNode(detachedItem, reader: detachedReader)
        #expect(detachedWalk.isConfirmedContainer)
        #expect(detachedWalk.usedDetachedFallback)
        #expect(detachedWalk.containerBarIndex == 0)
        #expect(detachedWalk.failure == nil)
        #expect(genericMatch.matchesHitTest(detachedWalk), "successful absence of AXParent on detached sole generic item passes")

        let detachedNamedReader = makeReader(table: detachedNodes, extrasBar: { app in app.pid == Self.multiAppPID ? .value(namedBar) : .absent })
        let nonMemberWalk = AXStatusItemMatch.inspectHitTestNode(detachedNonMember, reader: detachedNamedReader)
        #expect(nonMemberWalk.isConfirmedContainer)
        #expect(nonMemberWalk.usedDetachedFallback)
        #expect(nonMemberWalk.containerBarIndex == nil, "detached container absent from extrasBar must record nil CFEqual index")
        #expect(!namedMatch.matchesHitTest(nonMemberWalk), "detached non-member container must refuse even with matching label")

        let memberNamedWalk = AXStatusItemMatch.inspectHitTestNode(detachedNamedInBar, reader: detachedNamedReader)
        #expect(memberNamedWalk.containerBarIndex == 0)
        #expect(namedMatch.matchesHitTest(memberNamedWalk), "detached CFEqual member container passes")

        // 6c. R1 (Blocking 3, Sol B2, Sol B3, Opus S1): inert primitive seam recording EVERY message and
        //     armed timeout: three-message frame fallback, one-message AXFrame (no fallback on .noValue),
        //     remainder below 5 ms floor (never rounded up), failing setter, detached post-setter expiry,
        //     fast AX errors, and last-read timeout.
        virtualNow.withLock { $0 = baseNow }
        let deadline = baseNow + .milliseconds(50)

        // Detached extras-bar post-setter deadline expiry (Sol B3): applicationElement creation consumes
        // 15 ms (proving timeout is computed AFTER element creation under the same budget), then the setter
        // on the application element succeeds AFTER the deadline -> MUST fail closed as .timedOut with
        // ZERO extrasBar attribute reads!
        let detachedLateSetterReads = OSAllocatedUnfairLock(initialState: 0)
        let detachedLateSetterArmed = OSAllocatedUnfairLock<[Float]>(initialState: [])
        let detachedLateSetterReader = makeReader(
            table: detachedNodes,
            extrasBar: { _ in
                detachedLateSetterReads.withLock { $0 += 1 }
                return .value(namedBar)
            },
            appElementOverride: { pid in
                virtualNow.withLock { $0 += .milliseconds(15) }
                return FakeAXNode(
                    id: -Int(pid),
                    role: kAXApplicationRole,
                    parentID: nil,
                    pid: pid,
                    labels: .init(),
                    childIDs: [],
                    frame: .zero
                )
            },
            setTimeoutOverride: { node, timeout in
                if node.role == kAXApplicationRole {
                    detachedLateSetterArmed.withLock { $0.append(timeout) }
                    virtualNow.withLock { $0 = deadline + .milliseconds(1) }
                }
                return .success
            }
        )
        let detachedLateSetterResult = AXStatusItemMatch.verifyContainerInTap(
            container: detachedNamedInBar,
            hitLeaf: detachedNamedInBar,
            expectedPoint: defaultFrame.center,
            isExpectedPID: { $0 == Self.multiAppPID },
            match: namedMatch,
            reader: detachedLateSetterReader,
            deadline: deadline
        )
        #expect(!detachedLateSetterResult.verified && detachedLateSetterResult.failure == .timedOut, "detached setter succeeding after deadline must refuse (Sol B3)")
        let armedAppTimeouts = detachedLateSetterArmed.withLock { $0 }
        #expect(armedAppTimeouts.count == 1, "setter must run on the actual detached application element")
        if let appTimeout = armedAppTimeouts.first {
            #expect(abs(appTimeout - 0.035) < 0.001, "timeout must be computed AFTER application element creation (35 ms remaining)")
        }
        #expect(detachedLateSetterReads.withLock { $0 } == 0, "detached extrasBar attribute read must NOT run when setter ends past deadline (Sol B3, M11ah)")

        // Detached extras-bar setter error keeps setter-error refusal with ZERO extrasBar attribute reads.
        virtualNow.withLock { $0 = baseNow }
        let detachedSetterErrReads = OSAllocatedUnfairLock(initialState: 0)
        let detachedSetterErrReader = makeReader(
            table: detachedNodes,
            extrasBar: { _ in
                detachedSetterErrReads.withLock { $0 += 1 }
                return .value(namedBar)
            },
            setTimeoutOverride: { node, _ in
                node.role == kAXApplicationRole ? .invalidUIElement : .success
            }
        )
        let detachedSetterErrResult = AXStatusItemMatch.verifyContainerInTap(
            container: detachedNamedInBar,
            hitLeaf: detachedNamedInBar,
            expectedPoint: defaultFrame.center,
            isExpectedPID: { $0 == Self.multiAppPID },
            match: namedMatch,
            reader: detachedSetterErrReader,
            deadline: deadline
        )
        #expect(!detachedSetterErrResult.verified && detachedSetterErrResult.failure == .axError(.invalidUIElement), "detached setter error must fail closed")
        #expect(detachedSetterErrReads.withLock { $0 } == 0, "detached extrasBar read must not run after setter error")

        // Three-message frame path: AXFrame unsupported -> re-arm before AXPosition -> re-arm before AXSize.
        virtualNow.withLock { $0 = baseNow }
        let frameTrace = OSAllocatedUnfairLock<[(String, Float)]>(initialState: [])
        let lastArmed = OSAllocatedUnfairLock<Float>(initialState: -1)
        let threeMsgReader = makeReader(
            table: nodes,
            extrasBar: { _ in .value(sharedBar) },
            axFrameOverride: { _ in
                frameTrace.withLock { $0.append(("AXFrame", lastArmed.withLock { $0 })) }
                virtualNow.withLock { $0 += .milliseconds(15) }
                return .unsupported
            },
            positionOverride: { node in
                frameTrace.withLock { $0.append(("AXPosition", lastArmed.withLock { $0 })) }
                virtualNow.withLock { $0 += .milliseconds(15) }
                return .value(node.frame.origin)
            },
            sizeOverride: { node in
                frameTrace.withLock { $0.append(("AXSize", lastArmed.withLock { $0 })) }
                virtualNow.withLock { $0 += .milliseconds(5) }
                return .value(node.frame.size)
            },
            setTimeoutOverride: { _, timeout in
                lastArmed.withLock { $0 = timeout }
                return .success
            }
        )
        let threeMsgResult = AXStatusItemMatch.verifyContainerInTap(
            container: ownItem,
            hitLeaf: leaf,
            expectedPoint: defaultFrame.center,
            isExpectedPID: { $0 == Self.multiAppPID },
            match: namedMatch,
            reader: threeMsgReader,
            deadline: deadline
        )
        #expect(threeMsgResult.verified && threeMsgResult.failure == nil)
        let recordedFrameSteps = frameTrace.withLock { $0 }
        #expect(recordedFrameSteps.map(\.0) == ["AXFrame", "AXPosition", "AXSize"])
        #expect(abs(recordedFrameSteps[0].1 - 0.05) < 0.001, "AXFrame armed to 50 ms")
        #expect(abs(recordedFrameSteps[1].1 - 0.035) < 0.001, "AXPosition re-armed to 35 ms remaining")
        #expect(abs(recordedFrameSteps[2].1 - 0.020) < 0.001, "AXSize re-armed to 20 ms remaining")

        // AXFrame returning .absent (.noValue) does NOT fall back to AXPosition/AXSize:
        virtualNow.withLock { $0 = baseNow }
        let noFallbackCalls = OSAllocatedUnfairLock(initialState: 0)
        let absentFrameReader = makeReader(
            table: nodes,
            extrasBar: { _ in .value(sharedBar) },
            axFrameOverride: { _ in .absent },
            positionOverride: { _ in noFallbackCalls.withLock { $0 += 1 }; return .absent },
            sizeOverride: { _ in noFallbackCalls.withLock { $0 += 1 }; return .absent }
        )
        let absentFrameRes = AXStatusItemMatch.verifyContainerInTap(
            container: ownItem, hitLeaf: leaf, expectedPoint: defaultFrame.center,
            isExpectedPID: { $0 == Self.multiAppPID }, match: namedMatch, reader: absentFrameReader, deadline: deadline
        )
        #expect(!absentFrameRes.verified && absentFrameRes.failure == nil)
        #expect(noFallbackCalls.withLock { $0 } == 0, "AXFrame .noValue must never trigger AXPosition/AXSize fallback")

        // Remainder below 5 ms floor before AXSize: declines without rounding up and sends ZERO AXSize message!
        virtualNow.withLock { $0 = baseNow }
        let sizeCalledBelowFloor = OSAllocatedUnfairLock(initialState: 0)
        let armedTimeoutsFloor = OSAllocatedUnfairLock<[Float]>(initialState: [])
        let belowFloorReader = makeReader(
            table: nodes,
            extrasBar: { _ in .value(sharedBar) },
            axFrameOverride: { _ in
                virtualNow.withLock { $0 = baseNow + .milliseconds(25) }
                return .unsupported
            },
            positionOverride: { node in
                // Leaves exactly 4 ms (< 5 ms floor) before AXSize!
                virtualNow.withLock { $0 = deadline - .milliseconds(4) }
                return .value(node.frame.origin)
            },
            sizeOverride: { node in
                sizeCalledBelowFloor.withLock { $0 += 1 }
                return .value(node.frame.size)
            },
            setTimeoutOverride: { _, timeout in
                armedTimeoutsFloor.withLock { $0.append(timeout) }
                return .success
            }
        )
        let belowFloorResult = AXStatusItemMatch.verifyContainerInTap(
            container: ownItem, hitLeaf: leaf, expectedPoint: defaultFrame.center,
            isExpectedPID: { $0 == Self.multiAppPID }, match: namedMatch, reader: belowFloorReader, deadline: deadline
        )
        #expect(!belowFloorResult.verified && belowFloorResult.failure == .timedOut, "remainder below 5 ms floor must decline without rounding up (Blocking 3)")
        #expect(sizeCalledBelowFloor.withLock { $0 } == 0, "AXSize must never be sent when remaining time is below the 5 ms floor")
        #expect(armedTimeoutsFloor.withLock { $0.allSatisfy { $0 >= AXPrimitives.minimumElementMessagingTimeout } })

        // Failing messaging timeout setter fails closed immediately as .axError without sending AX messages!
        virtualNow.withLock { $0 = baseNow }
        let pidCallsOnSetterErr = OSAllocatedUnfairLock(initialState: 0)
        let failingSetterReader = makeReader(
            table: nodes,
            extrasBar: { _ in .value(sharedBar) },
            pidOverride: { node in
                pidCallsOnSetterErr.withLock { $0 += 1 }
                return .value(node.pid)
            },
            setTimeoutOverride: { _, _ in .invalidUIElement }
        )
        let setterErrResult = AXStatusItemMatch.verifyContainerInTap(
            container: ownItem, hitLeaf: leaf, expectedPoint: defaultFrame.center,
            isExpectedPID: { $0 == Self.multiAppPID }, match: namedMatch, reader: failingSetterReader, deadline: deadline
        )
        #expect(!setterErrResult.verified && setterErrResult.failure == .axError(.invalidUIElement), "failing timeout setter must fail closed (Blocking 3)")
        #expect(pidCallsOnSetterErr.withLock { $0 } == 0, "no AX message may be sent after setter error")

        // Fast AX error (.cannotComplete) while clock is still at T=0 MUST NOT flatten into absence!
        virtualNow.withLock { $0 = baseNow }
        let fastParentErrorReader = makeReader(
            table: detachedNodes,
            extrasBar: { _ in .value(ownBar) },
            parentOverride: { _ in .error(.cannotComplete) }
        )
        let fastErrorWalk = AXStatusItemMatch.inspectHitTestNode(
            detachedItem,
            reader: fastParentErrorReader,
            deadline: deadline
        )
        #expect(fastErrorWalk.failure == .axError(.cannotComplete), "fast AX error on parent must stay .axError, never .absent (R1)")
        #expect(!fastErrorWalk.isConfirmedContainer)
        #expect(!genericMatch.matchesHitTest(fastErrorWalk))

        let fastFrameErrorReader = makeReader(
            table: nodes,
            extrasBar: { _ in .value(sharedBar) },
            axFrameOverride: { _ in .error(.invalidUIElement) }
        )
        let fastFrameErrorResult = AXStatusItemMatch.verifyContainerInTap(
            container: ownItem,
            hitLeaf: leaf,
            expectedPoint: defaultFrame.center,
            isExpectedPID: { $0 == Self.multiAppPID },
            match: namedMatch,
            reader: fastFrameErrorReader,
            deadline: deadline
        )
        #expect(!fastFrameErrorResult.verified)
        #expect(fastFrameErrorResult.failure == .axError(.invalidUIElement), "fast in-tap AX error must refuse as .axError (R1)")

        // Timeout at the VERY LAST read (reading bar child's labels at the final step of verifyContainerInTap):
        virtualNow.withLock { $0 = baseNow }
        let labelCalls = OSAllocatedUnfairLock(initialState: 0)
        let lastReadTimeoutReader = makeReader(
            table: nodes,
            extrasBar: { _ in .value(sharedBar) },
            labelsOverride: { node, _, _ in
                let call = labelCalls.withLock { value -> Int in
                    value += 1
                    return value
                }
                // Call 1: containerLabels, Call 2: leafLabels, Call 3: final bar child's labels -> clock crosses deadline!
                if call == 3 {
                    virtualNow.withLock { $0 = deadline + .milliseconds(1) }
                }
                return .labels(node.labels)
            }
        )
        let lastReadTimeoutResult = AXStatusItemMatch.verifyContainerInTap(
            container: ownItem,
            hitLeaf: leaf,
            expectedPoint: defaultFrame.center,
            isExpectedPID: { $0 == Self.multiAppPID },
            match: namedMatch,
            reader: lastReadTimeoutReader,
            deadline: deadline
        )
        #expect(!lastReadTimeoutResult.verified, "timeout on the very last read must fail closed (R1)")
        #expect(lastReadTimeoutResult.failure == .timedOut)

        // 6d. R2 + Opus S3: verifyContainerInTap covers happy path, nil/empty bar children, wrong PID,
        //     X-only shift, Y-only shift, unconfirmed container role/parent, same-PID substitution at
        //     identical (X, Y), and final post-inspection deadline expiry.
        virtualNow.withLock { $0 = baseNow }
        let happyTapResult = AXStatusItemMatch.verifyContainerInTap(
            container: ownItem,
            hitLeaf: leaf,
            expectedPoint: defaultFrame.center,
            isExpectedPID: { $0 == Self.multiAppPID },
            match: namedMatch,
            reader: reader,
            deadline: deadline
        )
        #expect(happyTapResult.verified && happyTapResult.failure == nil)

        // Wrong PID (Opus S3):
        let wrongPIDResult = AXStatusItemMatch.verifyContainerInTap(
            container: ownItem, hitLeaf: leaf, expectedPoint: defaultFrame.center,
            isExpectedPID: { _ in false }, match: namedMatch, reader: reader, deadline: deadline
        )
        #expect(!wrongPIDResult.verified && wrongPIDResult.failure == nil, "wrong PID must refuse in-tap verification")

        // X-only shift at identical Y (Opus S3):
        let xShiftedReader = makeReader(
            table: nodes,
            extrasBar: { _ in .value(sharedBar) },
            axFrameOverride: { _ in .value(CGRect(x: 960, y: 2, width: 28, height: 24)) }
        )
        let xShiftedResult = AXStatusItemMatch.verifyContainerInTap(
            container: ownItem, hitLeaf: leaf, expectedPoint: defaultFrame.center,
            isExpectedPID: { $0 == Self.multiAppPID }, match: namedMatch, reader: xShiftedReader, deadline: deadline
        )
        #expect(!xShiftedResult.verified && xShiftedResult.failure == nil, "X-only shift at identical Y must refuse in-tap verification")

        // Unconfirmed container (role != AXMenuBarItem and parent != AXMenuBar, Opus S3):
        let unconfirmedContainerReader = makeReader(
            table: nodes,
            extrasBar: { _ in .value(sharedBar) },
            roleOverride: { _ in .value(kAXGroupRole) },
            parentOverride: { _ in .absent }
        )
        let unconfirmedContainerResult = AXStatusItemMatch.verifyContainerInTap(
            container: ownItem, hitLeaf: leaf, expectedPoint: defaultFrame.center,
            isExpectedPID: { $0 == Self.multiAppPID }, match: namedMatch, reader: unconfirmedContainerReader, deadline: deadline
        )
        #expect(!unconfirmedContainerResult.verified && unconfirmedContainerResult.failure == nil, "unconfirmed container role/parent must refuse in-tap verification")

        // Nil (.absent) and empty (.value([])) bar children both refuse cleanly.
        let absentChildrenReader = makeReader(table: nodes, extrasBar: { _ in .value(sharedBar) }, childrenOverride: { _ in .absent })
        let absentChildrenResult = AXStatusItemMatch.verifyContainerInTap(
            container: ownItem, hitLeaf: leaf, expectedPoint: defaultFrame.center,
            isExpectedPID: { $0 == Self.multiAppPID }, match: namedMatch, reader: absentChildrenReader, deadline: deadline
        )
        #expect(!absentChildrenResult.verified && absentChildrenResult.failure == nil, "nil (.absent) bar children must refuse")

        let emptyChildrenReader = makeReader(table: nodes, extrasBar: { _ in .value(sharedBar) }, childrenOverride: { _ in .value([]) })
        let emptyChildrenResult = AXStatusItemMatch.verifyContainerInTap(
            container: ownItem, hitLeaf: leaf, expectedPoint: defaultFrame.center,
            isExpectedPID: { $0 == Self.multiAppPID }, match: namedMatch, reader: emptyChildrenReader, deadline: deadline
        )
        #expect(!emptyChildrenResult.verified && emptyChildrenResult.failure == nil, "empty bar children must refuse")

        // Same-PID substitution at identical (X, Y): live bar now holds nodeB (id 99, same PID, same frame, same label).
        let substitutedSibling = FakeAXNode(id: 99, role: kAXMenuBarItemRole, parentID: 1, pid: Self.multiAppPID, labels: .init(title: "Alpha"), childIDs: [], frame: defaultFrame)
        let substitutedReader = makeReader(
            table: nodes.merging([99: substitutedSibling]) { _, new in new },
            extrasBar: { _ in .value(sharedBar) },
            childrenOverride: { node in node.id == 1 ? .value([substitutedSibling]) : .value([]) }
        )
        let substitutedResult = AXStatusItemMatch.verifyContainerInTap(
            container: ownItem, hitLeaf: leaf, expectedPoint: defaultFrame.center,
            isExpectedPID: { $0 == Self.multiAppPID }, match: namedMatch, reader: substitutedReader, deadline: deadline
        )
        #expect(!substitutedResult.verified, "same-PID substitution at identical (X, Y) must fail CFEqual bar membership")

        // Y-only shift at identical X: frame moves from y=[2, 26] to y=[40, 64] while X remains [900, 928].
        let yShiftedReader = makeReader(
            table: nodes,
            extrasBar: { _ in .value(sharedBar) },
            axFrameOverride: { _ in .value(CGRect(x: 900, y: 40, width: 28, height: 24)) }
        )
        let yShiftedResult = AXStatusItemMatch.verifyContainerInTap(
            container: ownItem, hitLeaf: leaf, expectedPoint: defaultFrame.center,
            isExpectedPID: { $0 == Self.multiAppPID }, match: namedMatch, reader: yShiftedReader, deadline: deadline
        )
        #expect(!yShiftedResult.verified, "Y-only shift at identical X must refuse in-tap verification")

        // Final post-inspection deadline check (M11y, Sol S1): drive the clock deterministically from the
        // last matched-member label read (call #3). Post-label now() call #1 is readNodeLabels's expiry
        // check (passes), call #2 is buildConfirmedInspection's expiry check (passes), and call #3 is
        // verifyContainerInTap's final post-inspection check (expires!). Independent of whether M11y exists.
        let finalExpiryLabelCalls = OSAllocatedUnfairLock(initialState: 0)
        let lastMemberLabelReadDone = OSAllocatedUnfairLock(initialState: false)
        let postLabelNowCalls = OSAllocatedUnfairLock(initialState: 0)
        let finalExpiryReader = AXStatusItemMatch.HitTestTreeReader<FakeAXNode>(
            isEqual: reader.isEqual,
            role: reader.role,
            parent: reader.parent,
            pid: reader.pid,
            children: reader.children,
            axFrame: reader.axFrame,
            position: reader.position,
            size: reader.size,
            applicationElement: reader.applicationElement,
            extrasBar: reader.extrasBar,
            extractLabels: { node, _, _ in
                let call = finalExpiryLabelCalls.withLock { value -> Int in
                    value += 1
                    return value
                }
                if call == 3 {
                    lastMemberLabelReadDone.withLock { $0 = true }
                }
                return .labels(node.labels)
            },
            setMessagingTimeout: reader.setMessagingTimeout,
            now: {
                guard lastMemberLabelReadDone.withLock({ $0 }) else { return baseNow }
                let postCall = postLabelNowCalls.withLock { value -> Int in
                    value += 1
                    return value
                }
                return postCall >= 3 ? (deadline + .milliseconds(1)) : baseNow
            }
        )
        let finalExpiryResult = AXStatusItemMatch.verifyContainerInTap(
            container: ownItem, hitLeaf: leaf, expectedPoint: defaultFrame.center,
            isExpectedPID: { $0 == Self.multiAppPID }, match: namedMatch, reader: finalExpiryReader, deadline: deadline
        )
        #expect(finalExpiryLabelCalls.withLock { $0 } == 3)
        #expect(postLabelNowCalls.withLock { $0 } == 3, "must pass readNodeLabels (#1) and buildConfirmedInspection (#2) and expire at verifyContainerInTap (#3)")
        #expect(!finalExpiryResult.verified && finalExpiryResult.failure == .timedOut, "final post-inspection deadline check must fail closed (M11y)")

        // Direct timedOut failure inspection rejected by matchesHitTest (M11r).
        let timedOutConfirmed = AXStatusItemMatch.HitTestInspection(
            isConfirmedContainer: true,
            containerLabels: AXRawElementLabels(title: "Alpha"),
            leafLabels: nil,
            barChildrenLabels: [AXRawElementLabels(title: "Alpha")],
            containerBarIndex: 0,
            failure: .timedOut
        )
        #expect(!namedMatch.matchesHitTest(timedOutConfirmed), "matchesHitTest must reject timedOut inspection directly (M11r)")
    }

    @Test("Synthetic click verifies AX-space drawn copy on mirrored display, refuses unanswered hits (R2), pins volatile ID through aim (R3), and runs production in-tap continuity gates (Opus S2)")
    func syntheticClickMirroredDisplayAimAndInTapContinuityGates() async throws {
        let display1 = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let soleItem = Self.item(bundle: "com.example.solo", title: "Solo", pid: Self.singleAppPID, windowID: 501, x: 900)
        let soleSeat = MenuBarAgentWindow.Entry(ownerPID: Self.singleAppPID, frame: soleItem.bounds)
        let axSpaceCenter = soleItem.bounds.center
        let mirroredPoint = CGPoint(x: axSpaceCenter.x + 1920, y: axSpaceCenter.y)

        // 1. Second-display mirrored ClickAim (M11p) through production verifyContainerSynchronously (Opus S2):
        //    hit-tests AX-space real copy TWICE (aim + post-settle, NEVER inside the tap), computes
        //    ClickAim.point ONCE, verifies in-tap through injected treeReader, and posts at mirroredPoint.
        let (mirrorState, _) = try makeVisibleTileWorld(items: [soleItem])
        let mirrorReader = ClickBoundsRead.TestReader(
            ownApp: { _ in [soleItem] },
            everyApp: { [soleItem] },
            drawnBar: { [soleSeat] },
            displays: { [display1] }
        )
        let aimCalls = OSAllocatedUnfairLock(initialState: 0)
        let hitPoints = OSAllocatedUnfairLock<[CGPoint]>(initialState: [])
        let inTapFrameReads = OSAllocatedUnfairLock(initialState: 0)
        let warpedPoints = OSAllocatedUnfairLock<[CGPoint]>(initialState: [])
        let postedLocations = OSAllocatedUnfairLock<[CGPoint]>(initialState: [])
        let downCount1 = OSAllocatedUnfairLock(initialState: 0)
        let upCount1 = OSAllocatedUnfairLock(initialState: 0)
        let soloBarElem = AXElement(AXUIElementCreateApplication(1))
        let soloItemElem = AXElement(AXUIElementCreateApplication(Self.singleAppPID))
        let soloBounds = soleItem.bounds
        let soloPID = Self.singleAppPID
        let mirrorHooks = MenuBarItemDirectPresser.DirectPressHooks(
            isTrusted: { true },
            hitElement: { point in
                hitPoints.withLock { $0.append(point) }
                // AX only answers on the real AX-space display, NEVER on the mirrored display!
                guard abs(point.x - axSpaceCenter.x) < 0.5, abs(point.y - axSpaceCenter.y) < 0.5 else {
                    return nil
                }
                return (soloItemElem.raw, soloPID)
            },
            treeReader: {
                AXStatusItemMatch.HitTestTreeReader<AXUIElement>(
                    isEqual: { CFEqual($0, $1) },
                    role: { CFEqual($0, soloBarElem.raw) ? .value(kAXMenuBarRole) : .value(kAXMenuBarItemRole) },
                    parent: { CFEqual($0, soloBarElem.raw) ? .absent : .value(soloBarElem.raw) },
                    pid: { _ in .value(soloPID) },
                    children: { CFEqual($0, soloBarElem.raw) ? .value([soloItemElem.raw]) : .value([]) },
                    axFrame: { _ in
                        inTapFrameReads.withLock { $0 += 1 }
                        return .value(soloBounds)
                    },
                    position: { _ in .value(soloBounds.origin) },
                    size: { _ in .value(soloBounds.size) },
                    applicationElement: { AXUIElementCreateApplication($0) },
                    extrasBar: { _ in .value(soloBarElem.raw) },
                    extractLabels: { elem, _, _ in
                        .labels(CFEqual(elem, soloItemElem.raw) ? AXRawElementLabels(title: "Solo") : AXRawElementLabels())
                    },
                    setMessagingTimeout: { _, _ in .success },
                    now: { .now }
                )
            }
        )
        let mirrorPointer = MenuBarItemManager.SyntheticPointerHook(
            warp: { point in warpedPoints.withLock { $0.append(point) } },
            hide: {},
            show: {},
            settle: {}
        )
        try await ClickAim.$pointOverride.withValue({ _ in
            let count = aimCalls.withLock { $0 += 1; return $0 }
            // If ClickAim.point were recomputed after verification, return a different point so assertions catch it.
            return count == 1 ? mirroredPoint : CGPoint(x: 9999, y: 99)
        }) {
            try await ClickBoundsRead.$testReader.withValue(mirrorReader) {
                try await MenuBarItemDirectPresser.$testHooks.withValue(mirrorHooks) {
                    try await MenuBarItemManager.$syntheticBudgetOverride.withValue({ true }) {
                        try await MenuBarItemManager.$syntheticPointerOverride.withValue(mirrorPointer) {
                            try await MenuBarItemManager.$sessionEventPostOverride.withValue({ event in
                                upCount1.withLock { $0 += 1 }
                                postedLocations.withLock { $0.append(event.location) }
                            }) {
                                try await MenuBarItemManager.$eventContinuationRunnerOverride.withValue(
                                    Self.makeSafeSyntheticRunner(
                                        manager: mirrorState.itemManager,
                                        postedCount: downCount1,
                                        onPostedEvent: { event in
                                            postedLocations.withLock { $0.append(event.location) }
                                        }
                                    )
                                ) {
                                    try await mirrorState.itemManager.postClickEvents(
                                        item: soleItem,
                                        mouseButton: .right,
                                        modifiers: [],
                                        authorization: .unconstrained()
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
        #expect(aimCalls.withLock { $0 } == 1, "ClickAim.point must be computed exactly once and never recomputed after verification")
        let recordedHits = hitPoints.withLock { $0 }
        #expect(recordedHits.count == 2, "hit-testing must run only in aim and post-settle, NEVER inside the tap (R1, Opus S2)")
        #expect(recordedHits.allSatisfy { abs($0.x - axSpaceCenter.x) < 0.5 }, "hit-testing must target the AX-space real copy")
        #expect(inTapFrameReads.withLock { $0 } == 1, "production verifyContainerSynchronously must run inside the tap via treeReader")
        #expect(warpedPoints.withLock { $0.first } == mirroredPoint, "pointer must warp to exact verified mirrored point")
        let locations = postedLocations.withLock { $0 }
        #expect(downCount1.withLock { $0 } == 1, "mouse-down must post once")
        #expect(upCount1.withLock { $0 } == 2, "unconditional session mouse-up must post twice")
        #expect(locations.count == 3)
        #expect(locations.allSatisfy { abs($0.x - mirroredPoint.x) < 0.5 }, "posted CGEvent must land at exact verified point")

        // 1b. Blocking 4 (Sol B3, R3): production volatile tag (`Item`) pins explicit ID "dato.clock"
        //     at aim via verifyHitElement -> verifiedClickAim; if the container later drops its ID
        //     and the leaf reports "dato.calendar" (same title "14:23"), post-settle refuses!
        let datoItem = Self.item(
            bundle: "com.sindresorhus.Dato",
            title: MenuBarItemTag.volatileTitlePlaceholder,
            pid: Self.singleAppPID,
            windowID: 515,
            x: 900
        )
        let datoSeat = MenuBarAgentWindow.Entry(ownerPID: Self.singleAppPID, frame: datoItem.bounds)
        let datoBoundsReader = ClickBoundsRead.TestReader(
            ownApp: { _ in [datoItem] },
            everyApp: { [datoItem] },
            drawnBar: { [datoSeat] },
            displays: { [display1] }
        )
        let (datoState, _) = try makeVisibleTileWorld(items: [datoItem])
        let datoBarElem = AXElement(AXUIElementCreateApplication(1))
        let datoContainerElem = AXElement(AXUIElementCreateApplication(Self.singleAppPID))
        let datoLeafElem = AXElement(AXUIElementCreateApplication(Self.singleAppPID + 200))
        let datoBounds = datoItem.bounds
        let datoDrifted = OSAllocatedUnfairLock(initialState: false)
        let datoPosted = OSAllocatedUnfairLock(initialState: 0)
        let datoHooks = MenuBarItemDirectPresser.DirectPressHooks(
            isTrusted: { true },
            hitElement: { _ in (datoLeafElem.raw, soloPID) },
            treeReader: {
                AXStatusItemMatch.HitTestTreeReader<AXUIElement>(
                    isEqual: { CFEqual($0, $1) },
                    role: { elem in
                        if CFEqual(elem, datoBarElem.raw) { return .value(kAXMenuBarRole) }
                        if CFEqual(elem, datoContainerElem.raw) { return .value(kAXMenuBarItemRole) }
                        return .value(kAXImageRole)
                    },
                    parent: { elem in
                        if CFEqual(elem, datoLeafElem.raw) { return .value(datoContainerElem.raw) }
                        if CFEqual(elem, datoContainerElem.raw) { return .value(datoBarElem.raw) }
                        return .absent
                    },
                    pid: { _ in .value(soloPID) },
                    children: { CFEqual($0, datoBarElem.raw) ? .value([datoContainerElem.raw]) : .value([]) },
                    axFrame: { _ in .value(datoBounds) },
                    position: { _ in .value(datoBounds.origin) },
                    size: { _ in .value(datoBounds.size) },
                    applicationElement: { AXUIElementCreateApplication($0) },
                    extrasBar: { _ in .value(datoBarElem.raw) },
                    extractLabels: { elem, _, _ in
                        if !datoDrifted.withLock({ $0 }) {
                            return .labels(AXRawElementLabels(identifier: "dato.clock", title: "14:22"))
                        }
                        if CFEqual(elem, datoLeafElem.raw) {
                            return .labels(AXRawElementLabels(identifier: "dato.calendar", title: "14:23"))
                        }
                        return .labels(AXRawElementLabels(title: "14:23"))
                    },
                    setMessagingTimeout: { _, _ in .success },
                    now: { .now }
                )
            }
        )
        let datoDriftPointer = MenuBarItemManager.SyntheticPointerHook(
            warp: { _ in },
            hide: {},
            show: {},
            settle: { datoDrifted.withLock { $0 = true } }
        )
        do {
            try await ClickBoundsRead.$testReader.withValue(datoBoundsReader) {
                try await MenuBarItemDirectPresser.$testHooks.withValue(datoHooks) {
                    try await MenuBarItemManager.$syntheticBudgetOverride.withValue({ true }) {
                        try await MenuBarItemManager.$syntheticPointerOverride.withValue(datoDriftPointer) {
                            try await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in datoPosted.withLock { $0 += 1 } }) {
                                try await MenuBarItemManager.$eventContinuationRunnerOverride.withValue(
                                    Self.makeSafeSyntheticRunner(manager: datoState.itemManager, postedCount: datoPosted)
                                ) {
                                    try await datoState.itemManager.postClickEvents(
                                        item: datoItem,
                                        mouseButton: .right,
                                        modifiers: [],
                                        authorization: .unconstrained()
                                    )
                                }
                            }
                        }
                    }
                }
            }
            Issue.record("Expected EventError.identityUnverified when aim-pinned dato.clock drifts to leaf dato.calendar")
        } catch MenuBarItemManager.EventError.identityUnverified {
            // Expected refusal via aim-pinned explicit ID (Blocking 4, Sol B3).
        }
        #expect(datoPosted.withLock { $0 } == 0)

        // 2. R2 (unanswered/unconfirmed hits refuse): even a sole-item app with a settled drawn seat refuses when
        //    AX hit-test returns nil (unanswered) OR returns an unconfirmed container!
        let (soleState, _) = try makeVisibleTileWorld(items: [soleItem])
        let quietPointer = MenuBarItemManager.SyntheticPointerHook(warp: { _ in }, hide: {}, show: {}, settle: {})
        let refusalHooks: [(String, MenuBarItemDirectPresser.DirectPressHooks)] = [
            (
                "unanswered nil hit-test",
                MenuBarItemDirectPresser.DirectPressHooks(isTrusted: { true }, hitElement: { _ in nil })
            ),
            (
                "unconfirmed container hit-test",
                MenuBarItemDirectPresser.DirectPressHooks(
                    isTrusted: { true },
                    hitElement: { _ in (AXUIElementCreateApplication(Self.singleAppPID), Self.singleAppPID) },
                    inspectElement: { _ in
                        AXStatusItemMatch.HitTestInspection(
                            isConfirmedContainer: false,
                            containerLabels: AXRawElementLabels(title: "Solo"),
                            leafLabels: nil,
                            barChildrenLabels: [AXRawElementLabels(title: "Solo")],
                            containerBarIndex: 0
                        )
                    }
                )
            ),
            (
                "wrong PID hit-test",
                MenuBarItemDirectPresser.DirectPressHooks(
                    isTrusted: { true },
                    hitElement: { _ in (AXUIElementCreateApplication(9999), 9999) }
                )
            ),
        ]
        for (reason, hooks) in refusalHooks {
            let budgetUsed = OSAllocatedUnfairLock(initialState: 0)
            let posted = OSAllocatedUnfairLock(initialState: 0)
            do {
                try await ClickBoundsRead.$testReader.withValue(mirrorReader) {
                    try await MenuBarItemDirectPresser.$testHooks.withValue(hooks) {
                        try await MenuBarItemManager.$syntheticBudgetOverride.withValue({
                            budgetUsed.withLock { $0 += 1 }
                            return true
                        }) {
                            try await MenuBarItemManager.$syntheticPointerOverride.withValue(quietPointer) {
                                try await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in posted.withLock { $0 += 1 } }) {
                                    try await MenuBarItemManager.$eventContinuationRunnerOverride.withValue(
                                        Self.makeSafeSyntheticRunner(manager: soleState.itemManager, postedCount: posted)
                                    ) {
                                        try await soleState.itemManager.postClickEvents(
                                            item: soleItem,
                                            mouseButton: .right,
                                            modifiers: [],
                                            authorization: .unconstrained()
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
                Issue.record("Expected EventError.identityUnverified for \(reason)")
            } catch MenuBarItemManager.EventError.identityUnverified {
                // Expected refusal (R2).
            }
            #expect(budgetUsed.withLock { $0 } == 0, "must refuse \(reason) before spending synthetic budget")
            #expect(posted.withLock { $0 } == 0)
        }

        // 3. R2 (M11t): Post-settle CFEqual identity continuity check refuses element substitution at
        //    identical (X, Y) even when both elements pass isPressable and matchesHitTest!
        let dualPIDItem = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.solo"), title: "Solo", windowID: 509, instanceIndex: 0),
            windowID: 509,
            ownerPID: Self.singleAppPID,
            sourcePID: Self.singleAppPID + 1,
            bounds: soleItem.bounds,
            title: "Solo",
            isOnScreen: true
        )
        let dualSeat = MenuBarAgentWindow.Entry(ownerPID: Self.singleAppPID, frame: dualPIDItem.bounds)
        let dualReader = ClickBoundsRead.TestReader(
            ownApp: { _ in [dualPIDItem] },
            everyApp: { [dualPIDItem] },
            drawnBar: { [dualSeat] },
            displays: { [display1] }
        )
        let (dualState, _) = try makeVisibleTileWorld(items: [dualPIDItem])
        let swappedDuringSettle = OSAllocatedUnfairLock(initialState: false)
        let enteredContinuity = OSAllocatedUnfairLock(initialState: 0)
        let postedContinuity = OSAllocatedUnfairLock(initialState: 0)
        let continuityBarElem = AXElement(AXUIElementCreateApplication(1))
        let continuityElem1 = AXElement(AXUIElementCreateApplication(Self.singleAppPID))
        let continuityElem2 = AXElement(AXUIElementCreateApplication(Self.singleAppPID + 1))
        let continuityPID1 = Self.singleAppPID
        let continuityPID2 = Self.singleAppPID + 1
        let dualBounds = dualPIDItem.bounds
        let continuityHooks = MenuBarItemDirectPresser.DirectPressHooks(
            isTrusted: { true },
            hitElement: { _ in
                if swappedDuringSettle.withLock({ $0 }) {
                    return (continuityElem2.raw, continuityPID2)
                }
                return (continuityElem1.raw, continuityPID1)
            },
            treeReader: {
                AXStatusItemMatch.HitTestTreeReader<AXUIElement>(
                    isEqual: { CFEqual($0, $1) },
                    role: { CFEqual($0, continuityBarElem.raw) ? .value(kAXMenuBarRole) : .value(kAXMenuBarItemRole) },
                    parent: { CFEqual($0, continuityBarElem.raw) ? .absent : .value(continuityBarElem.raw) },
                    pid: { CFEqual($0, continuityElem2.raw) ? .value(continuityPID2) : .value(continuityPID1) },
                    children: { elem in
                        guard CFEqual(elem, continuityBarElem.raw) else { return .value([]) }
                        return .value([swappedDuringSettle.withLock { $0 } ? continuityElem2.raw : continuityElem1.raw])
                    },
                    axFrame: { _ in .value(dualBounds) },
                    position: { _ in .value(dualBounds.origin) },
                    size: { _ in .value(dualBounds.size) },
                    applicationElement: { AXUIElementCreateApplication($0) },
                    extrasBar: { _ in .value(continuityBarElem.raw) },
                    extractLabels: { elem, _, _ in
                        .labels(CFEqual(elem, continuityBarElem.raw) ? AXRawElementLabels() : AXRawElementLabels(title: "Solo"))
                    },
                    setMessagingTimeout: { _, _ in .success },
                    now: { .now }
                )
            }
        )
        // The no-tree path must refuse before selecting the live-reader factory.
        let liveFactoryCalls = OSAllocatedUnfairLock(initialState: 0)
        let inertTreeReader = try #require(continuityHooks.treeReader)
        let spyLiveTreeReader: @Sendable () -> AXStatusItemMatch.HitTestTreeReader<AXUIElement> = {
            liveFactoryCalls.withLock { $0 += 1 }
            return inertTreeReader()
        }
        let noTreeReaderHooks = MenuBarItemDirectPresser.DirectPressHooks(
            isTrusted: { true },
            hitElement: { _ in (continuityElem1.raw, continuityPID1) }
        )
        let closedWithoutTreeReader = MenuBarItemDirectPresser.$liveTreeReaderFactoryForTesting.withValue(spyLiveTreeReader) {
            MenuBarItemDirectPresser.$testHooks.withValue(noTreeReaderHooks) {
                MenuBarItemDirectPresser.verifyContainerSynchronously(
                    MenuBarItemDirectPresser.VerifiedAimElement(
                        hitElement: continuityElem1,
                        containerElement: continuityElem1,
                        ownerPID: continuityPID1,
                        ownerIsSameApp: false,
                        observedExplicitIdentifier: nil
                    ),
                    at: dualBounds.center,
                    for: dualPIDItem,
                    match: AXStatusItemMatch(item: dualPIDItem, hasKnownSiblings: false)
                )
            }
        }
        #expect(!closedWithoutTreeReader, "testHooks without treeReader must fail closed")
        #expect(liveFactoryCalls.withLock { $0 } == 0, "testHooks without treeReader must skip the live-reader factory")
        let swapSettlePointer = MenuBarItemManager.SyntheticPointerHook(
            warp: { _ in },
            hide: {},
            show: {},
            settle: { swappedDuringSettle.withLock { $0 = true } }
        )
        do {
            try await ClickBoundsRead.$testReader.withValue(dualReader) {
                try await MenuBarItemDirectPresser.$testHooks.withValue(continuityHooks) {
                    try await MenuBarItemManager.$syntheticBudgetOverride.withValue({ true }) {
                        try await MenuBarItemManager.$syntheticPointerOverride.withValue(swapSettlePointer) {
                            try await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in postedContinuity.withLock { $0 += 1 } }) {
                                try await MenuBarItemManager.$eventContinuationRunnerOverride.withValue(
                                    Self.makeSafeSyntheticRunner(
                                        manager: dualState.itemManager,
                                        postedCount: postedContinuity,
                                        onEnter: { _ in enteredContinuity.withLock { $0 += 1 } }
                                    )
                                ) {
                                    try await dualState.itemManager.postClickEvents(
                                        item: dualPIDItem,
                                        mouseButton: .right,
                                        modifiers: [],
                                        authorization: .unconstrained()
                                    )
                                }
                            }
                        }
                    }
                }
            }
            Issue.record("Expected EventError.identityUnverified when post-settle container is not CFEqual to aimed container (M11t)")
        } catch MenuBarItemManager.EventError.identityUnverified {
            // Expected CFEqual continuity refusal.
        }
        #expect(enteredContinuity.withLock { $0 } == 0, "post-settle CFEqual continuity must refuse BEFORE entry runner (M11t)")
        #expect(postedContinuity.withLock { $0 } == 0)

        // 4. R1 + R2 (M11q, Opus S2): inside mouseDownGate, production verifyContainerSynchronously ->
        //    AXStatusItemMatch.verifyContainerInTap via injected HitTestTreeReader<AXUIElement> refuses
        //    Y-only shift, same-PID substitution at identical (X, Y), and fast AX error right before entry marker!
        let tapBarElem = AXElement(AXUIElementCreateApplication(1))
        let tapTargetElem = AXElement(AXUIElementCreateApplication(Self.singleAppPID))
        let tapSubstituteElem = AXElement(AXUIElementCreateApplication(Self.singleAppPID + 500))

        for gateScenario in ["y-only shift", "same-PID substitution at identical X/Y", "fast AX error"] {
            let currentFrame = OSAllocatedUnfairLock<AXFrameReadResult>(initialState: .value(soleItem.bounds))
            let currentBarChildren = OSAllocatedUnfairLock<[AXElement]>(initialState: [tapTargetElem])
            let enteredGate = OSAllocatedUnfairLock(initialState: 0)
            let postedGate = OSAllocatedUnfairLock(initialState: 0)
            let inTapHooks = MenuBarItemDirectPresser.DirectPressHooks(
                isTrusted: { true },
                hitElement: { _ in (tapTargetElem.raw, soloPID) },
                treeReader: {
                    AXStatusItemMatch.HitTestTreeReader<AXUIElement>(
                        isEqual: { CFEqual($0, $1) },
                        role: { CFEqual($0, tapBarElem.raw) ? .value(kAXMenuBarRole) : .value(kAXMenuBarItemRole) },
                        parent: { CFEqual($0, tapBarElem.raw) ? .absent : .value(tapBarElem.raw) },
                        pid: { _ in .value(soloPID) },
                        children: { CFEqual($0, tapBarElem.raw) ? .value(currentBarChildren.withLock { $0 }.map(\.raw)) : .value([]) },
                        axFrame: { _ in currentFrame.withLock { $0 } },
                        position: { _ in .absent },
                        size: { _ in .absent },
                        applicationElement: { AXUIElementCreateApplication($0) },
                        extrasBar: { _ in .value(tapBarElem.raw) },
                        extractLabels: { elem, _, _ in
                            .labels(CFEqual(elem, tapBarElem.raw) ? AXRawElementLabels() : AXRawElementLabels(title: "Solo"))
                        },
                        setMessagingTimeout: { _, _ in .success },
                        now: { .now }
                    )
                }
            )
            do {
                try await ClickBoundsRead.$testReader.withValue(mirrorReader) {
                    try await MenuBarItemDirectPresser.$testHooks.withValue(inTapHooks) {
                        try await MenuBarItemManager.$syntheticBudgetOverride.withValue({ true }) {
                            try await MenuBarItemManager.$syntheticPointerOverride.withValue(quietPointer) {
                                try await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in postedGate.withLock { $0 += 1 } }) {
                                    try await MenuBarItemManager.$eventContinuationRunnerOverride.withValue(
                                        Self.makeSafeSyntheticRunner(
                                            manager: soleState.itemManager,
                                            postedCount: postedGate,
                                            onEnter: { _ in
                                                enteredGate.withLock { $0 += 1 }
                                                switch gateScenario {
                                                case "y-only shift":
                                                    currentFrame.withLock { $0 = .value(CGRect(x: soleItem.bounds.minX, y: 40, width: soleItem.bounds.width, height: soleItem.bounds.height)) }
                                                case "same-PID substitution at identical X/Y":
                                                    currentBarChildren.withLock { $0 = [tapSubstituteElem] }
                                                default:
                                                    currentFrame.withLock { $0 = .error(.cannotComplete) }
                                                }
                                            }
                                        )
                                    ) {
                                        try await soleState.itemManager.postClickEvents(
                                            item: soleItem,
                                            mouseButton: .right,
                                            modifiers: [],
                                            authorization: .unconstrained()
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
                Issue.record("Expected EventError.identityUnverified for in-tap \(gateScenario)")
            } catch MenuBarItemManager.EventError.identityUnverified {
                // Expected in-tap refusal (M11q).
            }
            #expect(enteredGate.withLock { $0 } == 1, "must reach mouseDownGate before refusing \(gateScenario)")
            #expect(postedGate.withLock { $0 } == 0, "in-tap verifyContainerInTap must stop mouse-down on \(gateScenario) (M11q)")
        }
    }

    @Test("Synthetic click refuses bar reflow during pointer settle AND at makeEntryEventTap entry marker with visible notice (Sol #3, Opus S2)")
    func syntheticClickRefusesReflowDuringPointerSettleAndAtEntryMarker() async throws {
        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let targetB = Self.item(bundle: "com.example.multi", title: "Beta", pid: Self.multiAppPID, windowID: 601, x: 940)
        let siblingA = Self.item(bundle: "com.example.multi", title: "Alpha", pid: Self.multiAppPID, windowID: 602, x: 900)
        let seatA = MenuBarAgentWindow.Entry(ownerPID: Self.multiAppPID, frame: siblingA.bounds)
        let seatB = MenuBarAgentWindow.Entry(ownerPID: Self.multiAppPID, frame: targetB.bounds)

        let reader = ClickBoundsRead.TestReader(
            ownApp: { _ in [siblingA, targetB] },
            everyApp: { [siblingA, targetB] },
            drawnBar: { [seatA, seatB] },
            displays: { [display] }
        )

        // Case A: Bar reflows DURING pointer.settle() so sibling "Alpha" occupies x=940 after settle (M11k).
        // Uses production verifyContainerSynchronously via treeReader across Cases A, B, and C (Opus S2).
        let currentTitleAtSeat = OSAllocatedUnfairLock(initialState: "Beta")
        let postedCountA = OSAllocatedUnfairLock(initialState: 0)
        let runnerEnteredA = OSAllocatedUnfairLock(initialState: 0)
        let noticesA = OSAllocatedUnfairLock<[String]>(initialState: [])
        let (stateA, _) = try makeVisibleTileWorld(items: [siblingA, targetB])
        let multiBarElem = AXElement(AXUIElementCreateApplication(1))
        let alphaElem = AXElement(AXUIElementCreateApplication(Self.multiAppPID + 10))
        let betaElem = AXElement(AXUIElementCreateApplication(Self.multiAppPID))
        let multiPID = Self.multiAppPID
        let targetBBounds = targetB.bounds
        let hooksA = MenuBarItemDirectPresser.DirectPressHooks(
            isTrusted: { true },
            pressPoint: nil,
            hitElement: { _ in (betaElem.raw, multiPID) },
            treeReader: {
                AXStatusItemMatch.HitTestTreeReader<AXUIElement>(
                    isEqual: { CFEqual($0, $1) },
                    role: { CFEqual($0, multiBarElem.raw) ? .value(kAXMenuBarRole) : .value(kAXMenuBarItemRole) },
                    parent: { CFEqual($0, multiBarElem.raw) ? .absent : .value(multiBarElem.raw) },
                    pid: { _ in .value(multiPID) },
                    children: { CFEqual($0, multiBarElem.raw) ? .value([alphaElem.raw, betaElem.raw]) : .value([]) },
                    axFrame: { _ in .value(targetBBounds) },
                    position: { _ in .value(targetBBounds.origin) },
                    size: { _ in .value(targetBBounds.size) },
                    applicationElement: { AXUIElementCreateApplication($0) },
                    extrasBar: { _ in .value(multiBarElem.raw) },
                    extractLabels: { elem, _, _ in
                        if CFEqual(elem, multiBarElem.raw) { return .labels(AXRawElementLabels()) }
                        if CFEqual(elem, alphaElem.raw) { return .labels(AXRawElementLabels(title: "Alpha")) }
                        return .labels(AXRawElementLabels(title: currentTitleAtSeat.withLock { $0 }))
                    },
                    setMessagingTimeout: { _, _ in .success },
                    now: { .now }
                )
            },
            performPress: nil
        )
        let pointerReflowDuringSettle = MenuBarItemManager.SyntheticPointerHook(
            warp: { _ in },
            hide: {},
            show: {},
            settle: {
                // Sibling A slides into B's seat while the pointer settles!
                currentTitleAtSeat.withLock { $0 = "Alpha" }
            }
        )
        let runnerA = Self.makeSafeSyntheticRunner(
            manager: stateA.itemManager,
            postedCount: postedCountA,
            onEnter: { _ in runnerEnteredA.withLock { $0 += 1 } }
        )
        let outcomeA = await ConcealedPress.$skipInputPause.withValue(true) {
            await ConcealedPress.$identityNotice.withValue({ msg in noticesA.withLock { $0.append(msg) } }) {
                await MenuBarItemManager.$syntheticBudgetOverride.withValue({ true }) {
                    await MenuBarItemManager.$syntheticPointerOverride.withValue(pointerReflowDuringSettle) {
                        await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in postedCountA.withLock { $0 += 1 } }) {
                            await MenuBarItemManager.$eventContinuationRunnerOverride.withValue(runnerA) {
                                await ClickBoundsRead.$testReader.withValue(reader) {
                                    await MenuBarItemDirectPresser.$testHooks.withValue(hooksA) {
                                        await ThawBarItemView.performClick(
                                            item: targetB, button: .right, displayID: MenuBarItemManager.currentActiveMenuBarDisplayID, foldedOrigin: false,
                                            itemManager: stateA.itemManager, isConcealed: false
                                        ) {}
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        #expect(outcomeA == .identityUnverified, "bar reflow during pointer settle must refuse with .identityUnverified")
        #expect(runnerEnteredA.withLock { $0 } == 0, "verifyPostSettleTarget must refuse BEFORE entering event continuation runner (M11k)")
        #expect(postedCountA.withLock { $0 } == 0, "no synthetic mouse-down may be posted after settle reflow")
        #expect(noticesA.withLock { $0.count } == 1, "settle reflow must surface visible refusal notice")

        // Case B: Bar stays at "Beta" through pointer settle, then reflows to "Alpha" right before
        //         the entry marker fires inside makeEntryEventTap -> beforePost refuses mouse-down (M11l).
        currentTitleAtSeat.withLock { $0 = "Beta" }
        let postedCountB = OSAllocatedUnfairLock(initialState: 0)
        let runnerEnteredB = OSAllocatedUnfairLock(initialState: 0)
        let noticesB = OSAllocatedUnfairLock<[String]>(initialState: [])
        let (stateB, _) = try makeVisibleTileWorld(items: [siblingA, targetB])
        let quietPointer = MenuBarItemManager.SyntheticPointerHook(warp: { _ in }, hide: {}, show: {}, settle: {})
        let runnerReflowBeforeEntry = Self.makeSafeSyntheticRunner(
            manager: stateB.itemManager,
            postedCount: postedCountB,
            onEnter: { _ in
                runnerEnteredB.withLock { $0 += 1 }
                // Reflow lands right before the entry marker reaches the tap!
                currentTitleAtSeat.withLock { $0 = "Alpha" }
            }
        )
        let outcomeB = await ConcealedPress.$skipInputPause.withValue(true) {
            await ConcealedPress.$identityNotice.withValue({ msg in noticesB.withLock { $0.append(msg) } }) {
                await MenuBarItemManager.$syntheticBudgetOverride.withValue({ true }) {
                    await MenuBarItemManager.$syntheticPointerOverride.withValue(quietPointer) {
                        await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in postedCountB.withLock { $0 += 1 } }) {
                            await MenuBarItemManager.$eventContinuationRunnerOverride.withValue(runnerReflowBeforeEntry) {
                                await ClickBoundsRead.$testReader.withValue(reader) {
                                    await MenuBarItemDirectPresser.$testHooks.withValue(hooksA) {
                                        await ThawBarItemView.performClick(
                                            item: targetB, button: .right, displayID: MenuBarItemManager.currentActiveMenuBarDisplayID, foldedOrigin: false,
                                            itemManager: stateB.itemManager, isConcealed: false
                                        ) {}
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        #expect(outcomeB == .identityUnverified, "bar reflow right before entry marker must refuse with .identityUnverified")
        #expect(runnerEnteredB.withLock { $0 } == 1, "Case B must reach makeEntryEventTap before failing")
        #expect(postedCountB.withLock { $0 } == 0, "makeEntryEventTap beforePost must stop mouse-down after reflow")
        #expect(noticesB.withLock { $0.count } == 1, "entry-marker reflow must surface visible refusal notice")

        // Case C: Positive control (Sol B8): when bar stays at "Beta", fake delivery reaches mouse-down and unconditional mouse-ups.
        currentTitleAtSeat.withLock { $0 = "Beta" }
        let downCountC = OSAllocatedUnfairLock(initialState: 0)
        let upCountC = OSAllocatedUnfairLock(initialState: 0)
        let (stateC, _) = try makeVisibleTileWorld(items: [siblingA, targetB])
        let outcomeC = await ConcealedPress.$skipInputPause.withValue(true) {
            await MenuBarItemManager.$syntheticBudgetOverride.withValue({ true }) {
                await MenuBarItemManager.$syntheticPointerOverride.withValue(quietPointer) {
                    await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in upCountC.withLock { $0 += 1 } }) {
                        await MenuBarItemManager.$eventContinuationRunnerOverride.withValue(
                            Self.makeSafeSyntheticRunner(manager: stateC.itemManager, postedCount: downCountC)
                        ) {
                            await ClickBoundsRead.$testReader.withValue(reader) {
                                await MenuBarItemDirectPresser.$testHooks.withValue(hooksA) {
                                    await ThawBarItemView.performClick(
                                        item: targetB, button: .right, displayID: MenuBarItemManager.currentActiveMenuBarDisplayID, foldedOrigin: false,
                                        itemManager: stateC.itemManager, isConcealed: false
                                    ) {}
                                }
                            }
                        }
                    }
                }
            }
        }
        if case .completed = outcomeC {
            // Expected positive delivery.
        } else {
            Issue.record("Expected positive control to complete, got \(outcomeC)")
        }
        #expect(downCountC.withLock { $0 } == 1, "positive control must deliver mouse-down through fake sink")
        #expect(upCountC.withLock { $0 } == 2, "positive control must deliver unconditional mouse-up releases through fake sink")
    }
}
