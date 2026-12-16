//
//  PressDispatchRevocationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import ApplicationServices
@preconcurrency import CoreGraphics
import Foundation
import MenuBarModel
import os.lock
import Testing
import ThawAXCore
import ThawCapture
@testable import Thaw

/// One-shot park-or-exit handshake (Sol B2): installs the park release continuation
/// atomically BEFORE signalling arrival, resolves immediately on early task exit, timeout,
/// or cancellation, and releases any runner that arrives late after cancel/timeout.
private nonisolated final class ParkHandshake: Sendable {
    enum Arrival: Equatable, Sendable {
        case parked
        case exited
    }

    private struct State {
        var arrival: Arrival?
        var arrivalWaiter: CheckedContinuation<Arrival, Never>?
        var released = false
        var parkContinuation: CheckedContinuation<Void, Never>?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func park() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let action: (arrivalWaiter: CheckedContinuation<Arrival, Never>?, resumeImmediately: Bool) =
                state.withLock { state in
                    let waiter: CheckedContinuation<Arrival, Never>?
                    if state.arrival == nil {
                        state.arrival = .parked
                        waiter = state.arrivalWaiter
                        state.arrivalWaiter = nil
                    } else {
                        waiter = nil
                    }
                    if state.released {
                        return (waiter, true)
                    }
                    state.parkContinuation = continuation
                    return (waiter, false)
                }
            action.arrivalWaiter?.resume(returning: .parked)
            if action.resumeImmediately {
                continuation.resume()
            }
        }
    }

    func markExited() {
        let waiter: CheckedContinuation<Arrival, Never>? = state.withLock { state in
            guard state.arrival == nil else { return nil }
            state.arrival = .exited
            let next = state.arrivalWaiter
            state.arrivalWaiter = nil
            return next
        }
        waiter?.resume(returning: .exited)
    }

    func abortIfNotArrived() {
        let action: (arrivalWaiter: CheckedContinuation<Arrival, Never>?, parkContinuation: CheckedContinuation<Void, Never>?) =
            state.withLock { state in
                guard state.arrival == nil else { return (nil, nil) }
                state.arrival = .exited
                state.released = true
                let waiter = state.arrivalWaiter
                state.arrivalWaiter = nil
                let parked = state.parkContinuation
                state.parkContinuation = nil
                return (waiter, parked)
            }
        action.arrivalWaiter?.resume(returning: .exited)
        action.parkContinuation?.resume()
    }

    func waitForArrival(timeout: Duration = .seconds(5)) async -> Arrival {
        let timeoutTask = Task {
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self.abortIfNotArrived()
        }
        defer { timeoutTask.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Arrival, Never>) in
                let existing: Arrival? = state.withLock { state in
                    if let arrival = state.arrival {
                        return arrival
                    }
                    state.arrivalWaiter = continuation
                    return nil
                }
                if let existing {
                    continuation.resume(returning: existing)
                }
            }
        } onCancel: {
            self.abortIfNotArrived()
        }
    }

    func release() {
        let continuation: CheckedContinuation<Void, Never>? = state.withLock { state in
            state.released = true
            let next = state.parkContinuation
            state.parkContinuation = nil
            return next
        }
        continuation?.resume()
    }
}

/// End-to-end dispatch revocation tests for synthetic click budget/warp, event-tap
/// entry marker gating, preflight reveals, menu toggle closing, and overlapping reveal
/// ownership (wringer 01#9, MB-SEC-056).
@MainActor
@Suite("Press dispatch revocation and reveal ownership", .serialized, .scratchDefaults)
struct PressDispatchRevocationTests {
    private let script = RevealLockScript()
    private let clock = RevealLockClock()
    private let defaults: UserDefaults

    init() throws {
        defaults = try RevealLockFixture.defaults()
    }

    @MainActor
    private final class StubSectionHider: SectionHiding {
        var unavailableReason: String?
        var isPerApp = false
        var perAppHidden: Set<String> { [] }
        var perAppUntracked: Set<String> { [] }
        var perAppChangedExternally: Set<String> { [] }
        private(set) var appliedPlans: [(plan: HidingPlan, presenting: Set<String>)] = []
        private var waiters: [(minCount: Int, continuation: CheckedContinuation<Bool, Never>)] = []

        func apply(_ plan: HidingPlan, presenting: Set<String>) async -> HidingApplyOutcome {
            appliedPlans.append((plan, presenting))
            let count = appliedPlans.count
            let ready = waiters.filter { count >= $0.minCount }
            waiters.removeAll { count >= $0.minCount }
            for waiter in ready {
                waiter.continuation.resume(returning: true)
            }
            return .applied(plan)
        }

        func waitForApplyCount(_ expected: Int, timeout: Duration = .seconds(2)) async -> Bool {
            if appliedPlans.count >= expected { return true }
            let deadline = ContinuousClock.now + timeout
            while appliedPlans.count < expected, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
            return appliedPlans.count >= expected
        }

        func userWantsHidden(_: Set<String>) {}
    }

    @MainActor
    private final class LiveRevealContext: SectionControlContext {
        let gate: RevealGate
        init(gate: RevealGate) { self.gate = gate }
        var liveItems: [MenuBarItem] { [] }
        var savedSectionOrder: [String: [String]] { [:] }
        var tempShowInterval: TimeInterval { 15 }
        var menuOpen: (String) -> Bool = { _ in false }
        func isMenuOpen(forItem key: String) async -> Bool { menuOpen(key) }
        func hidingDidChange() {}
        func revealWillStart(alreadyRevealed _: Bool) {}
        func restoreOrder(revealing _: MenuBarSectionName) async {}
        func orderDidCommit() {}
        var lockedSections: Set<MenuBarSectionName> { gate.lockedSections }
        func isOpenedItem(_ key: String) -> Bool { gate.isOpenedItem(key) }
        func presentationEnded(_ key: String, grantID: UInt64?) {
            guard let grantID else { return }
            gate.endItemGrant(key, id: grantID)
        }
    }

    private func makeWorld(
        locking sections: [MenuBarSectionName] = [.hidden],
        item: MenuBarItem,
        in section: MenuBarSectionName = .hidden
    ) -> (appState: AppState, gate: RevealGate, controller: RebrabSectionController) {
        let (appState, gate, controller, _) = makeWorldWithHider(locking: sections, item: item, in: section)
        return (appState, gate, controller)
    }

    private func makeWorldWithHider(
        locking sections: [MenuBarSectionName] = [.hidden],
        item: MenuBarItem,
        in section: MenuBarSectionName = .hidden
    ) -> (appState: AppState, gate: RevealGate, controller: RebrabSectionController, hider: StubSectionHider) {
        let appState = AppState()
        appState.itemManager.appState = appState
        let gate = RevealLockFixture.gate(script, clock, defaults, locking: sections)
        appState.menuBarManager.revealGate = gate
        let hider = StubSectionHider()
        let controller = RebrabSectionController(
            context: LiveRevealContext(gate: gate),
            hider: hider,
            defaults: defaults,
            ownBundleIDs: []
        )
        controller.setSection(section, item: item)
        appState.menuBarManager.sectionController = controller
        appState.itemManager.itemCache[section] = [item]
        RevealLockFixture.assign([item.uniqueIdentifier: section], in: defaults)
        gate.attach(appState.menuBarManager)
        return (appState, gate, controller, hider)
    }

    private func makeItem(
        bundle: String = "com.example.secret",
        title: String = "Status",
        pid: pid_t = 4242,
        x: CGFloat = 900
    ) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(bundle), title: title, windowID: 55, instanceIndex: 0),
            windowID: 55,
            ownerPID: pid,
            sourcePID: pid,
            bounds: CGRect(x: x, y: 2, width: 28, height: 24),
            title: title,
            isOnScreen: true
        )
    }

    @Test("A withdrawn switch cannot open a stale window while its handoff is deferred", arguments: [false, true])
    func withdrawnApplePressRechecksSwitch(duringRead: Bool) async throws {
        let original = makeItem(bundle: "com.apple.Spotlight", title: "Spotlight", pid: 82)
        let (appState, _, controller, hider) = makeWorldWithHider(locking: [], item: original)
        hider.isPerApp = true
        await controller.applyNow()
        let plan = controller.appliedPlan
        let tile = RebrabSectionController.withoutProcess(original)
        try #require(appState.itemManager.withdrawnAppleItems.contains(tile.canonicalIdentifier))
        let token = controller.beginTemporaryItemReveal(tile.uniqueIdentifier)
        defer { controller.endTemporaryItemReveal(tile.uniqueIdentifier, token: token) }
        await controller.applyNow()
        if !duringRead { controller.recordApplied(plan) }
        var owned = MenuBarItemManager.OwnedPressRevealState(identifier: tile.uniqueIdentifier, revealToken: token)
        let target = await ConcealedPress.$runningPIDs.withValue({ _ in [82] }) {
            await ConcealedPress.$freshRead.withValue({ _ in
                #expect(duringRead)
                await MainActor.run { controller.recordApplied(plan) }
                return [original]
            }) {
                await appState.itemManager.authorizedClickTarget(tile, controller: controller, authorization: .unconstrained(), owned: &owned)
            }
        }
        #expect(target == nil)
    }

    @Test("A right-click on a withdrawn Apple item closes its reveal and grant when the menu closes", arguments: [
        ("com.apple.Spotlight", "Spotlight"),
        ("com.apple.systemuiserver", "com.apple.menuextra.TimeMachine"),
        ("com.apple.systemuiserver", "Siri"),
        ("com.apple.weather.menu", "Item-0"),
    ])
    func withdrawnAppleRightClickConcealsAfterMenu(bundle: String, title: String) async throws {
        let original = makeItem(bundle: bundle, title: title, pid: 82)
        let sibling = makeItem(bundle: "com.apple.systemuiserver", title: "com.apple.menuextra.vpn", pid: 82, x: 710)
        let fresh = bundle == "com.apple.systemuiserver" ? [sibling, original] : [original]
        let tile = RebrabSectionController.withoutProcess(original)
        let key = tile.canonicalIdentifier
        let (appState, gate, controller, hider) = makeWorldWithHider(item: original)
        appState.settings.thawBar.openHiddenItemsInMenuBar = false
        hider.isPerApp = bundle == "com.apple.Spotlight"
        Defaults.set(hider.isPerApp, forKey: .enableNativeAppHiding)
        Defaults.set(!hider.isPerApp, forKey: .enableStandardAppleItems)
        await controller.applyNow()
        try #require(appState.itemManager.withdrawnAppleItems.contains(key))

        let context = try #require(controller.context as? LiveRevealContext)
        var reads = 0
        context.menuOpen = { identifier in
            #expect(identifier == key)
            reads += 1
            return reads == 1
        }
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let quiet = MenuBarItemManager.SyntheticPointerHook(warp: { _ in }, hide: {}, show: {}, settle: {})
        let result = await MenuBarItemManager.$syntheticPointerOverride.withValue(quiet) {
            await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in Issue.record("Unexpected post") }) {
                await MenuBarItemManager.$eventContinuationRunnerOverride.withValue({ _, _ in Issue.record("Unexpected click") }) {
                    await ConcealedPress.$activeMenuBarDisplayID.withValue({ 77 }) {
                        await ConcealedPress.$ownerMenuWindowIDs.withValue({ _ in [] }) {
                            await ConcealedPress.$runningPIDs.withValue({ _ in [82] }) {
                                await ConcealedPress.$freshRead.withValue({ _ in fresh }) {
                                    await ConcealedPress.$showMenuOutcome.withValue({ target, pid, authorization in
                                        #expect(target == original && pid == 82)
                                        #expect(authorization.isStillAuthorized)
                                        calls.withLock { $0 += 1 }
                                        return .delivered(reactionObserved: true)
                                    }) {
                                        await appState.itemManager.clickConcealedItem(item: tile, with: .right, on: 77)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        #expect(result == .completed(reactionObserved: true))
        #expect(calls.withLock { $0 } == 1)
        #expect(gate.isOpenedItem(key))
        let conceal = try #require(controller.activeTemporaryReveals[key]?.first?.concealTask)
        await conceal.value
        #expect(reads == 2)
        #expect(!controller.presenting.contains(key))
        #expect(!gate.isOpenedItem(key))
        #expect(gate.needsItemGrant(key))
        #expect(controller.currentPlan().appleItems.concealed.contains(key))
    }

    // MARK: Post-clickFrame gate (M4)

    @Test("Revocation during clickFrame never spends synthetic click budget or warps the pointer")
    func revocationAfterClickFrameNeverSpendsBudgetOrWarpsPointer() async {
        let item = makeItem()
        let (appState, gate, _) = makeWorld(locking: [.hidden], item: item, in: .hidden)
        guard let admitted = await gate.admitItemPress(
            item.uniqueIdentifier,
            origin: .request,
            isConcealed: true
        ) else {
            Issue.record("Expected admission")
            return
        }

        let budgetCalls = OSAllocatedUnfairLock(initialState: 0)
        let warpCalls = OSAllocatedUnfairLock(initialState: 0)
        let postedCalls = OSAllocatedUnfairLock(initialState: 0)
        let commitGate = gate.commitGate
        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let reader = ClickBoundsRead.TestReader(
            ownApp: { _ in [item] },
            everyApp: { [item] },
            drawnBar: { [MenuBarAgentWindow.Entry(ownerPID: item.ownerPID, frame: item.bounds)] },
            displays: { [display] }
        )
        let directHooks = MenuBarItemDirectPresser.DirectPressHooks(
            isTrusted: { true },
            pressPoint: nil,
            hitElement: { _ in (AXUIElementCreateApplication(item.ownerPID), item.ownerPID) },
            inspectElement: { _ in
                // Revocation lands during verifiedClickAim's AX read, right before postClickEvents's post-frame guard.
                commitGate.update { $0.securityGeneration += 1 }
                return AXStatusItemMatch.HitTestInspection(
                    isConfirmedContainer: true,
                    containerLabels: AXRawElementLabels(title: "Status"),
                    leafLabels: nil,
                    barChildrenLabels: [AXRawElementLabels(title: "Status")],
                    containerBarIndex: 0
                )
            },
            performPress: nil
        )
        let pointer = MenuBarItemManager.SyntheticPointerHook(
            warp: { _ in warpCalls.withLock { $0 += 1 } },
            hide: {},
            show: {},
            settle: {}
        )
        let manager = appState.itemManager
        let runner: @Sendable (
            MenuBarItemManager.EventContinuationContext,
            MenuBarItemManager.EventContinuationState
        ) async throws -> Void = { context, state in
            let entryTap = manager.makeInertEntryEventTapForTesting(context: context, state: state)
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                state.outcome.setContinuation(continuation)
                MenuBarItemManager.$entryTapPostOverride.withValue({
                    postedCalls.withLock { $0 += 1 }
                }) {
                    _ = entryTap.invokeCallbackForTesting(context.entryEvent)
                }
                if state.didPost.withLock({ $0 }) {
                    _ = entryTap.invokeCallbackForTesting(context.exitEvent)
                }
            }
        }

        do {
            try await ClickBoundsRead.$testReader.withValue(reader) {
                try await MenuBarItemDirectPresser.$testHooks.withValue(directHooks) {
                    try await MenuBarItemManager.$syntheticBudgetOverride.withValue({
                        budgetCalls.withLock { $0 += 1 }
                        return true
                    }) {
                        try await MenuBarItemManager.$syntheticPointerOverride.withValue(pointer) {
                            try await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in
                                postedCalls.withLock { $0 += 1 }
                            }) {
                                try await MenuBarItemManager.$eventContinuationRunnerOverride.withValue(runner) {
                                    try await appState.itemManager.postClickEvents(
                                        item: item,
                                        mouseButton: .left,
                                        modifiers: [],
                                        authorization: admitted.authorization
                                    )
                                }
                            }
                        }
                    }
                }
            }
            Issue.record("Expected EventError.authorizationRevoked")
        } catch MenuBarItemManager.EventError.authorizationRevoked {
            // Expected refusal.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(budgetCalls.withLock { $0 } == 0, "click budget must stay untouched on revocation")
        #expect(warpCalls.withLock { $0 } == 0, "pointer must never warp after revocation")
        #expect(postedCalls.withLock { $0 } == 0, "no synthetic events may be delivered")
    }

    // MARK: Real makeEntryEventTap entry-marker boundary & error propagation (M5)

    @Test("Revocation before entry marker refuses mouse-down through real makeEntryEventTap, skips mouse-up, and leaves failureLedger untouched")
    func revocationBeforeEntryMarkerRefusesMouseDownAndSkipsMouseUpAndRetry() async throws {
        let item = makeItem()
        let (appState, gate, _) = makeWorld(locking: [.hidden], item: item, in: .hidden)
        guard let admitted = await gate.admitItemPress(
            item.uniqueIdentifier,
            origin: .request,
            isConcealed: true
        ) else {
            Issue.record("Expected admission")
            return
        }

        let source = try #require(CGEventSource(stateID: .hidSystemState))
        let clickEvents = try CGEvent.menuBarItemClick(
            on: item,
            at: CGPoint(x: 914, y: 14),
            button: .left,
            modifiers: [],
            source: source
        )

        let downPostedCount = OSAllocatedUnfairLock(initialState: 0)
        let upPostedCount = OSAllocatedUnfairLock(initialState: 0)
        let manager = appState.itemManager
        let commitGate = gate.commitGate

        do {
            try await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in
                upPostedCount.withLock { $0 += 1 }
            }) {
                try await MenuBarItemManager.$eventContinuationRunnerOverride.withValue({ context, state in
                    let isDown = context.event.type == .leftMouseDown
                    let entryTap = manager.makeInertEntryEventTapForTesting(context: context, state: state)
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                        state.outcome.setContinuation(continuation)
                        if isDown {
                            // Simulate entry marker pause: revocation lands right before entry marker arrives at tap.
                            commitGate.update { $0.securityGeneration += 1 }
                        }
                        MenuBarItemManager.$entryTapPostOverride.withValue({
                            if isDown {
                                downPostedCount.withLock { $0 += 1 }
                            } else {
                                upPostedCount.withLock { $0 += 1 }
                            }
                        }) {
                            _ = entryTap.invokeCallbackForTesting(context.entryEvent)
                        }
                        if state.didPost.withLock({ $0 }) {
                            _ = entryTap.invokeCallbackForTesting(context.exitEvent)
                        }
                    }
                }) {
                    try await manager.deliverAuthorizedClickEvents(
                        clickEvents,
                        to: item,
                        timeout: .milliseconds(200),
                        mouseUpCount: 2,
                        authorization: admitted.authorization,
                        verifyIdentity: { true }
                    )
                }
            }
            Issue.record("Expected EventError.authorizationRevoked")
        } catch MenuBarItemManager.EventError.authorizationRevoked {
            // Expected refusal propagated through performEventContinuationOperation.
        }

        #expect(downPostedCount.withLock { $0 } == 0, "mouse-down must not be posted after revocation")
        #expect(upPostedCount.withLock { $0 } == 0, "mouse-up fallback must not run when mouse-down never posted")

        // Verify ClickAttemptPolicy never retries or records unresponsiveOwner on refusal.
        let decision = ClickAttemptPolicy.afterFailure(
            attempt: 1,
            budget: 3,
            failure: MenuBarItemManager.EventError.authorizationRevoked.attemptFailure
        )
        #expect(!decision.retries)
        #expect(!decision.recordsUnresponsiveOwner)
        #expect(!decision.reportsCannotComplete)
        #expect(!appState.itemManager.failureLedger.isUnresponsive(item))
    }

    @Test("Revocation during synchronous AX identity verification inside beforePost stops mouse-down")
    func revocationDuringIdentityCheckInsideBeforePostStopsMouseDown() async throws {
        let item = makeItem()
        let (appState, gate, _) = makeWorld(locking: [.hidden], item: item, in: .hidden)
        let admitted = try #require(await gate.admitItemPress(
            item.uniqueIdentifier,
            origin: .request,
            isConcealed: true
        ))
        let source = try #require(CGEventSource(stateID: .hidSystemState))
        let clickEvents = try CGEvent.menuBarItemClick(
            on: item,
            at: CGPoint(x: 914, y: 14),
            button: .left,
            modifiers: [],
            source: source
        )
        let downPostedCount = OSAllocatedUnfairLock(initialState: 0)
        let upPostedCount = OSAllocatedUnfairLock(initialState: 0)
        let identityChecked = OSAllocatedUnfairLock(initialState: false)
        let manager = appState.itemManager
        let commitGate = gate.commitGate

        do {
            try await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in
                upPostedCount.withLock { $0 += 1 }
            }) {
                try await MenuBarItemManager.$eventContinuationRunnerOverride.withValue({ context, state in
                    let isDown = context.event.type == .leftMouseDown
                    let entryTap = manager.makeInertEntryEventTapForTesting(context: context, state: state)
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                        state.outcome.setContinuation(continuation)
                        MenuBarItemManager.$entryTapPostOverride.withValue({
                            if isDown {
                                downPostedCount.withLock { $0 += 1 }
                            } else {
                                upPostedCount.withLock { $0 += 1 }
                            }
                        }) {
                            _ = entryTap.invokeCallbackForTesting(context.entryEvent)
                        }
                        if state.didPost.withLock({ $0 }) {
                            _ = entryTap.invokeCallbackForTesting(context.exitEvent)
                        }
                    }
                }) {
                    try await manager.deliverAuthorizedClickEvents(
                        clickEvents,
                        to: item,
                        timeout: .milliseconds(200),
                        mouseUpCount: 2,
                        authorization: admitted.authorization,
                        verifyIdentity: {
                            identityChecked.withLock { $0 = true }
                            // Grant expires DURING synchronous AX hit-testing while identity still matches.
                            commitGate.update { $0.securityGeneration += 1 }
                            return true
                        }
                    )
                }
            }
            Issue.record("Expected EventError.authorizationRevoked after mid-identity expiration")
        } catch MenuBarItemManager.EventError.authorizationRevoked {
            // Expected refusal right before posting mouse-down.
        }

        #expect(identityChecked.withLock { $0 }, "verifyIdentity must have run before post-AX auth check")
        #expect(downPostedCount.withLock { $0 } == 0, "mouse-down must not post when auth expired during AX check")
        #expect(upPostedCount.withLock { $0 } == 0, "mouse-up must not post when mouse-down never posted")
    }

    @Test("Revocation or barrier timeout after mouse-down posts unconditional mouse-up without a barrier, then refuses (Simplification 4, M5c)")
    func revocationAfterMouseDownStillPostsMatchingMouseUpRelease() async throws {
        let item = makeItem()
        let (appState, gate, _) = makeWorld(locking: [.hidden], item: item, in: .hidden)
        let admitted = try #require(await gate.admitItemPress(
            item.uniqueIdentifier,
            origin: .request,
            isConcealed: true
        ))

        let source = try #require(CGEventSource(stateID: .hidSystemState))
        let clickEvents = try CGEvent.menuBarItemClick(
            on: item,
            at: CGPoint(x: 914, y: 14),
            button: .left,
            modifiers: [],
            source: source
        )

        // 1. Revocation right after mouse-down enters macOS: mouse-up posts unconditionally (count == 2,
        //    ZERO barrier calls for mouse-up), then EventError.authorizationRevoked is thrown.
        let downPostedCount = OSAllocatedUnfairLock(initialState: 0)
        let upPostedCount = OSAllocatedUnfairLock(initialState: 0)
        let barrierCount = OSAllocatedUnfairLock(initialState: 0)
        let manager = appState.itemManager
        let commitGate = gate.commitGate

        do {
            try await MenuBarItemManager.$sessionEventPostOverride.withValue({ event in
                if event.type == .leftMouseUp {
                    upPostedCount.withLock { $0 += 1 }
                }
            }) {
                try await MenuBarItemManager.$eventContinuationRunnerOverride.withValue({ context, state in
                    barrierCount.withLock { $0 += 1 }
                    let entryTap = manager.makeInertEntryEventTapForTesting(context: context, state: state)
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                        state.outcome.setContinuation(continuation)
                        MenuBarItemManager.$entryTapPostOverride.withValue({
                            downPostedCount.withLock { $0 += 1 }
                            // Revoke right after mouse-down enters macOS.
                            commitGate.update { $0.securityGeneration += 1 }
                        }) {
                            _ = entryTap.invokeCallbackForTesting(context.entryEvent)
                        }
                        _ = entryTap.invokeCallbackForTesting(context.exitEvent)
                    }
                }) {
                    try await manager.deliverAuthorizedClickEvents(
                        clickEvents,
                        to: item,
                        timeout: .milliseconds(200),
                        mouseUpCount: 2,
                        authorization: admitted.authorization,
                        verifyIdentity: { true }
                    )
                }
            }
            Issue.record("Expected EventError.authorizationRevoked when authorization expired after mouse-down")
        } catch MenuBarItemManager.EventError.authorizationRevoked {
            // Expected refusal after unconditional mouse-up release finished.
        }

        #expect(downPostedCount.withLock { $0 } == 1)
        #expect(upPostedCount.withLock { $0 } == 2, "unconditional mouse-up must deliver full repeat count")
        #expect(barrierCount.withLock { $0 } == 1, "mouse-up must never depend on an event barrier")

        // 2. Barrier timeout AFTER mouse-down posted + revocation: unconditional mouse-up STILL posts
        //    full release without stranding the button, and authorizationRevoked wins over the barrier error (Sol B3).
        let (appState2, gate2, _) = makeWorld(locking: [.hidden], item: item, in: .hidden)
        let admitted2 = try #require(await gate2.admitItemPress(
            item.uniqueIdentifier,
            origin: .request,
            isConcealed: true
        ))
        let downCount2 = OSAllocatedUnfairLock(initialState: 0)
        let upCount2 = OSAllocatedUnfairLock(initialState: 0)
        let manager2 = appState2.itemManager
        let commitGate2 = gate2.commitGate

        do {
            try await MenuBarItemManager.$sessionEventPostOverride.withValue({ event in
                if event.type == .leftMouseUp {
                    upCount2.withLock { $0 += 1 }
                }
            }) {
                try await MenuBarItemManager.$eventContinuationRunnerOverride.withValue({ context, state in
                    let entryTap = manager2.makeInertEntryEventTapForTesting(context: context, state: state)
                    MenuBarItemManager.$entryTapPostOverride.withValue({
                        downCount2.withLock { $0 += 1 }
                        commitGate2.update { $0.securityGeneration += 1 }
                    }) {
                        _ = entryTap.invokeCallbackForTesting(context.entryEvent)
                    }
                    // Owner never drains exit marker -> barrier times out after mouse-down posted.
                    throw MenuBarItemManager.EventError.eventOperationTimeout(item)
                }) {
                    try await manager2.deliverAuthorizedClickEvents(
                        clickEvents,
                        to: item,
                        timeout: .milliseconds(200),
                        mouseUpCount: 2,
                        authorization: admitted2.authorization,
                        verifyIdentity: { true }
                    )
                }
            }
            Issue.record("Expected EventError.authorizationRevoked after barrier timeout + revocation")
        } catch MenuBarItemManager.EventError.authorizationRevoked {
            // Expected terminal refusal preserved over barrier timeout.
        }

        #expect(downCount2.withLock { $0 } == 1)
        #expect(upCount2.withLock { $0 } == 2, "barrier timeout after mouse-down must still post unconditional mouse-up")
    }

    @Test("Mouse-up posts on submission path while down runner is parked, pointer restores after mouse-up settle, and lost ack never retries (R4, Sol B2, Sol B5, Opus S1)")
    func mouseUpPostsOnSubmissionWhileDownParkedAndLostAckNeverRetries() async throws {
        // 1. Parked down runner (M5d) + pointer restore order (Opus S1):
        //    mouse-ups post IMMEDIATELY on the submission path while the down runner is still parked
        //    waiting for exitEvent, and pointer restoration waits until after mouse-up routing settle.
        //    Uses production verifyContainerSynchronously via treeReader (Opus S2) and matches item.tag.title (Sol B5).
        let item = makeItem()
        let (appState, gate, _) = makeWorld(locking: [.hidden], item: item, in: .hidden)
        let admitted = try #require(await gate.admitItemPress(
            item.uniqueIdentifier,
            origin: .request,
            isConcealed: true
        ))
        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let seat = MenuBarAgentWindow.Entry(ownerPID: item.ownerPID, frame: item.bounds)
        let reader = ClickBoundsRead.TestReader(
            ownApp: { _ in [item] },
            everyApp: { [item] },
            drawnBar: { [seat] },
            displays: { [display] }
        )
        let barElement = AXElement(AXUIElementCreateApplication(1))
        let itemElement = AXElement(AXUIElementCreateApplication(item.ownerPID))
        let itemTitle = item.tag.title
        let itemBounds = item.bounds
        let itemPID = item.ownerPID
        let makeTreeReader: @Sendable () -> AXStatusItemMatch.HitTestTreeReader<AXUIElement> = {
            AXStatusItemMatch.HitTestTreeReader<AXUIElement>(
                isEqual: { CFEqual($0, $1) },
                role: { CFEqual($0, barElement.raw) ? .value(kAXMenuBarRole) : .value(kAXMenuBarItemRole) },
                parent: { CFEqual($0, barElement.raw) ? .absent : .value(barElement.raw) },
                pid: { _ in .value(itemPID) },
                children: { CFEqual($0, barElement.raw) ? .value([itemElement.raw]) : .value([]) },
                axFrame: { _ in .value(itemBounds) },
                position: { _ in .value(itemBounds.origin) },
                size: { _ in .value(itemBounds.size) },
                applicationElement: { AXUIElementCreateApplication($0) },
                extrasBar: { _ in .value(barElement.raw) },
                extractLabels: { elem, _, _ in
                    .labels(CFEqual(elem, itemElement.raw) ? AXRawElementLabels(title: itemTitle) : AXRawElementLabels())
                },
                setMessagingTimeout: { _, _ in .success },
                now: { .now }
            )
        }
        let directHooks = MenuBarItemDirectPresser.DirectPressHooks(
            isTrusted: { true },
            hitElement: { _ in (itemElement.raw, itemPID) },
            treeReader: makeTreeReader
        )
        let timeline = OSAllocatedUnfairLock<[String]>(initialState: [])
        let downCount = OSAllocatedUnfairLock(initialState: 0)
        let upCount = OSAllocatedUnfairLock(initialState: 0)
        let runnerFinished = OSAllocatedUnfairLock(initialState: false)
        let handshake = ParkHandshake()
        let targetPoint = ClickAim.point(for: item.bounds)
        let pointer = MenuBarItemManager.SyntheticPointerHook(
            warp: { point in
                let isTarget = abs(point.x - targetPoint.x) < 0.5 && abs(point.y - targetPoint.y) < 0.5
                timeline.withLock { $0.append(isTarget ? "warpTarget" : "warpRestore") }
            },
            hide: {},
            show: {},
            settle: {
                timeline.withLock { $0.append("settle") }
            }
        )
        let manager = appState.itemManager
        let clickTask = Task {
            defer { handshake.markExited() }
            try await ClickBoundsRead.$testReader.withValue(reader) {
                try await MenuBarItemDirectPresser.$testHooks.withValue(directHooks) {
                    try await MenuBarItemManager.$syntheticBudgetOverride.withValue({ true }) {
                        try await MenuBarItemManager.$syntheticPointerOverride.withValue(pointer) {
                            try await MenuBarItemManager.$sessionEventPostOverride.withValue({ event in
                                if event.type == .leftMouseUp {
                                    upCount.withLock { $0 += 1 }
                                    timeline.withLock { $0.append("up") }
                                }
                            }) {
                                try await MenuBarItemManager.$eventContinuationRunnerOverride.withValue({ context, state in
                                    let entryTap = manager.makeInertEntryEventTapForTesting(context: context, state: state)
                                    MenuBarItemManager.$entryTapPostOverride.withValue({
                                        downCount.withLock { $0 += 1 }
                                        timeline.withLock { $0.append("down") }
                                    }) {
                                        _ = entryTap.invokeCallbackForTesting(context.entryEvent)
                                    }
                                    // Park BEFORE exitEvent arrives: mouse-ups must ALREADY have posted!
                                    await handshake.park()
                                    runnerFinished.withLock { $0 = true }
                                }) {
                                    try await manager.postClickEvents(
                                        item: item,
                                        mouseButton: .left,
                                        modifiers: [],
                                        authorization: admitted.authorization
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
        defer { handshake.release() }
        let arrival = await handshake.waitForArrival()
        #expect(arrival == .parked, "clickTask must reach parked down runner instead of exiting early (Sol B2)")
        if arrival == .parked {
            #expect(!runnerFinished.withLock { $0 }, "down runner must still be parked")
            #expect(downCount.withLock { $0 } == 1)
            #expect(upCount.withLock { $0 } == 2, "mouse-ups must post on the submission path while down runner is still parked (M5d)")
            #expect(!timeline.withLock { $0.contains("warpRestore") }, "pointer must stay parked while click is in flight")
        }

        handshake.release()
        try await clickTask.value
        #expect(
            timeline.withLock { $0 } == ["warpTarget", "settle", "down", "up", "up", "settle", "warpRestore"],
            "pointer must restore only AFTER mouse-ups and their routing settle (Opus S1)"
        )

        // 2. Lost acknowledgment with authorization STILL valid (M5e):
        //    down posts, mouse-ups post on submission path, barrier times out -> throws
        //    clickSubmittedAcknowledgmentLost, submits EXACTLY ONE click (no retry despite budget 3),
        //    and records unresponsiveOwner in failureLedger. The ledger marks an owner only on its second
        //    same-kind failure in a session, so an earlier failure is recorded first and this lost ack must
        //    be the strike that marks it.
        let (appState2, gate2, _) = makeWorld(locking: [.hidden], item: item, in: .hidden)
        let admitted2 = try #require(await gate2.admitItemPress(
            item.uniqueIdentifier,
            origin: .request,
            isConcealed: true
        ))
        let downCount2 = OSAllocatedUnfairLock(initialState: 0)
        let upCount2 = OSAllocatedUnfairLock(initialState: 0)
        let quietPointer = MenuBarItemManager.SyntheticPointerHook(warp: { _ in }, hide: {}, show: {}, settle: {})
        let manager2 = appState2.itemManager
        manager2.failureLedger.recordFailure(for: item, kind: .unresponsiveOwner)
        #expect(!manager2.failureLedger.isUnresponsive(item), "one earlier failure is only provisional")

        do {
            _ = try await ClickBoundsRead.$testReader.withValue(reader) {
                try await MenuBarItemDirectPresser.$testHooks.withValue(directHooks) {
                    try await MenuBarItemManager.$syntheticBudgetOverride.withValue({ true }) {
                        try await MenuBarItemManager.$syntheticPointerOverride.withValue(quietPointer) {
                            try await MenuBarItemManager.$sessionEventPostOverride.withValue({ event in
                                if event.type == .leftMouseUp {
                                    upCount2.withLock { $0 += 1 }
                                }
                            }) {
                                try await MenuBarItemManager.$eventContinuationRunnerOverride.withValue({ context, state in
                                    let entryTap = manager2.makeInertEntryEventTapForTesting(context: context, state: state)
                                    MenuBarItemManager.$entryTapPostOverride.withValue({
                                        downCount2.withLock { $0 += 1 }
                                    }) {
                                        _ = entryTap.invokeCallbackForTesting(context.entryEvent)
                                    }
                                    // Exit marker lost while authorization remains valid.
                                    throw MenuBarItemManager.EventError.eventOperationTimeout(item)
                                }) {
                                    try await manager2.runSyntheticClickAttempts(
                                        item: item,
                                        mouseButton: .left,
                                        modifiers: [],
                                        attemptBudget: 3,
                                        authorization: admitted2.authorization
                                    )
                                }
                            }
                        }
                    }
                }
            }
            Issue.record("Expected EventError.clickSubmittedAcknowledgmentLost when exit marker is lost after submission")
        } catch MenuBarItemManager.EventError.clickSubmittedAcknowledgmentLost {
            // Expected non-retryable post-submission acknowledgment error.
        }
        #expect(admitted2.authorization.isStillAuthorized, "authorization remained valid throughout")
        #expect(downCount2.withLock { $0 } == 1, "lost acknowledgment after submission must NEVER retry a submitted click (M5e)")
        #expect(upCount2.withLock { $0 } == 2, "matching releases posted once on submission path")
        #expect(manager2.failureLedger.isUnresponsive(item), "lost acknowledgment must still record unresponsive owner")
    }

    @Test("Sent but unacknowledged synthetic click ends the whole concealed-open plan with zero fallback submissions (Blocking 2, R4)")
    func lostAcknowledgmentEndsConcealedOpenPlanWithoutFallback() async throws {
        let item = makeItem(bundle: "com.example.plan", title: "Toggle", pid: 7250)
        let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let seat = MenuBarAgentWindow.Entry(ownerPID: item.ownerPID, frame: item.bounds)
        let boundsReader = ClickBoundsRead.TestReader(
            ownApp: { _ in [item] },
            everyApp: { [item] },
            drawnBar: { [seat] },
            displays: { [display] }
        )
        let barElement = AXElement(AXUIElementCreateApplication(1))
        let itemElement = AXElement(AXUIElementCreateApplication(item.ownerPID))
        let itemTitle = item.tag.title
        let itemBounds = item.bounds
        let itemPID = item.ownerPID
        let directHooks = MenuBarItemDirectPresser.DirectPressHooks(
            isTrusted: { true },
            hitElement: { _ in (itemElement.raw, itemPID) },
            treeReader: {
                AXStatusItemMatch.HitTestTreeReader<AXUIElement>(
                    isEqual: { CFEqual($0, $1) },
                    role: { CFEqual($0, barElement.raw) ? .value(kAXMenuBarRole) : .value(kAXMenuBarItemRole) },
                    parent: { CFEqual($0, barElement.raw) ? .absent : .value(barElement.raw) },
                    pid: { _ in .value(itemPID) },
                    children: { CFEqual($0, barElement.raw) ? .value([itemElement.raw]) : .value([]) },
                    axFrame: { _ in .value(itemBounds) },
                    position: { _ in .value(itemBounds.origin) },
                    size: { _ in .value(itemBounds.size) },
                    applicationElement: { AXUIElementCreateApplication($0) },
                    extrasBar: { _ in .value(barElement.raw) },
                    extractLabels: { elem, _, _ in
                        .labels(CFEqual(elem, itemElement.raw) ? AXRawElementLabels(title: itemTitle) : AXRawElementLabels())
                    },
                    setMessagingTimeout: { _, _ in .success },
                    now: { .now }
                )
            }
        )
        let quietPointer = MenuBarItemManager.SyntheticPointerHook(warp: { _ in }, hide: {}, show: {}, settle: {})

        // Exercise BOTH plans that place [.pressInPlace] after [.revealAndClick]:
        //   (a) another display (displayID 88 != activeMenuBarDisplayID 77)
        //   (b) learned .revealAndClick on the same display (displayID 77 == activeMenuBarDisplayID 77)
        for isLearnedSameDisplay in [false, true] {
            let (appState, _, _) = makeWorld(locking: [.hidden], item: item, in: .hidden)
            let learnedSuiteName = "PressDispatchLearned-\(UUID().uuidString)"
            let learnedDefaults = try #require(UserDefaults(suiteName: learnedSuiteName))
            learnedDefaults.removePersistentDomain(forName: learnedSuiteName)
            defer { learnedDefaults.removePersistentDomain(forName: learnedSuiteName) }
            let learnedStore = LearnedOpenMethods(defaults: learnedDefaults)
            if isLearnedSameDisplay {
                let identity = appState.itemManager.openMethodIdentity(for: item)
                // Two real-click opens teach .revealAndClick as the first planned method.
                learnedStore.record(.revealAndClick, for: identity, clickedWith: .left, fromAnotherDisplay: false, modified: false)
                learnedStore.record(.revealAndClick, for: identity, clickedWith: .left, fromAnotherDisplay: false, modified: false)
                #expect(learnedStore.method(for: identity) == .revealAndClick)
            }
            let downCount = OSAllocatedUnfairLock(initialState: 0)
            let upCount = OSAllocatedUnfairLock(initialState: 0)
            let fallbackOwnPressCount = OSAllocatedUnfairLock(initialState: 0)
            let fallbackHostedPressCount = OSAllocatedUnfairLock(initialState: 0)
            let manager = appState.itemManager
            let targetDisplay: CGDirectDisplayID = isLearnedSameDisplay ? 77 : 88
            let ackLostRunner: @Sendable (
                MenuBarItemManager.EventContinuationContext,
                MenuBarItemManager.EventContinuationState
            ) async throws -> Void = { context, state in
                let entryTap = manager.makeInertEntryEventTapForTesting(context: context, state: state)
                MenuBarItemManager.$entryTapPostOverride.withValue({
                    downCount.withLock { $0 += 1 }
                }) {
                    _ = entryTap.invokeCallbackForTesting(context.entryEvent)
                }
                throw MenuBarItemManager.EventError.eventOperationTimeout(item)
            }
            let recordUp: @Sendable (CGEvent) -> Void = { event in
                if event.type == .leftMouseUp {
                    upCount.withLock { $0 += 1 }
                }
            }
            let recordOwnFallback: @MainActor @Sendable (MenuBarItem, PressAuthorization) async -> PressDispatchOutcome = { _, _ in
                fallbackOwnPressCount.withLock { $0 += 1 }
                return .delivered(reactionObserved: true)
            }
            let recordHostedFallback: @MainActor @Sendable (pid_t, PressAuthorization) async -> PressDispatchOutcome = { _, _ in
                fallbackHostedPressCount.withLock { $0 += 1 }
                return .delivered(reactionObserved: true)
            }
            let runPlan: @MainActor () async -> MenuBarItemActivationOutcome = {
                await ClickBoundsRead.$testReader.withValue(boundsReader) {
                    await MenuBarItemDirectPresser.$testHooks.withValue(directHooks) {
                        await MenuBarItemManager.$syntheticBudgetOverride.withValue({ true }) {
                            await MenuBarItemManager.$syntheticPointerOverride.withValue(quietPointer) {
                                await MenuBarItemManager.$sessionEventPostOverride.withValue(recordUp) {
                                    await MenuBarItemManager.$eventContinuationRunnerOverride.withValue(ackLostRunner) {
                                        await manager.clickConcealedItem(
                                            item: item,
                                            with: .left,
                                            on: targetDisplay
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }

            let outcome = await ConcealedPress.$skipInputPause.withValue(true) {
                await ConcealedPress.$learnedOpenMethodsSuiteName.withValue(learnedSuiteName) {
                    await ConcealedPress.$activeMenuBarDisplayID.withValue({ 77 }) {
                        await ConcealedPress.$ownerMenuWindowIDs.withValue({ _ in [] }) {
                            await ConcealedPress.$checkAnyMenuOpen.withValue({ false }) {
                                await ConcealedPress.$waitForDrawn.withValue({ _ in true }) {
                                    await ConcealedPress.$ownOutcome.withValue(recordOwnFallback) {
                                        await ConcealedPress.$hostedOutcome.withValue(recordHostedFallback) {
                                            await runPlan()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            let mode = isLearnedSameDisplay ? "learned revealAndClick" : "other-display revealAndClick"
            #expect(outcome == .completed(reactionObserved: false), "\(mode) must end plan as .completed(reactionObserved: false)")
            #expect(downCount.withLock { $0 } == 1, "\(mode) must submit exactly one mouse-down")
            #expect(upCount.withLock { $0 } == 2, "\(mode) must post matching releases")
            #expect(fallbackOwnPressCount.withLock { $0 } == 0, "\(mode) must NEVER invoke fallback pressInPlace own sink")
            #expect(fallbackHostedPressCount.withLock { $0 } == 0, "\(mode) must NEVER invoke fallback pressInPlace hosted sink")
        }
    }

    @Test("Test-host safety guard blocks live CGEvent.post, session post, event taps, pointer warps, and mouseMoved fallback offline (Blocking 8)")
    func testHostGuardPreventsLiveHIDPostWithoutOverrides() async throws {
        let item = makeItem()
        let (appState, _, _) = makeWorld(locking: [], item: item, in: .visible)
        let source = try #require(CGEventSource(stateID: .hidSystemState))
        let clickEvents = try CGEvent.menuBarItemClick(
            on: item,
            at: CGPoint(x: 914, y: 14),
            button: .left,
            modifiers: [],
            source: source
        )
        let (context, state) = try appState.itemManager.prepareEventContinuation(
            for: clickEvents.down,
            item: item,
            repeating: 1,
            beforePost: nil,
            didPost: OSAllocatedUnfairLock(initialState: false)
        )
        let forbiddenMessages = OSAllocatedUnfairLock<[String]>(initialState: [])
        let leakedPosts = OSAllocatedUnfairLock(initialState: 0)
        let leakedWarps = OSAllocatedUnfairLock(initialState: 0)
        let liveRan = OSAllocatedUnfairLock(initialState: false)

        await MenuBarItemManager.$lowLevelPostFallbackSinkForTesting.withValue({ _, _ in
            leakedPosts.withLock { $0 += 1 }
        }) {
            await MouseHelpers.$warpOverrideForTesting.withValue({ _ in
                leakedWarps.withLock { $0 += 1 }
            }) {
                await MenuBarItemManager.$onForbiddenLivePost.withValue({ message in
                    forbiddenMessages.withLock { $0.append(message) }
                }) {
                    // 1. entryTapPostAction without entryTapPostOverride triggers the guard instead of posting.
                    MenuBarItemManager.entryTapPostAction(for: context)()

                    // 2. postSessionEvent without post override triggers the guard instead of posting.
                    MenuBarItemManager.postSessionEvent(clickEvents.up)

                    // 3. MouseHelpers.warpCursor blocks both CGWarpMouseCursorPosition and fallback mouseMoved.
                    MouseHelpers.warpCursor(to: CGPoint(x: 914, y: 14))

                    // 4. runEventContinuation without runner override refuses instead of entering live taps.
                    do {
                        try await appState.itemManager.runEventContinuation(context: context, state: state) {
                            liveRan.withLock { $0 = true }
                        }
                        Issue.record("Expected EventError.cannotComplete from test-host guard")
                    } catch MenuBarItemManager.EventError.cannotComplete {
                        // Expected guard refusal.
                    } catch {
                        Issue.record("Unexpected error: \(error)")
                    }
                }
            }
        }

        #expect(!liveRan.withLock { $0 }, "live event tap closure must never run in test host")
        #expect(leakedPosts.withLock { $0 } == 0, "low-level post sink must never be reached")
        #expect(leakedWarps.withLock { $0 } == 0, "low-level warp sink must never be reached")
        #expect(forbiddenMessages.withLock { $0.count } == 4)
    }

    // MARK: Preflight after isAnyMenuOpen & menu-toggle branch (M7)

    @Test("Revocation after isAnyMenuOpen stops before the first temporary reveal")
    func revocationAfterIsAnyMenuOpenStopsBeforeFirstReveal() async {
        let item = makeItem()
        let (appState, gate, controller) = makeWorld(locking: [.hidden], item: item, in: .hidden)
        guard let admitted = await gate.admitItemPress(
            item.uniqueIdentifier,
            origin: .request,
            isConcealed: true
        ) else {
            Issue.record("Expected admission")
            return
        }

        let pressCalls = OSAllocatedUnfairLock(initialState: 0)
        var revealToken: UInt64?

        let outcome = await ConcealedPress.$checkAnyMenuOpen.withValue({
            gate.relockAndHide()
            return false
        }) {
            await ConcealedPress.$ownOutcome.withValue({ _, _ in
                pressCalls.withLock { $0 += 1 }
                return .delivered(reactionObserved: true)
            }) {
                await appState.itemManager.revealAndPressConcealedItemOutcome(
                    item,
                    method: .pressInPlace,
                    controller: controller,
                    wasOwnerless: false,
                    authorization: admitted.authorization,
                    revealToken: &revealToken
                )
            }
        }

        #expect(outcome == .refused(.authorizationRevoked))
        #expect(revealToken == nil, "no temporary reveal may begin after revocation")
        #expect(controller.presenting.isEmpty)
        #expect(pressCalls.withLock { $0 } == 0)
    }

    @Test("Menu-toggle branch returns activationFailed on refusal and completed(false) on delivered close")
    func rejectedMenuToggleReturnsActivationFailedWhileDeliveredCloseSucceeds() async {
        let item = makeItem()
        let (appState, gate, controller) = makeWorld(locking: [.hidden], item: item, in: .hidden)
        guard let admitted = await gate.admitItemPress(
            item.uniqueIdentifier,
            origin: .request,
            isConcealed: true
        ) else {
            Issue.record("Expected admission")
            return
        }

        let key = item.canonicalIdentifier
        let menuWindowID: CGWindowID = 7777
        appState.itemManager.menusOpenedByClick[key] = [menuWindowID]
        var revealToken: UInt64?
        var keptManualReveal = false

        // 1. Refused press returns .activationFailed and preserves menusOpenedByClick.
        let refusedOutcome = await ConcealedPress.$ownOutcome.withValue({ _, _ in
            .refused(.authorizationRevoked)
        }) {
            await appState.itemManager.closeOpenMenuIfNeeded(
                item: item,
                mouseButton: .left,
                modifiers: [],
                wasOwnerless: false,
                menusBefore: [menuWindowID],
                authorization: admitted.authorization,
                controller: controller,
                revealToken: &revealToken,
                keptManualReveal: &keptManualReveal,
                trigger: .interactive
            )
        }
        #expect(refusedOutcome == .activationFailed)
        #expect(appState.itemManager.menusOpenedByClick[key] == [menuWindowID])

        // 2. Delivered press that closes the menu (reactionObserved: false) returns .completed(false).
        let deliveredOutcome = await ConcealedPress.$ownOutcome.withValue({ _, _ in
            .delivered(reactionObserved: false)
        }) {
            await appState.itemManager.closeOpenMenuIfNeeded(
                item: item,
                mouseButton: .left,
                modifiers: [],
                wasOwnerless: false,
                menusBefore: [menuWindowID],
                authorization: admitted.authorization,
                controller: controller,
                revealToken: &revealToken,
                keptManualReveal: &keptManualReveal,
                trigger: .interactive
            )
        }
        #expect(deliveredOutcome == .completed(reactionObserved: false))
        #expect(appState.itemManager.menusOpenedByClick[key] == nil)
    }

    // MARK: Overlapping reveal & independent per-open grant ownership (M8, Opus B2, Sol 5)

    @Test("Overlapping opens own independent grants and reveal tokens in both orderings")
    func overlappingOpensDoNotCancelNewerRevealOrGrant() async {
        let item = makeItem()
        let (appState, gate, controller) = makeWorld(locking: [.hidden], item: item, in: .hidden)
        let id = item.uniqueIdentifier
        let key = SectionLayoutRecord.key(id)

        // Ordering A: Open 1 mints G1 + T1; Open 2 admits while G1 is open -> mints independent G2 + T2.
        guard let open1 = await gate.admitItemPress(id, origin: .request, isConcealed: true) else {
            Issue.record("Expected open1 admission")
            return
        }
        let token1 = controller.beginTemporaryItemReveal(id, grantID: open1.mintedItemGrantID)
        #expect(controller.presenting.contains(key))
        #expect(open1.mintedItemGrantID != nil)

        guard let open2 = await gate.admitItemPress(id, origin: .request, isConcealed: true) else {
            Issue.record("Expected open2 admission")
            return
        }
        let token2 = controller.beginTemporaryItemReveal(id, grantID: open2.mintedItemGrantID)
        #expect(token2 != token1)
        #expect(open2.mintedItemGrantID != nil, "Open 2 must own its own independent grant ID")
        #expect(open2.mintedItemGrantID != open1.mintedItemGrantID)

        // Open 1 fails and cleans up its own token #1 and grant #1 -> Open 2's reveal and grant stay intact.
        appState.itemManager.cleanUpOwnedPressReveal(
            identifier: id,
            revealToken: token1,
            mintedItemGrantID: open1.mintedItemGrantID,
            controller: controller,
            gate: gate
        )
        #expect(controller.presenting.contains(key), "Open 1 must not end Open 2's temporary reveal")
        #expect(open2.authorization.isStillAuthorized, "Open 1 must not end Open 2's item grant")

        // Open 2 finishing cleans up cleanly.
        appState.itemManager.cleanUpOwnedPressReveal(
            identifier: id,
            revealToken: token2,
            mintedItemGrantID: open2.mintedItemGrantID,
            controller: controller,
            gate: gate
        )
        #expect(!controller.presenting.contains(key))
        #expect(!open2.authorization.isStillAuthorized)

        // Ordering B (Sol 5): Open 3 owns (G3, T3); Rebrab Bar click mints independent G4 while T3 is still
        // the active presentation token; T3 ending calls LiveRevealContext.presentationEnded(key, grantID: G3)
        // which ends G3 only and leaves Rebrab Bar's G4 authorized.
        guard let open3 = await gate.admitItemPress(id, origin: .request, isConcealed: true) else {
            Issue.record("Expected open3 admission")
            return
        }
        let token3 = controller.beginTemporaryItemReveal(id, grantID: open3.mintedItemGrantID)
        let barClick = gate.beginPresentationClick(id, isConcealed: true)
        guard let barAuth = barClick.authorization, let barGrantID = barClick.mintedItemGrantID else {
            Issue.record("Expected Rebrab Bar click to mint independent grant G4")
            return
        }
        #expect(barGrantID != open3.mintedItemGrantID)

        // Open 3's reveal T3 closes through the live SectionControlContext callback.
        controller.endTemporaryItemReveal(id, token: token3)
        #expect(!open3.authorization.isStillAuthorized, "Open 3's grant G3 ended with its presentation T3")
        #expect(barAuth.isStillAuthorized, "Ending Open 3's presentation T3 must not revoke Rebrab Bar's newer grant G4")

        gate.endItemGrant(key, id: barGrantID)
        #expect(!barAuth.isStillAuthorized)
    }

    // MARK: R2 Item 2: Grant deadline bounds, multi-owner cleanup, no borrowing, nil-ID safety

    @Test("Repeated opens after one Touch ID expire at the first grant's deadline and never extend the lock")
    func repeatedOpensEndAtFirstGrantDeadline() async throws {
        let item = makeItem()
        let (_, gate, _) = makeWorld(locking: [.hidden], item: item, in: .hidden)
        let id = item.uniqueIdentifier
        let key = SectionLayoutRecord.key(id)

        // T=0: First open asks Touch ID once -> G1 with deadline T+5m.
        let open1 = try #require(await gate.admitItemPress(id, origin: .request, isConcealed: true))
        #expect(script.asked == 1)
        #expect(open1.mintedItemGrantID != nil)

        // T=4m: Second open (e.g. kept deputy activate-item or proxy-press) admits without asking,
        // minting independent G2 capped at G1's deadline (T+5m, NEVER T+9m).
        clock.advance(.seconds(4 * 60))
        let open2 = try #require(await gate.admitItemPress(id, origin: .request, isConcealed: true))
        #expect(script.asked == 1, "covered second open does not prompt")
        #expect(open2.mintedItemGrantID != nil && open2.mintedItemGrantID != open1.mintedItemGrantID)

        // T=4m30s: Presentation click also caps its minted grant at G1's deadline.
        clock.advance(.seconds(30))
        let barClick = gate.beginPresentationClick(id, isConcealed: true)
        let barAuth = try #require(barClick.authorization)
        #expect(barClick.mintedItemGrantID != nil)

        // Advance past G1's 5-minute deadline: G1, G2, and barClick MUST ALL be expired!
        clock.advance(.seconds(31))
        #expect(!gate.isOpenedItem(key), "no covered grant may outlive the first grant's deadline")
        #expect(gate.needsItemGrant(id), "lock must require Touch ID again once G1 expires")
        #expect(open1.authorization.refusalReason() == .authorizationRevoked)
        #expect(open2.authorization.refusalReason() == .authorizationRevoked)
        #expect(barAuth.refusalReason() == .authorizationRevoked)

        // Next open MUST ask Touch ID again.
        let open3 = try #require(await gate.admitItemPress(id, origin: .request, isConcealed: true))
        #expect(script.asked == 2)
        if let id3 = open3.mintedItemGrantID { gate.endItemGrant(key, id: id3) }

        // Section-grant presentation click at T+4m is also capped at the section grant's deadline.
        #expect(await gate.unlocking([.hidden], origin: .request))
        clock.advance(.seconds(4 * 60))
        let sectionBarClick = gate.beginPresentationClick(id, isConcealed: true)
        let sectionBarAuth = try #require(sectionBarClick.authorization)
        gate.relock()
        #expect(sectionBarAuth.isStillAuthorized)
        clock.advance(.seconds(61))
        #expect(sectionBarAuth.refusalReason() == .authorizationRevoked, "presentation-click grant must not outlive its covering section grant")
    }

    @Test("Overlapping opens leave zero grants alive after re-hiding, and presentation-less press ends its own grant")
    func overlappingOpensLeaveNoGrantAfterRehiding() async throws {
        let item = makeItem()
        let (appState, gate, controller) = makeWorld(locking: [.hidden], item: item, in: .hidden)
        let id = item.uniqueIdentifier
        let key = SectionLayoutRecord.key(id)

        // Two overlapping opens both reveal the item, then the presentation conceals -> ZERO grants remain!
        let open1 = try #require(await gate.admitItemPress(id, origin: .request, isConcealed: true))
        let token1 = controller.beginTemporaryItemReveal(id, grantID: open1.mintedItemGrantID)
        let open2 = try #require(await gate.admitItemPress(id, origin: .request, isConcealed: true))
        let token2 = controller.beginTemporaryItemReveal(id, grantID: open2.mintedItemGrantID)
        #expect(open1.mintedItemGrantID != open2.mintedItemGrantID)

        // Ending Open 2 first keeps Open 1's presentation and G1 alive (Sol #4b).
        controller.endTemporaryItemReveal(id, token: token2)
        #expect(controller.presenting.contains(key), "ending newer open must not hide older open's presentation")
        #expect(open1.authorization.isStillAuthorized)
        #expect(!open2.authorization.isStillAuthorized)

        // Ending Open 1 re-hides and leaves zero grants alive.
        controller.endTemporaryItemReveal(id, token: token1)
        #expect(!controller.presenting.contains(key))
        #expect(!gate.isOpenedItem(key), "re-hiding must leave zero grants alive")
        #expect(gate.needsItemGrant(id))

        // Direct concealTemporarilyRevealedItem when both owners are active ends ALL owned grants.
        let open3 = try #require(await gate.admitItemPress(id, origin: .request, isConcealed: true))
        _ = controller.beginTemporaryItemReveal(id, grantID: open3.mintedItemGrantID)
        let open4 = try #require(await gate.admitItemPress(id, origin: .request, isConcealed: true))
        _ = controller.beginTemporaryItemReveal(id, grantID: open4.mintedItemGrantID)
        controller.concealTemporarilyRevealedItem(id)
        #expect(!controller.presenting.contains(key))
        #expect(!gate.isOpenedItem(key), "whole-item conceal must end every owned presentation grant")
        #expect(!open3.authorization.isStillAuthorized)
        #expect(!open4.authorization.isStillAuthorized)

        // Lead ruling + M8g: in-place open (right-click .showMenuInPlace with revealToken == nil)
        // on a locked Hidden item with NO Visible peer, driving BOTH display lookups from one
        // controlled display fixture (Blocking 8) and asserting the exact in-place sink ran.
        let controlledDisplay: CGDirectDisplayID = 77
        let quietPointer = MenuBarItemManager.SyntheticPointerHook(warp: { _ in }, hide: {}, show: {}, settle: {})
        let askedBeforeInPlace = script.asked
        let showMenuCalls = OSAllocatedUnfairLock(initialState: 0)
        func runInPlaceRightClick(
            _ auth: PressAuthorization?,
            _ grantID: UInt64?,
            onSink: @escaping @MainActor @Sendable (PressAuthorization) -> Void = { _ in }
        ) async -> MenuBarItemActivationOutcome {
            await MenuBarItemManager.$syntheticPointerOverride.withValue(quietPointer) {
                await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in }) {
                    await MenuBarItemManager.$eventContinuationRunnerOverride.withValue({ _, _ in }) {
                        await ConcealedPress.$activeMenuBarDisplayID.withValue({ controlledDisplay }) {
                            await ConcealedPress.$ownerMenuWindowIDs.withValue({ _ in [] }) {
                                await ConcealedPress.$showMenuOutcome.withValue({ _, _, passedAuth in
                                    showMenuCalls.withLock { $0 += 1 }
                                    onSink(passedAuth)
                                    return .delivered(reactionObserved: true)
                                }) {
                                    await appState.itemManager.clickConcealedItem(
                                        item: item,
                                        with: .right,
                                        on: controlledDisplay,
                                        authorization: auth,
                                        mintedItemGrantID: grantID,
                                        trigger: .interactive
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }

        let firstInPlace = await runInPlaceRightClick(nil, nil) { _ in }
        #expect(firstInPlace == .completed(reactionObserved: true))
        #expect(showMenuCalls.withLock { $0 } == 1, "first open must hit the controlled in-place showMenu sink")
        #expect(script.asked == askedBeforeInPlace + 1, "first in-place open must ask Touch ID")
        #expect(gate.isOpenedItem(key), "authenticated Touch ID grant keeps its 5-minute window after in-place open")

        // Second in-place open at T+4m does NOT ask Touch ID and ends its derived grant on return.
        clock.advance(.seconds(4 * 60))
        let secondInPlace = await runInPlaceRightClick(nil, nil) { _ in }
        #expect(secondInPlace == .completed(reactionObserved: true))
        #expect(showMenuCalls.withLock { $0 } == 2)
        #expect(script.asked == askedBeforeInPlace + 1, "second in-place open inside 5m window must not ask again")
        #expect(gate.isOpenedItem(key), "original authenticated grant remains valid until T+5m")

        // Past T+5m from the original Touch ID, repeated opens NEVER extended the deadline -> asks again!
        clock.advance(.seconds(61))
        #expect(!gate.isOpenedItem(key), "repeated in-place opens must never extend past the 5m deadline")
        #expect(gate.needsItemGrant(id))
        let thirdInPlace = await runInPlaceRightClick(nil, nil) { _ in }
        #expect(thirdInPlace == .completed(reactionObserved: true))
        #expect(showMenuCalls.withLock { $0 } == 3)
        #expect(script.asked == askedBeforeInPlace + 2, "open past the 5m deadline must ask Touch ID again")
        #expect(gate.isOpenedItem(key))

        // Zen start revokes the authenticated Touch ID grant immediately.
        gate.noteZenStarted()
        #expect(!gate.isOpenedItem(key), "Zen start must revoke every active Touch ID grant at once")
        #expect(gate.needsItemGrant(id))

        // 2. M8g: Derived (no-prompt) Bar grant opened in place (revealToken == nil) MUST end before returning!
        #expect(await gate.unlocking([.hidden], origin: .request))
        let derivedBarClick = gate.beginPresentationClick(id, isConcealed: true)
        let derivedAuth = try #require(derivedBarClick.authorization)
        let derivedGrantID = try #require(derivedBarClick.mintedItemGrantID)
        gate.relock()
        #expect(gate.isOpenedItem(key), "derived Bar grant must be active after Bar relock")

        let grantAliveAtSink = OSAllocatedUnfairLock(initialState: false)
        let derivedOutcome = await runInPlaceRightClick(derivedAuth, derivedGrantID) { auth in
            let isAlive = auth.isStillAuthorized && gate.isOpenedItem(key)
            grantAliveAtSink.withLock { $0 = isAlive }
        }
        #expect(derivedOutcome == .completed(reactionObserved: true))
        #expect(showMenuCalls.withLock { $0 } == 4, "derived Bar click must reach the exact controlled in-place sink (M8g)")
        #expect(grantAliveAtSink.withLock { $0 }, "derived grant must be live at dispatch sink")
        #expect(!gate.isOpenedItem(key), "derived no-prompt grant with no temporary reveal must end before returning (M8g)")
        #expect(gate.needsItemGrant(id))
    }

    private nonisolated struct InertCaptureReader: MenuBarCaptureReading {
        func captureBand(displayID _: CGDirectDisplayID) async -> (frame: CGRect, menuMaxX: CGFloat?) { (.zero, nil) }
        func displayBounds() -> [CGRect] { [] }
        func overflowBounds(displayID _: CGDirectDisplayID) async -> [CGRect] { [] }
        func hostingCapture(displayID _: CGDirectDisplayID) async -> ScreenCapture.MenuBarHostingCapture? { nil }
        func barWindowCapture(ownerPID _: pid_t, displayID _: CGDirectDisplayID) async -> ScreenCapture.MenuBarHostingCapture? { nil }
        func displayStripCapture(displayID _: CGDirectDisplayID) async -> ScreenCapture.MenuBarHostingCapture? { nil }
        func menuBarItems(displayID _: CGDirectDisplayID) async -> [MenuBarItem] { [] }
        func liveBounds(for _: [(item: MenuBarItem, bounds: CGRect)]) async -> (bounds: [String: CGRect], ambiguous: Set<String>) { ([:], []) }
    }

    @Test("Overlapping grantless/granted reveals, expired direct cleanup, module holds, and real RevealCaptureSession re-plan hiding without applyNow() (Blocking 7 & 8, Sol S2, M8j)")
    func overlappingGrantlessAndGrantedRevealsReapplyHidingPlan() async throws {
        let bundle = "com.example.b2"
        let item = makeItem(bundle: bundle, title: "Secret", pid: 7300)
        // Retain appState across every assertion so RevealGate's weak menuBarManager stays live (Blocking 8).
        let (appState, gate, controller, hider) = makeWorldWithHider(locking: [.hidden], item: item, in: .hidden)
        let id = item.uniqueIdentifier
        let key = SectionLayoutRecord.key(id)
        #expect(gate.menuBarManager === appState.menuBarManager)
        // Wait for any initial setup apply scheduled by setSection in makeWorldWithHider to settle.
        _ = await hider.waitForApplyCount(1)
        let baselineApplies = hider.appliedPlans.count

        // Direction A: grantless hold enters presenting first -> scheduled apply still hides bundle.
        let holdToken = controller.beginTemporaryItemReveal(id, grantID: nil)
        #expect(await hider.waitForApplyCount(baselineApplies + 1), "entering presenting must schedule apply")
        let planAfterHold = try #require(hider.appliedPlans.last)
        #expect(planAfterHold.plan.hiddenApps.contains(bundle))
        #expect(!planAfterHold.presenting.contains(bundle), "grantless hold on locked item must not enter presentingBundleIDs")

        // Now an authorized open adds a grant-bearing reveal for the same key while holdToken is still in presenting.
        let appliesBeforeGrant = hider.appliedPlans.count
        let open = try #require(await gate.admitItemPress(id, origin: .request, isConcealed: true))
        let grantToken = controller.beginTemporaryItemReveal(id, grantID: open.mintedItemGrantID)
        #expect(
            await hider.waitForApplyCount(appliesBeforeGrant + 1),
            "adding a granted reveal over a grantless hold must schedule apply without applyNow()"
        )
        let planAfterGrant = try #require(hider.appliedPlans.last)
        #expect(!planAfterGrant.plan.hiddenApps.contains(bundle), "applied plan must now show the authorized app")
        #expect(planAfterGrant.presenting.contains(bundle), "presentingBundleIDs must contain the authorized app bundle")

        // Direction B: granted reveal ends while grantless holdToken still keeps key in presenting ->
        // single re-plan owner (RevealGate.endItemGrant -> sectionController.refresh()) schedules apply and re-hides bundle!
        let appliesBeforeEnd = hider.appliedPlans.count
        controller.endTemporaryItemReveal(id, token: grantToken)
        #expect(
            await hider.waitForApplyCount(appliesBeforeEnd + 1),
            "ending a granted reveal while a grantless hold remains must schedule apply via endItemGrant (M8j)"
        )
        let planAfterEnd = try #require(hider.appliedPlans.last)
        #expect(planAfterEnd.plan.hiddenApps.contains(bundle), "applied plan must re-hide bundle once its only grant ends")
        #expect(!planAfterEnd.presenting.contains(bundle))
        #expect(controller.presenting.contains(key), "grantless hold token stays registered in presenting")

        // Blocking 7 (Sol B7, M8j): direct grant removal via gate.endItemGrant AFTER the virtual clock has
        // already passed the grant's deadline while the expiry task is STILL pending must ALSO schedule apply
        // and re-hide bundle (must never drop the sole re-plan signal!).
        let expiredOpen = try #require(await gate.admitItemPress(id, origin: .request, isConcealed: true))
        let expiredGrantID = try #require(expiredOpen.mintedItemGrantID)
        let appliesBeforeDirectShow = hider.appliedPlans.count
        controller.scheduleApply()
        #expect(await hider.waitForApplyCount(appliesBeforeDirectShow + 1))
        #expect(try !#require(hider.appliedPlans.last).plan.hiddenApps.contains(bundle))

        // Advance past deadline while expiry task remains parked; isOpenedItem(key) is now false BEFORE endItemGrant!
        clock.advance(RevealGate.longestUnlock + .seconds(1))
        #expect(!gate.isOpenedItem(key), "virtual clock passed deadline before expiry task ran")
        let appliesBeforeExpiredEnd = hider.appliedPlans.count
        gate.endItemGrant(key, id: expiredGrantID)
        #expect(
            await hider.waitForApplyCount(appliesBeforeExpiredEnd + 1),
            "removing an already-past-deadline last grant must still schedule apply before expiry task runs (Sol B7, M8j)"
        )
        #expect(try #require(hider.appliedPlans.last).plan.hiddenApps.contains(bundle))

        // Should-fix 10 (Sol S2): run a REAL RevealCaptureSession against controller while BOTH a module hold
        // and a user open's grant are active -> capture cleanup ends only its own capture token!
        let holds = HeldItemReveals(
            reveal: { controller.revealItemTemporarily($0) },
            conceal: { controller.concealTemporarilyRevealedItem($0) }
        )
        holds.hold(id, for: "com.example.module")
        let userOpen = try #require(await gate.admitItemPress(id, origin: .request, isConcealed: true))
        let userToken = controller.beginTemporaryItemReveal(id, grantID: userOpen.mintedItemGrantID)
        let tokensBeforeCapture = Set((controller.activeTemporaryReveals[key] ?? []).map(\.token))
        let sessionSawSettledCall = OSAllocatedUnfairLock(initialState: false)
        let captureSession = RevealCaptureSession(
            sources: RevealCaptureSession.Sources(
                settledItems: { _ in
                    sessionSawSettledCall.withLock { $0 = true }
                    return []
                },
                renderSettle: { _ in .settled },
                reader: InertCaptureReader()
            ),
            displayID: 77,
            controller: controller,
            waitWhileMoving: {},
            isLocked: { _ in false },
            cropper: AXBoundsCropper(screenIsLocked: { false }, captureIsAllowed: { false }),
            shouldSkip: { _ in false },
            admit: { _ in nil },
            commit: { _, _, _ in nil }
        )
        let reached = await captureSession.capture([[item]])
        #expect(sessionSawSettledCall.withLock { $0 }, "real RevealCaptureSession must have run reveal + defer conceal")
        #expect(reached.count == 1)
        let tokensAfterCapture = Set((controller.activeTemporaryReveals[key] ?? []).map(\.token))
        #expect(
            tokensAfterCapture == tokensBeforeCapture,
            "RevealCaptureSession must release its own capture token immediately while leaving hold and user tokens intact (Sol S1)"
        )
        #expect(userOpen.authorization.isStillAuthorized, "real RevealCaptureSession cleanup must not cancel user open's grant")
        #expect(gate.isOpenedItem(key))

        // Ending userToken under a module hold STILL ends userOpen's grant while leaving module hold in presenting!
        controller.endTemporaryItemReveal(id, token: userToken)
        #expect(!userOpen.authorization.isStillAuthorized, "module hold must not block token-specific grant cleanup")
        #expect(controller.presenting.contains(key), "module hold stays in presenting")

        controller.endTemporaryItemReveal(id, token: holdToken)
        holds.release(id, for: "com.example.module")
        #expect(!controller.presenting.contains(key))
        #expect(gate.menuBarManager === appState.menuBarManager)
    }

    @Test("Exhausted external trigger hides immediately while retaining LearnedOpenMethods record (R5, Opus N6)")
    func exhaustedExternalTriggerHidesImmediatelyAndKeepsLearnedMethods() async throws {
        let item = makeItem(bundle: "com.example.r5", title: "ExtItem", pid: 7400)
        let (appState, gate, controller) = makeWorld(locking: [.hidden], item: item, in: .hidden)
        let id = item.uniqueIdentifier
        let key = SectionLayoutRecord.key(id)
        let identity = appState.itemManager.openMethodIdentity(for: item)
        let learnedSuiteName = "PressDispatchR5-\(UUID().uuidString)"
        let learnedDefaults = try #require(UserDefaults(suiteName: learnedSuiteName))
        learnedDefaults.removePersistentDomain(forName: learnedSuiteName)
        defer { learnedDefaults.removePersistentDomain(forName: learnedSuiteName) }
        let learnedStore = LearnedOpenMethods(defaults: learnedDefaults)
        // Prime a previously learned method in an isolated defaults suite so recording `nil` on exhaustion is directly observable.
        learnedStore.record(.pressInPlace, for: identity, clickedWith: .left, fromAnotherDisplay: false, modified: false)
        #expect(learnedStore.method(for: identity) == .pressInPlace)

        let controlledDisplay: CGDirectDisplayID = 77
        let quietPointer = MenuBarItemManager.SyntheticPointerHook(warp: { _ in }, hide: {}, show: {}, settle: {})
        let noHitHooks = MenuBarItemDirectPresser.DirectPressHooks(
            isTrusted: { true },
            hitElement: { _ in nil }
        )
        let emptyReader = ClickBoundsRead.TestReader(
            ownApp: { _ in [] },
            everyApp: { [] },
            drawnBar: { nil },
            displays: { [CGRect(x: 0, y: 0, width: 1440, height: 900)] }
        )
        let outcome = await ConcealedPress.$learnedOpenMethodsSuiteName.withValue(learnedSuiteName) {
            await ClickBoundsRead.$testReader.withValue(emptyReader) {
                await MenuBarItemDirectPresser.$testHooks.withValue(noHitHooks) {
                    await MenuBarItemManager.$syntheticPointerOverride.withValue(quietPointer) {
                        await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in }) {
                            await MenuBarItemManager.$eventContinuationRunnerOverride.withValue({ _, _ in }) {
                                await ConcealedPress.$activeMenuBarDisplayID.withValue({ controlledDisplay }) {
                                    await ConcealedPress.$ownerMenuWindowIDs.withValue({ _ in [] }) {
                                        await ConcealedPress.$checkAnyMenuOpen.withValue({ false }) {
                                            await ConcealedPress.$waitForDrawn.withValue({ _ in true }) {
                                                await ConcealedPress.$ownOutcome.withValue({ _, _ in .notDispatched }) {
                                                    await ConcealedPress.$hostedOutcome.withValue({ _, _ in .notDispatched }) {
                                                        await ConcealedPress.$showMenuOutcome.withValue({ _, _, _ in .notDispatched }) {
                                                            await appState.itemManager.clickConcealedItem(
                                                                item: item,
                                                                with: .left,
                                                                on: controlledDisplay,
                                                                trigger: .external
                                                            )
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
        #expect(outcome == .activationFailed)
        #expect(controller.presenting.isEmpty, "exhausted external trigger must conceal immediately without leaving a reveal (R5)")
        #expect(!gate.isOpenedItem(key), "exhausted external trigger must clean up its minted grant immediately")
        #expect(
            learnedStore.method(for: identity) == nil,
            "exhausted external trigger must still record nil in LearnedOpenMethods (R5)"
        )
    }

    @Test("Multi-section Bar handoff survives Bar close when app also has a Visible item (Sol S1, Opus N1)")
    func multiSectionBarHandoffSurvivesCloseWhenAppHasVisibleItem() async throws {
        let multiDefaults = try RevealLockFixture.defaults()
        let multiScript = RevealLockScript()
        let multiGate = RevealLockFixture.gate(multiScript, clock, multiDefaults, locking: [.hidden, .alwaysHidden])
        let visID = "com.mixed:Visible"
        let hidID = "com.mixed:Hidden"
        let alwID = "com.mixed:Always"
        RevealLockFixture.assign([visID: .visible, hidID: .hidden, alwID: .alwaysHidden], in: multiDefaults)

        // Unlock Hidden (as the Rebrab Bar does) while Always Hidden remains locked.
        #expect(await multiGate.unlocking([.hidden], origin: .request))
        #expect(!multiGate.needsItemGrant(hidID), "Visible peer exempts Hidden item from sibling-only Always Hidden lock")

        let admission = multiGate.beginPresentationClick(hidID, isConcealed: true)
        let barAuth = try #require(admission.authorization)
        let barGrantID = try #require(admission.mintedItemGrantID, "Bar handoff must mint an independent grant capped at Hidden's grant")

        // Bar closes -> section grant ends, but barGrantID keeps the Bar click authorized.
        multiGate.relock()
        #expect(barAuth.isStillAuthorized, "multi-section Bar open must survive normal Bar close")

        // Grant is still capped at Hidden's original 5-minute deadline.
        clock.advance(RevealGate.longestUnlock + .seconds(1))
        #expect(barAuth.refusalReason() == .authorizationRevoked)
        multiGate.endItemGrant(SectionLayoutRecord.key(hidID), id: barGrantID)
        #expect(multiScript.asked == 1)
    }

    @Test("Grantless open binds no other open's item grant, and nil-ID cleanup revokes nothing beyond its own grant")
    func grantlessOpenNeverBorrowsOrRevokesOtherGrants() async throws {
        // 1. Section-unlocked open 2 binds its section grant rather than open 1's item grant (Sol #4a).
        let item = makeItem()
        let (appState, gate, controller) = makeWorld(locking: [.hidden], item: item, in: .hidden)
        let id = item.uniqueIdentifier
        let key = SectionLayoutRecord.key(id)

        let open1 = try #require(await gate.admitItemPress(id, origin: .request, isConcealed: true))
        let g1 = try #require(open1.mintedItemGrantID)
        #expect(await gate.unlocking([.hidden], origin: .request))

        let open2 = try #require(await gate.admitItemPress(id, origin: .request, isConcealed: true))
        #expect(open2.mintedItemGrantID == nil, "section grant covers open 2; no item grant minted")

        // Open 1 fails and ends G1 -> Open 2 stays authorized (bound to section grant, NOT G1)!
        gate.endItemGrant(key, id: g1)
        #expect(!open1.authorization.isStillAuthorized)
        #expect(open2.authorization.isStillAuthorized, "ending open 1's item grant must not revoke section-authorized open 2")

        // 2. Grantless presentation ending (nil grantID) must NEVER revoke another open's Bar grant (Sol #4b).
        let grantlessToken = controller.beginTemporaryItemReveal(id, grantID: nil)
        let barClick = gate.beginPresentationClick(id, isConcealed: true)
        let barAuth = try #require(barClick.authorization)
        let barGrantID = try #require(barClick.mintedItemGrantID)

        controller.endTemporaryItemReveal(id, token: grantlessToken)
        #expect(barAuth.isStillAuthorized, "ending a grantless reveal must not revoke an unrelated Bar grant")

        // Real AppSectionControlContext.presentationEnded(key, grantID: nil) is also a strict no-op.
        let appContext = AppSectionControlContext(appState: appState, revealAttribution: RevealAttribution())
        appContext.presentationEnded(key, grantID: nil)
        #expect(barAuth.isStillAuthorized, "AppSectionControlContext nil-ID cleanup must leave other grants intact")
        appContext.presentationEnded(key, grantID: barGrantID)
        #expect(!barAuth.isStillAuthorized)

        // 3. Opus S3: only Always Hidden locked; Hidden item (no Always Hidden sibling) mints nothing
        //    on beginPresentationClick, binds .unprotected, and its failure revokes nothing.
        let s3Defaults = try RevealLockFixture.defaults()
        let s3Script = RevealLockScript()
        let s3Gate = RevealLockFixture.gate(s3Script, clock, s3Defaults, locking: [.alwaysHidden])
        let hiddenID = "com.unlocked.app:HiddenItem"
        let lockedOtherID = "com.other.secret:Always"
        RevealLockFixture.assign([hiddenID: .hidden, lockedOtherID: .alwaysHidden], in: s3Defaults)

        let s3Bar = s3Gate.beginPresentationClick(hiddenID, isConcealed: true)
        #expect(s3Bar.mintedItemGrantID == nil, "uncovered Hidden item must mint no item grant when only Always Hidden is locked")
        let s3Search = try #require(await s3Gate.admitItemPress(hiddenID, origin: .request, isConcealed: true))
        #expect(s3Search.mintedItemGrantID == nil)
        #expect(s3Search.authorization.scope == .item(key: SectionLayoutRecord.key(hiddenID), boundGrant: .unprotected))
        #expect(s3Script.asked == 0)
    }

    // MARK: R2 Item 3: Menu-toggle preserves priorSiblings across panel close

    @Test("closeOpenMenuIfNeeded preserves pre-wait sibling context when a duplicate sibling disappears during close")
    func closeOpenMenuPreservesPriorSiblingsAcrossClose() async throws {
        let a2 = makeItem(bundle: "com.example.dup", title: "Status", pid: 7200)
        let a1 = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.dup"), title: "Status", windowID: 43, instanceIndex: 1),
            windowID: 43,
            ownerPID: 7200,
            sourcePID: 7200,
            bounds: CGRect(x: 860, y: 2, width: 24, height: 24),
            title: "Status",
            isOnScreen: true
        )
        let (appState, _, controller) = makeWorld(locking: [], item: a2, in: .hidden)
        appState.itemManager.itemCache[.hidden] = [a2, a1]
        // Capture sibling context BEFORE panel close (while both Status items are present).
        let capturedBeforeClose = appState.itemManager.siblingIdentityContext(for: a2)
        #expect(capturedBeforeClose.hasKnownSiblings)
        #expect(capturedBeforeClose.hasDuplicateSiblingTitle)

        // During panel close, A2 disappears and A1 renumbers to index 0, so live cache has only 1 item.
        appState.itemManager.itemCache[.hidden] = [a2]
        let menuWindowID: CGWindowID = 888
        appState.itemManager.menusOpenedByClick[a2.canonicalIdentifier] = [menuWindowID]

        let performCalls = OSAllocatedUnfairLock(initialState: 0)
        let notices = OSAllocatedUnfairLock<[String]>(initialState: [])
        let execHooks = InProcessPressExecutor.TestHooks(
            extrasBarChildren: { _ in
                let elem = AXUIElementCreateApplication(7200)
                return [.init(element: elem, pid: 7200, labels: AXRawElementLabels(title: "Status"), candidates: [elem])]
            },
            pressElement: { _, _, _, _ in
                performCalls.withLock { $0 += 1 }
                return .pressed
            }
        )
        var revealToken: UInt64?
        var keptManualReveal = false
        let outcome = await ConcealedPress.$identityNotice.withValue({ msg in notices.withLock { $0.append(msg) } }) {
            await InProcessPressExecutor.$testHooks.withValue(execHooks) {
                await appState.itemManager.closeOpenMenuIfNeeded(
                    item: a2,
                    mouseButton: .left,
                    modifiers: [],
                    wasOwnerless: false,
                    menusBefore: [menuWindowID],
                    authorization: .unconstrained(),
                    controller: controller,
                    priorSiblings: capturedBeforeClose,
                    revealToken: &revealToken,
                    keptManualReveal: &keptManualReveal,
                    trigger: .interactive
                )
            }
        }
        #expect(outcome == .identityUnverified, "menu toggle must forward priorSiblings and refuse renumbered duplicate")
        #expect(performCalls.withLock { $0 } == 0)
        #expect(notices.withLock { $0.count } == 1)
    }
}
