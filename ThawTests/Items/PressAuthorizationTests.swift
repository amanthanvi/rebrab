//
//  PressAuthorizationTests.swift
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
@testable import Thaw

extension PressAuthorization {
    /// Test-only unconstrained authorization token (removed from production code per H-PRESS R2 item 4).
    nonisolated static func unconstrained(deputy: DeputyAdmission? = nil) -> PressAuthorization {
        PressAuthorization(
            gate: PressCommitGate(),
            capturedSecurityGeneration: 0,
            capturedZenStarts: 0,
            scope: .item(key: "", boundGrant: .unprotected),
            deputy: deputy
        )
    }
}

private nonisolated final class SpyMenuBarItemPresser: MenuBarItemPressing, @unchecked Sendable {
    let onPress: @Sendable (() -> Bool) -> MenuBarItemPressOutcome
    init(onPress: @escaping @Sendable (() -> Bool) -> MenuBarItemPressOutcome) {
        self.onPress = onPress
    }

    func press(
        _: MenuBarItemPressTarget,
        at _: CGPoint?,
        mayCommit: @Sendable () -> Bool
    ) async -> MenuBarItemPressOutcome {
        onPress(mayCommit)
    }
}

/// In-flight revocation, commit-gate snapshots, helper dispatch policy, grant binding,
/// and bounded off-main execution for protected presses (wringer 01#9, MB-SEC-056).
@MainActor
@Suite("Press authorization and commit gates", .serialized, .scratchDefaults)
struct PressAuthorizationTests {
    private let script = RevealLockScript()
    private let clock = RevealLockClock()
    private let defaults: UserDefaults

    init() throws {
        defaults = try RevealLockFixture.defaults()
    }

    private func gate(locking sections: [MenuBarSectionName] = [.hidden]) -> RevealGate {
        RevealLockFixture.gate(script, clock, defaults, locking: sections)
    }

    private func waitForPromptWaiters(
        _ gate: RevealGate,
        count: Int,
        timeout: Duration = .seconds(5),
        sourceLocation: SourceLocation = #_sourceLocation
    ) async -> Bool {
        let joined = await gate.waitForPromptWaitersForTesting(count, timeout: timeout)
        if !joined {
            Issue.record("Timed out waiting for \(count) prompt waiter(s) to register", sourceLocation: sourceLocation)
        }
        return joined
    }

    private func waitForHeldPrompt(
        _ script: RevealLockScript,
        count: Int,
        timeout: Duration = .seconds(5),
        stopIf earlyExit: RevealLockStickySignal? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async -> Bool {
        let held = await script.waitForHeldPrompt(count, timeout: timeout, stopIf: earlyExit)
        if !held {
            Issue.record("Timed out or exited early waiting for held prompt #\(count) to register", sourceLocation: sourceLocation)
        }
        return held
    }

    // MARK: AX commit gate, InProcessPressExecutor wiring, and direct AX presser (M1, M3)

    @Test("Revocation after lookup and before commit blocks AXPress, AXShowMenu, InProcessPressExecutor, and AXItemPresser")
    func axPressRefusedWhenRevokedAfterLookupBeforePerformAction() async {
        let gate = gate(locking: [.hidden])
        RevealLockFixture.assign(["com.example.secret:Item": .hidden], in: defaults)
        let admitted = await gate.admitItemPress(
            "com.example.secret:Item",
            origin: .request,
            isConcealed: true
        )
        #expect(admitted != nil)
        guard let authorization = admitted?.authorization else { return }

        // 1. Real InProcessPressExecutor.pressStatusItem path: lookup finishes while authorized,
        // revocation fires before mayCommit/perform runs -> refused, perform count == 0.
        let foreignPID = getpid() + 100_000
        let item = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.secret"), title: "Item", windowID: 1, instanceIndex: 0),
            windowID: 1,
            ownerPID: foreignPID,
            sourcePID: foreignPID,
            bounds: CGRect(x: 900, y: 2, width: 24, height: 24),
            title: "Item",
            isOnScreen: true
        )
        let match = AXStatusItemMatch(item: item, hasKnownSiblings: false)
        let executorPerformCalls = OSAllocatedUnfairLock(initialState: 0)
        let commitGate = gate.commitGate
        let targetElement = AXElement(AXUIElementCreateApplication(foreignPID))
        let pressStatusHooks = InProcessPressExecutor.TestHooks(
            extrasBarChildren: { _ in
                [
                    InProcessPressBarChild(
                        element: targetElement.raw,
                        pid: foreignPID,
                        labels: AXRawElementLabels(title: "Item"),
                        candidates: [targetElement.raw]
                    ),
                ]
            },
            pressElement: { _, _, _, mayCommit in
                // Revocation fires after Phase 1 lookup completes and right before Phase 2 commit.
                commitGate.update { $0.securityGeneration += 1 }
                return AXPrimitives.press(
                    mayCommit: mayCommit,
                    perform: {
                        executorPerformCalls.withLock { $0 += 1 }
                        return .success
                    },
                    ownerPID: { nil }
                )
            }
        )
        let executorOutcome = await InProcessPressExecutor.$testHooks.withValue(pressStatusHooks) {
            await InProcessPressExecutor.pressStatusItem(
                pid: foreignPID,
                match: match,
                action: kAXPressAction,
                authorization: authorization
            )
        }
        #expect(executorOutcome == .refused(.authorizationRevoked))
        #expect(executorPerformCalls.withLock { $0 } == 0)

        // 2. Direct AXPrimitives.press (both AXPress and AXShowMenu) refuses revoked authorization.
        gate.relockAndHide()
        #expect(authorization.refusalReason() == .authorizationRevoked)

        let performCalls = OSAllocatedUnfairLock(initialState: 0)
        for _ in [kAXPressAction, kAXShowMenuAction] {
            let result = AXPrimitives.press(
                mayCommit: { authorization.isStillAuthorized },
                perform: {
                    performCalls.withLock { $0 += 1 }
                    return .success
                },
                ownerPID: { nil }
            )
            #expect(result == .refused)
        }
        #expect(performCalls.withLock { $0 } == 0)

        // 3. Direct AXItemPresser honors mayCommit and returns wasRefused before AXUIElementPerformAction.
        let target = MenuBarItemPressTarget(
            element: AXUIElementCreateApplication(getpid()),
            ownerPID: getpid()
        )
        let axPerformCalls = OSAllocatedUnfairLock(initialState: 0)
        let directOutcome = await AXItemPresser.$performActionOverride.withValue({ _, _ in
            axPerformCalls.withLock { $0 += 1 }
            return .success
        }) {
            await AXItemPresser().press(
                target,
                at: nil,
                mayCommit: { authorization.isStillAuthorized }
            )
        }
        #expect(!directOutcome.didOpen)
        #expect(directOutcome.wasRefused)
        #expect(axPerformCalls.withLock { $0 } == 0, "AXUIElementPerformAction sink must stay untouched on refusal")
    }

    // MARK: Helper policy & live helper-bypass pin (M2)

    @Test("Helper timeout, cancellation, or exit returns uncertain and never falls back in-process")
    func helperTimeoutCancellationOrExitNeverFallsBackInProcess() async {
        let auth = PressAuthorization.unconstrained()
        let cases: [MenuBarAXQueries.HelperCallOutcome] = [.timedOut, .cancelled, .processExited]
        for helperOutcome in cases {
            let fallbackCalls = OSAllocatedUnfairLock(initialState: 0)
            let outcome = await MenuBarAXQueries.dispatchPressWithHelperPolicy(
                authorization: auth,
                sendHelper: { helperOutcome },
                inProcessFallback: {
                    fallbackCalls.withLock { $0 += 1 }
                    return .delivered(reactionObserved: false)
                }
            )
            #expect(outcome == .uncertain)
            #expect(fallbackCalls.withLock { $0 } == 0)
        }
    }

    @Test("Helper notDispatched rechecks authorization before running in-process fallback")
    func helperNotDispatchedRechecksAuthorizationBeforeInProcessPress() async {
        let gate = gate(locking: [.hidden])
        RevealLockFixture.assign(["com.example.secret:Item": .hidden], in: defaults)
        guard let admitted = await gate.admitItemPress(
            "com.example.secret:Item",
            origin: .request,
            isConcealed: true
        ) else {
            Issue.record("Expected admission")
            return
        }

        let fallbackCalls = OSAllocatedUnfairLock(initialState: 0)
        let refusedOutcome = await MenuBarAXQueries.dispatchPressWithHelperPolicy(
            authorization: admitted.authorization,
            sendHelper: {
                // Revoke while helper reports it did not dispatch.
                gate.commitGate.update { $0.securityGeneration += 1 }
                return .notDispatched
            },
            inProcessFallback: {
                fallbackCalls.withLock { $0 += 1 }
                return .delivered(reactionObserved: false)
            }
        )
        #expect(refusedOutcome == .refused(.authorizationRevoked))
        #expect(fallbackCalls.withLock { $0 } == 0)

        // When still authorized, notDispatched proceeds to in-process press once.
        let freshAuth = PressAuthorization.unconstrained()
        let okOutcome = await MenuBarAXQueries.dispatchPressWithHelperPolicy(
            authorization: freshAuth,
            sendHelper: { .notDispatched },
            inProcessFallback: {
                fallbackCalls.withLock { $0 += 1 }
                return .delivered(reactionObserved: false)
            }
        )
        #expect(okOutcome == .delivered(reactionObserved: false))
        #expect(fallbackCalls.withLock { $0 } == 1)
    }

    @Test("Live press entry points in MenuBarAXQueries route through InProcessPressExecutor, never ThawAXHelper")
    func liveAXPressesBypassSubprocessHelper() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = root.appendingPathComponent("Thaw/Items/Interaction/MenuBarAXQueries.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        let pressBlock = source.components(separatedBy: "// MARK: Presses").last ?? ""
        // Strip line and block comments so doc comments explaining the bypass do not trip the code scan.
        let withoutBlockComments = pressBlock.replacingOccurrences(
            of: "/\\*[\\s\\S]*?\\*/",
            with: "",
            options: .regularExpression
        )
        let codeOnly = withoutBlockComments
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                let text = String(line)
                if let range = text.range(of: "//") {
                    return String(text[..<range.lowerBound])
                }
                return text
            }
            .joined(separator: "\n")
        #expect(codeOnly.contains("InProcessPressExecutor.pressStatusItem"))
        #expect(codeOnly.contains("InProcessPressExecutor.pressHostedItem"))
        #expect(codeOnly.contains("InProcessPressExecutor.pressHostedItemByProcess"))
        #expect(!codeOnly.contains("MenuBarAXSubprocess"))
    }

    // MARK: Grant binding, read-time expiry, assignment, Zen, termination (M6, Carbon 2, Carbon 3)

    @Test("Section relock then re-unlock does not revive an earlier open")
    func sectionRelockThenReunlockDoesNotReviveEarlierOpen() async {
        let gate = gate(locking: [.hidden])
        RevealLockFixture.assign(["com.example.secret:Item": .hidden], in: defaults)
        #expect(await gate.unlocking([.hidden], origin: .request))

        // Capture authorization under section grant #1.
        guard let admitted = await gate.admitItemPress(
            "com.example.secret:Item",
            origin: .request,
            isConcealed: true
        ) else {
            Issue.record("Expected admission under section grant #1")
            return
        }
        #expect(admitted.mintedItemGrantID == nil)
        #expect(admitted.authorization.isStillAuthorized)

        // Normal relock clears section grant #1 (without bumping securityGeneration);
        // a brand-new unlock mints section grant #2.
        gate.relock()
        #expect(admitted.authorization.refusalReason() == .authorizationRevoked)
        #expect(await gate.unlocking([.hidden], origin: .request))
        #expect(!gate.isLocked(.hidden))
        // Earlier open remains permanently bound to grant #1 and cannot revive under grant #2.
        #expect(admitted.authorization.refusalReason() == .authorizationRevoked)
    }

    @Test("Commit snapshot enforces read-time expiry before wakeUp, mid-flight assignment into locked section, and termination")
    func commitSnapshotReadTimeExpiryAssignmentAndTermination() async {
        let gate = gate(locking: [.hidden])
        RevealLockFixture.assign(["com.example.a:Hidden": .hidden, "com.example.b:Visible": .visible], in: defaults)

        // 1. Read-time deadline expiry before RevealGate.expire() runs.
        guard let secretAdmitted = await gate.admitItemPress(
            "com.example.a:Hidden",
            origin: .request,
            isConcealed: true
        ) else {
            Issue.record("Expected secret admission")
            return
        }
        #expect(secretAdmitted.authorization.isStillAuthorized)
        clock.advance(RevealGate.longestUnlock + .seconds(1))
        #expect(secretAdmitted.authorization.refusalReason() == .authorizationRevoked)

        // 2. Unprotected item moved mid-flight into an already-locked section.
        guard let visibleAdmitted = await gate.admitItemPress(
            "com.example.b:Visible",
            origin: .request,
            isConcealed: false
        ) else {
            Issue.record("Expected visible admission")
            return
        }
        #expect(visibleAdmitted.authorization.isStillAuthorized)
        RevealLockFixture.assign(["com.example.a:Hidden": .hidden, "com.example.b:Visible": .hidden], in: defaults)
        gate.syncLayoutAssignment()
        #expect(visibleAdmitted.authorization.refusalReason() == .authorizationRevoked)

        // 3. Termination stops pending presses synchronously without hiding items.
        let openGate = self.gate(locking: [])
        guard let openAdmitted = await openGate.admitItemPress(
            "com.example.open:Item",
            origin: .request,
            isConcealed: false
        ) else {
            Issue.record("Expected open admission")
            return
        }
        #expect(openAdmitted.authorization.isStillAuthorized)
        openGate.markTerminating()
        #expect(openAdmitted.authorization.refusalReason() == .terminating)
    }

    @Test("Rebrab Bar item grant survives panel close but stops on relock or Zen during close")
    func rebrabBarItemGrantSurvivesPanelCloseButStopsOnRelockDuringClose() async {
        let gate = gate(locking: [.hidden])
        RevealLockFixture.assign(["com.example.secret:Item": .hidden], in: defaults)
        #expect(await gate.unlocking([.hidden], origin: .request))

        let click1 = gate.beginPresentationClick("com.example.secret:Item", isConcealed: true)
        #expect(click1.mintedItemGrantID != nil)
        guard let auth1 = click1.authorization else {
            Issue.record("Expected authorized presentation click")
            return
        }
        // Panel hides -> normal relock ends sectionGrants only; per-item grant survives.
        gate.relock()
        #expect(auth1.isStillAuthorized)

        // Real relock during waitUntilClosed revokes the presentation click immediately.
        gate.relockAndHide()
        #expect(auth1.refusalReason() == .authorizationRevoked)

        // Starting Zen during waitUntilClosed also revokes a concealed presentation click.
        #expect(await gate.unlocking([.hidden], origin: .request))
        let click2 = gate.beginPresentationClick("com.example.secret:Item", isConcealed: true)
        guard let auth2 = click2.authorization else {
            Issue.record("Expected authorized presentation click")
            return
        }
        gate.relock()
        #expect(auth2.isStillAuthorized)
        gate.noteZenStarted()
        #expect(auth2.refusalReason() == .zenStarted)
    }

    @Test("Rebrab Bar tile whose app still has a locked section requests Touch ID instead of failing silently")
    func rebrabBarTileNeedingItsOwnGrantRequestsPromptInsteadOfFailingSilently() async {
        // Hidden and Always Hidden are both locked; Rebrab Bar unlocked Hidden, while the app
        // has a sibling in Always Hidden so opening the Hidden tile still needs its own grant.
        let gate = gate(locking: [.hidden, .alwaysHidden])
        RevealLockFixture.assign(
            ["com.multi:Hidden": .hidden, "com.multi:Always": .alwaysHidden],
            in: defaults
        )
        #expect(await gate.unlocking([.hidden], origin: .request))
        #expect(gate.needsItemGrant("com.multi:Hidden"))

        let admission = gate.beginPresentationClick("com.multi:Hidden", isConcealed: true)
        guard case .needsPrompt = admission else {
            Issue.record("Expected .needsPrompt for a tile needing its own grant, got \(admission)")
            return
        }

        // performClick proceeds to clickConcealedItem -> admitItemPress and raises Touch ID.
        let appState = AppState()
        appState.itemManager.appState = appState
        appState.menuBarManager.revealGate = gate
        appState.menuBarManager.sectionController = RecordingSectionController()
        gate.attach(appState.menuBarManager)
        let item = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.multi"), title: "Hidden", windowID: 10, instanceIndex: 0),
            windowID: 10,
            ownerPID: 6100,
            sourcePID: 6100,
            bounds: CGRect(x: 900, y: 2, width: 24, height: 24),
            title: "Hidden",
            isOnScreen: true
        )
        appState.itemManager.itemCache[.hidden] = [item]
        let quietPointer = MenuBarItemManager.SyntheticPointerHook(warp: { _ in }, hide: {}, show: {}, settle: {})
        let askedBefore = script.asked
        script.outcomes = [.cancelled]
        let promptOutcome = await MenuBarItemManager.$syntheticPointerOverride.withValue(quietPointer) {
            await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in }) {
                await MenuBarItemManager.$eventContinuationRunnerOverride.withValue({ _, _ in }) {
                    await ThawBarItemView.performClick(
                        item: item,
                        button: .left,
                        displayID: 1,
                        foldedOrigin: false,
                        itemManager: appState.itemManager,
                        admission: admission,
                        isConcealed: true,
                        waitForClose: {}
                    )
                }
            }
        }
        #expect(promptOutcome == .activationFailed)
        #expect(script.asked == askedBefore + 1, "Rebrab Bar tile needing its own grant must ask via Touch ID")

        // If a real relock fires while the panel is closing, performClick stops without prompting.
        script.outcomes = [.granted]
        let admission2 = gate.beginPresentationClick("com.multi:Hidden", isConcealed: true)
        let askedBeforeRelock = script.asked
        let relockedOutcome = await MenuBarItemManager.$syntheticPointerOverride.withValue(quietPointer) {
            await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in }) {
                await MenuBarItemManager.$eventContinuationRunnerOverride.withValue({ _, _ in }) {
                    await ThawBarItemView.performClick(
                        item: item,
                        button: .left,
                        displayID: 1,
                        foldedOrigin: false,
                        itemManager: appState.itemManager,
                        admission: admission2,
                        isConcealed: true,
                        waitForClose: { gate.relockAndHide() }
                    )
                }
            }
        }
        #expect(relockedOutcome == .activationFailed)
        #expect(script.asked == askedBeforeRelock, "real relock during panel close must stop before prompting")
    }

    @Test("Zen start invalidates every press admitted before Zen started, regardless of concealment (Simplification 3)")
    func zenStartInvalidatesPendingConcealedPress() async {
        let gate = gate(locking: [])
        guard let concealed = await gate.admitItemPress("com.example.a:One", origin: .request, isConcealed: true),
              let visible = await gate.admitItemPress("com.example.a:Two", origin: .request, isConcealed: false)
        else {
            Issue.record("Expected admissions")
            return
        }
        gate.noteZenStarted()
        #expect(concealed.authorization.refusalReason() == .zenStarted)
        #expect(visible.authorization.refusalReason() == .zenStarted)
    }

    @Test("Expiry ends only expired grants without changing securityGeneration; coalesced waiters share one deadline and never join across Zen (Simplifications 1 & 2)")
    func expiryKeepsGenerationAndCoalescedPromptSharesDeadlineAndRejectsZenJoin() async throws {
        // 1. Simplification 1 (Sol B1): item A authenticates at T=0, item B at T+2m.
        //    When A expires at T+5m01s, securityGeneration does not change and B stays valid until T+7m.
        let expDefaults = try RevealLockFixture.defaults()
        let expScript = RevealLockScript()
        let expGate = RevealLockFixture.gate(expScript, clock, expDefaults, locking: [.hidden])
        let idA = "com.example.a:ItemA"
        let idB = "com.example.b:ItemB"
        RevealLockFixture.assign([idA: .hidden, idB: .hidden], in: expDefaults)
        let keyA = SectionLayoutRecord.key(idA)
        let keyB = SectionLayoutRecord.key(idB)

        let admA = try #require(await expGate.admitItemPress(idA, origin: .request, isConcealed: true))
        clock.advance(.seconds(2 * 60))
        let admB = try #require(await expGate.admitItemPress(idB, origin: .request, isConcealed: true))
        let genBeforeExpire = expGate.securityGeneration

        clock.advance(.seconds(3 * 60 + 1)) // T+5m01s: A expired, B still has ~2m left
        expGate.expire()
        #expect(expGate.securityGeneration == genBeforeExpire, "single-grant expiry must never bump securityGeneration")
        #expect(!expGate.isOpenedItem(keyA))
        #expect(admA.authorization.refusalReason() == .authorizationRevoked)
        #expect(expGate.isOpenedItem(keyB), "independently authenticated grant B must stay valid until its own deadline")
        #expect(admB.authorization.isStillAuthorized)

        clock.advance(.seconds(2 * 60)) // T+7m01s: B expired too
        expGate.expire()
        #expect(!expGate.isOpenedItem(keyB))
        #expect(admB.authorization.refusalReason() == .authorizationRevoked)

        // 2. Simplification 2a (Sol B1, Opus S2, M1i): with a clock that ticks on EVERY uptime() call,
        //    two app waiters AND a Settings preview unlock coalesced onto ONE prompt MUST all share
        //    the single authentication-completion deadline (fails if any waiter reconstructs now + 5m).
        let coalDefaults = try RevealLockFixture.defaults()
        let coalScript = RevealLockScript()
        coalScript.holdsDialog = true
        let tickStart = ContinuousClock.now
        let tickCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        let tickingUptime: @Sendable () -> ContinuousClock.Instant = {
            let n = tickCount.withLock { value -> Int in
                value += 1
                return value
            }
            return tickStart + .seconds(n)
        }
        let tickingClocks = RevealGate.Clocks(
            uptime: { tickingUptime() },
            sleep: { _ in try? await Task.sleep(for: .seconds(3600)) },
            nonisolatedUptime: tickingUptime
        )
        let coalGate = RevealGate(
            evaluator: coalScript.evaluator,
            defaults: coalDefaults,
            clocks: tickingClocks,
            observesSystem: false,
            deputyGrants: SettingsURIDeputyGrants()
        )
        coalGate.notify = { _ in }
        coalGate.settings.setLocks(true, .hidden)
        RevealLockFixture.assign([idA: .hidden, idB: .hidden], in: coalDefaults)
        let previewScript = RevealLockScript()
        let previewGate = RevealGate(
            evaluator: previewScript.evaluator,
            defaults: coalDefaults,
            clocks: tickingClocks,
            observesSystem: false,
            deputyGrants: SettingsURIDeputyGrants()
        )
        previewGate.notify = { _ in }
        let previewID = UUID()
        previewGate.presentationOpened(previewID)
        let confirmHandler = try #require(RevealLockSettingsLink.app { coalGate }.requests[RevealLockSettingsLink.confirm])

        defer { coalScript.abort() }
        let wait1Exited = RevealLockStickySignal()
        let wait1 = Task {
            defer { wait1Exited.fire() }
            return await coalGate.admitItemPress(idA, origin: .request, isConcealed: true)
        }
        let firstPromptHeld = await waitForHeldPrompt(coalScript, count: 1, stopIf: wait1Exited)
        let wait2 = Task {
            defer { coalGate.cancelPromptWaiterSignalsForTesting() }
            return await coalGate.admitItemPress(idB, origin: .request, isConcealed: true)
        }
        let previewWait = Task {
            defer { coalGate.cancelPromptWaiterSignalsForTesting() }
            await previewGate.unlockForPresentation([.hidden], presentationID: previewID) {
                (try? await confirmHandler(Data()))
                    .flatMap { SettingsLinkPayload.decode(RevealGate.UnlockConfirmation.self, from: $0) }
                    ?? .denied
            }
        }
        // Deterministically wait for BOTH wait2 and previewWait to register on the held prompt (Sol S4, Opus N2).
        let bothJoined: Bool
        if firstPromptHeld {
            bothJoined = await waitForPromptWaiters(coalGate, count: 2)
        } else {
            bothJoined = false
        }
        if bothJoined {
            coalScript.release(.granted)
        } else {
            coalScript.abort()
        }
        let res1 = try #require(await wait1.value)
        let res2 = try #require(await wait2.value)
        await previewWait.value
        #expect(coalScript.asked == 1, "app waiters and Settings preview share one prompt")
        #expect(previewScript.asked == 0)
        let grantA = try #require(coalGate.itemGrants[keyA]?.first(where: { $0.id == res1.mintedItemGrantID }))
        let grantB = try #require(coalGate.itemGrants[keyB]?.first(where: { $0.id == res2.mintedItemGrantID }))
        let previewGrant = try #require(previewGate.presentations.grants[previewID]?[.hidden])
        #expect(grantA.deadline == grantB.deadline, "coalesced app waiters must reuse the single completion timestamp (M1i)")
        #expect(previewGrant.deadline == grantA.deadline, "coalesced Settings preview must share the exact app deadline (Sol B1)")

        // 3. Simplification 2b (Sol B2): a waiter arriving after Zen starts must NOT join a pre-Zen prompt.
        let zenJoinDefaults = try RevealLockFixture.defaults()
        let zenJoinScript = RevealLockScript()
        zenJoinScript.holdsDialog = true
        defer { zenJoinScript.abort() }
        let zenJoinGate = RevealLockFixture.gate(zenJoinScript, clock, zenJoinDefaults, locking: [.hidden])
        RevealLockFixture.assign([idA: .hidden, idB: .hidden], in: zenJoinDefaults)

        let preZenExited = RevealLockStickySignal()
        let preZenTask = Task {
            defer { preZenExited.fire() }
            return await zenJoinGate.admitItemPress(idA, origin: .request, isConcealed: true)
        }
        let preZenHeld = await waitForHeldPrompt(zenJoinScript, count: 1, stopIf: preZenExited)
        zenJoinGate.noteZenStarted()
        let postZenExited = RevealLockStickySignal()
        let postZenTask = Task {
            defer {
                postZenExited.fire()
                zenJoinGate.cancelPromptWaiterSignalsForTesting()
            }
            return await zenJoinGate.admitItemPress(idB, origin: .request, isConcealed: true)
        }
        let postZenJoined: Bool
        if preZenHeld, !postZenExited.isFired {
            postZenJoined = await waitForPromptWaiters(zenJoinGate, count: 1)
        } else {
            postZenJoined = false
        }

        // Release the pre-Zen prompt: preZenTask must fail, and postZenTask must raise its own second prompt!
        if postZenJoined {
            zenJoinScript.release(.granted)
        } else {
            zenJoinScript.abort()
        }
        #expect(await preZenTask.value == nil, "pre-Zen prompt must grant nothing after Zen started")
        let secondPromptHeld: Bool
        if postZenJoined {
            secondPromptHeld = await waitForHeldPrompt(zenJoinScript, count: 2, stopIf: postZenExited)
        } else {
            secondPromptHeld = false
        }
        #expect(secondPromptHeld, "post-Zen request must register its own second prompt instead of joining pre-Zen prompt")
        #expect(zenJoinScript.asked == 2, "post-Zen request must not join the pre-Zen prompt")
        if secondPromptHeld {
            zenJoinScript.release(.granted)
        } else {
            zenJoinScript.abort()
        }
        let postZenRes = await postZenTask.value
        #expect(postZenRes != nil, "post-Zen request succeeds on its own prompt")
    }

    // MARK: Settings preview revocation, epoch stamp, and isolated install guards (M1j-M1p)

    @Test("Settings preview refuses reply when app revocation arrives before resume (M1k)")
    func settingsPreviewRefusesReplyWhenAppRevocationArrivesBeforeResume() async throws {
        // Coordinator-only generation change (separate defaults so child state is untouched),
        // revocation message delivered BEFORE reply resumes -> refused by appRevocationCount check.
        let appDefaults = try RevealLockFixture.defaults()
        let childDefaults = try RevealLockFixture.defaults()
        let appScript = RevealLockScript()
        let childScript = RevealLockScript()
        let appGate = RevealLockFixture.gate(appScript, clock, appDefaults, locking: [.hidden])
        let childGate = RevealLockFixture.gate(childScript, clock, childDefaults, locking: [.hidden])
        let childFeature = RevealLockSettingsLink.child { childGate }
        let appFeature = RevealLockSettingsLink.app(
            gate: { appGate },
            sendRevocation: { childFeature.statuses[RevealLockSettingsLink.revoked]?(Data()) }
        )
        let confirm = try #require(appFeature.requests[RevealLockSettingsLink.confirm])
        let presentation = UUID()
        childGate.presentationOpened(presentation)

        var sawGranted = false
        await childGate.unlockForPresentation([.hidden], presentationID: presentation) {
            let raw = try? await confirm(Data())
            let confirmation = raw.flatMap { SettingsLinkPayload.decode(RevealGate.UnlockConfirmation.self, from: $0) } ?? .denied
            sawGranted = confirmation.granted
            // App-only securityGeneration relock with child's own defaults/generation/Zen UNCHANGED.
            appGate.relockAndHide(because: "coordinator screen lock")
            return confirmation
        }
        #expect(sawGranted, "coordinator must have returned a granted confirmation before relock")
        #expect(appScript.asked == 1)
        #expect(childScript.asked == 0)
        #expect(childGate.appRevocationCount == 1)
        #expect(childGate.isLocked(.hidden, for: presentation), "revocation delivered before reply resumes must refuse at install")
        #expect(childGate.presentations.grants.isEmpty)
    }

    @Test("Settings preview drops installed grant when app revocation or Zen arrives after install (M1l)")
    func settingsPreviewDropsInstalledGrantWhenAppRevocationArrivesAfterInstall() async throws {
        // Coordinator-only generation / Zen change, revocation message delivered AFTER reply installs ->
        // dropPresentationGrants immediately drops the installed preview grant!
        let appDefaults = try RevealLockFixture.defaults()
        let childDefaults = try RevealLockFixture.defaults()
        let appScript = RevealLockScript()
        let childScript = RevealLockScript()
        let appGate = RevealLockFixture.gate(appScript, clock, appDefaults, locking: [.hidden])
        let childGate = RevealLockFixture.gate(childScript, clock, childDefaults, locking: [.hidden])
        let childFeature = RevealLockSettingsLink.child { childGate }
        let appFeature = RevealLockSettingsLink.app(
            gate: { appGate },
            sendRevocation: { childFeature.statuses[RevealLockSettingsLink.revoked]?(Data()) }
        )
        let confirm = try #require(appFeature.requests[RevealLockSettingsLink.confirm])
        let presentation = UUID()
        childGate.presentationOpened(presentation)

        await childGate.unlockForPresentation([.hidden], presentationID: presentation) {
            let raw = try? await confirm(Data())
            return raw.flatMap { SettingsLinkPayload.decode(RevealGate.UnlockConfirmation.self, from: $0) } ?? .denied
        }
        #expect(appScript.asked == 1)
        #expect(!childGate.isLocked(.hidden, for: presentation), "valid confirmation installs grant before revocation arrives")
        appGate.relockAndHide(because: "coordinator sleep")
        #expect(childGate.isLocked(.hidden, for: presentation), "ordered app revocation arriving after install must drop preview grants at once")
        #expect(childGate.presentations.grants.isEmpty)

        // Also confirm coordinator Zen start drops an installed preview grant.
        await childGate.unlockForPresentation([.hidden], presentationID: presentation) {
            let raw = try? await confirm(Data())
            return raw.flatMap { SettingsLinkPayload.decode(RevealGate.UnlockConfirmation.self, from: $0) } ?? .denied
        }
        #expect(!childGate.isLocked(.hidden, for: presentation))
        appGate.noteZenStarted()
        #expect(childGate.isLocked(.hidden, for: presentation), "coordinator Zen start must drop installed preview grants over the link")
        #expect(childGate.presentations.grants.isEmpty)
        #expect(childScript.asked == 0)
    }

    @Test("Settings preview stamps reply epoch when lock advances between epoch checks and grant construction (M1m)")
    func settingsPreviewStampsReplyEpochWhenLockAdvancesBeforeGrantConstruction() async throws {
        // Advance the defaults epoch from the test clock at unlockForPresentation's final currentUptime()
        // guard, strictly AFTER both settings.epoch comparisons have passed and right BEFORE
        // grant(exactDeadline:epoch:) and its install. Independent of how many epoch reads setup performs.
        let racyDefaults = try RevealLockFixture.defaults()
        RevealGate.Settings(defaults: racyDefaults).setLocks(true, .hidden)
        #expect(RevealGate.Settings(defaults: racyDefaults).epoch == 1)

        var armEpochAdvance = false
        var epochAdvanced = false
        let baseStart = clock.start
        let baseElapsed = clock.elapsed
        let racyClocks = RevealGate.Clocks(
            uptime: {
                if armEpochAdvance {
                    armEpochAdvance = false
                    racyDefaults.set(2, forKey: RevealGate.Settings.epochKey)
                    epochAdvanced = true
                }
                return baseStart + baseElapsed
            },
            sleep: { _ in try? await Task.sleep(for: .seconds(3600)) },
            nonisolatedUptime: { baseStart + baseElapsed }
        )
        let racyScript = RevealLockScript()
        let racyGate = RevealGate(
            evaluator: racyScript.evaluator,
            defaults: racyDefaults,
            clocks: racyClocks,
            observesSystem: false,
            deputyGrants: SettingsURIDeputyGrants()
        )
        racyGate.notify = { _ in }
        let presentation = UUID()
        racyGate.presentationOpened(presentation)
        let racyDeadline = baseStart + baseElapsed + RevealGate.longestUnlock

        await racyGate.unlockForPresentation([.hidden], presentationID: presentation) {
            armEpochAdvance = true
            return RevealGate.UnlockConfirmation(granted: true, deadline: racyDeadline, lockEpoch: 1)
        }
        #expect(epochAdvanced, "test clock must have advanced epoch at the final currentUptime() guard")
        #expect(racyGate.settings.epoch == 2)
        #expect(
            racyGate.presentations.grants[presentation]?[.hidden]?.epoch == 1,
            "grant construction must stamp confirmation.lockEpoch (1) rather than re-reading defaults epoch (2)"
        )
        #expect(
            racyGate.isLocked(.hidden, for: presentation),
            "grant stamped with old epoch (1) must stay ineffective once defaults epoch advances to 2"
        )
        #expect(racyScript.asked == 0)
    }

    @Test("Settings preview refuses reply when local epoch advances across await even if reply matches new epoch (M1j_localEpoch)")
    func settingsPreviewRefusesReplyWhenLocalEpochAdvancesAcrossAwait() async throws {
        // askedEpoch == 1, local defaults moves to 2 during await, and reply carries lockEpoch == 2
        // (so confirmation.lockEpoch == settings.epoch is TRUE; ONLY settings.epoch == askedEpoch blocks).
        let localEpochDefaults = try RevealLockFixture.defaults()
        let localEpochScript = RevealLockScript()
        let localEpochGate = RevealLockFixture.gate(localEpochScript, clock, localEpochDefaults, locking: [.hidden])
        let presentation = UUID()
        localEpochGate.presentationOpened(presentation)
        let localEpochDeadline = clock.start + clock.elapsed + RevealGate.longestUnlock
        await localEpochGate.unlockForPresentation([.hidden], presentationID: presentation) {
            localEpochDefaults.set(2, forKey: RevealGate.Settings.epochKey)
            return RevealGate.UnlockConfirmation(granted: true, deadline: localEpochDeadline, lockEpoch: 2)
        }
        #expect(localEpochGate.isLocked(.hidden, for: presentation), "changed local epoch across await must refuse even if reply epoch matches new epoch")
        #expect(localEpochGate.presentations.grants.isEmpty)
        #expect(localEpochScript.asked == 0)
    }

    @Test("Settings preview refuses reply when reply epoch mismatches unchanged local epoch (M1j_replyEpoch)")
    func settingsPreviewRefusesReplyWhenReplyEpochMismatchesLocalEpoch() async throws {
        // Local defaults stays at epoch 2 throughout (settings.epoch == askedEpoch is TRUE),
        // while reply carries stale lockEpoch == 1.
        let replyEpochDefaults = try RevealLockFixture.defaults()
        let replyEpochScript = RevealLockScript()
        let replyEpochGate = RevealLockFixture.gate(replyEpochScript, clock, replyEpochDefaults, locking: [.hidden])
        replyEpochDefaults.set(2, forKey: RevealGate.Settings.epochKey)
        let presentation = UUID()
        replyEpochGate.presentationOpened(presentation)
        let replyEpochDeadline = clock.start + clock.elapsed + RevealGate.longestUnlock
        await replyEpochGate.unlockForPresentation([.hidden], presentationID: presentation) {
            RevealGate.UnlockConfirmation(granted: true, deadline: replyEpochDeadline, lockEpoch: 1)
        }
        #expect(replyEpochGate.isLocked(.hidden, for: presentation), "mismatched reply epoch must refuse even when local state never changed")
        #expect(replyEpochGate.presentations.grants.isEmpty)
        #expect(replyEpochScript.asked == 0)
    }

    @Test("Settings preview refuses expired confirmation (M1n)")
    func settingsPreviewRefusesExpiredConfirmation() async throws {
        // Retained app script confirms granted == true; ONLY currentUptime() < deadline fails.
        let expDefaults = try RevealLockFixture.defaults()
        let expAppScript = RevealLockScript()
        let expPreviewScript = RevealLockScript()
        let expAppGate = RevealLockFixture.gate(expAppScript, clock, expDefaults, locking: [.hidden])
        let expPreviewGate = RevealLockFixture.gate(expPreviewScript, clock, expDefaults, locking: [])
        let expConfirm = try #require(RevealLockSettingsLink.app { expAppGate }.requests[RevealLockSettingsLink.confirm])
        let presentation = UUID()
        expPreviewGate.presentationOpened(presentation)
        var sawExpGranted = false
        await expPreviewGate.unlockForPresentation([.hidden], presentationID: presentation) {
            let raw = try? await expConfirm(Data())
            let confirmation = raw.flatMap { SettingsLinkPayload.decode(RevealGate.UnlockConfirmation.self, from: $0) } ?? .denied
            sawExpGranted = confirmation.granted
            self.clock.advance(RevealGate.longestUnlock + .seconds(1))
            return confirmation
        }
        #expect(sawExpGranted, "app coordinator must have succeeded before expiry test advances clock")
        #expect(expAppScript.asked == 1)
        #expect(expPreviewScript.asked == 0)
        #expect(expPreviewGate.isLocked(.hidden, for: presentation), "delayed confirmation past its absolute deadline must grant nothing")
        #expect(expPreviewGate.presentations.grants.isEmpty)
    }

    @Test("Settings preview refuses reply after its presentation closed, or closed and opened again, and another's opening grants it nothing (M1o)")
    func settingsPreviewRefusesReplyAfterPresentationReplaced() async throws {
        // Retained app script confirms granted == true; ONLY the asking opening's liveness fails (06#8: no single slot).
        let closeDefaults = try RevealLockFixture.defaults()
        let closeAppScript = RevealLockScript()
        let closePreviewScript = RevealLockScript()
        let closeAppGate = RevealLockFixture.gate(closeAppScript, clock, closeDefaults, locking: [.hidden])
        let closePreviewGate = RevealLockFixture.gate(closePreviewScript, clock, closeDefaults, locking: [])
        let closeConfirm = try #require(RevealLockSettingsLink.app { closeAppGate }.requests[RevealLockSettingsLink.confirm])
        let firstPres = UUID()
        let secondPres = UUID()
        closePreviewGate.presentationOpened(firstPres)
        var sawCloseGranted = false
        await closePreviewGate.unlockForPresentation([.hidden], presentationID: firstPres) {
            let raw = try? await closeConfirm(Data())
            let confirmation = raw.flatMap { SettingsLinkPayload.decode(RevealGate.UnlockConfirmation.self, from: $0) } ?? .denied
            sawCloseGranted = confirmation.granted
            closePreviewGate.presentationOpened(secondPres)
            closePreviewGate.presentationClosed(firstPres)
            closePreviewGate.presentationOpened(firstPres)
            return confirmation
        }
        #expect(sawCloseGranted, "app coordinator must have succeeded before presentation-change test")
        #expect(closeAppScript.asked == 1)
        #expect(closePreviewScript.asked == 0)
        #expect(closePreviewGate.isLocked(.hidden, for: firstPres), "a reply for a closed-and-reopened opening must not unlock it")
        #expect(closePreviewGate.isLocked(.hidden, for: secondPres), "nor the presentation opened while it was up")
        #expect(closePreviewGate.presentations.grants.isEmpty)
    }

    @Test("Settings preview refuses reply when no presentation was opened (M1p)")
    func settingsPreviewRefusesReplyWithNoOpenPresentation() async throws {
        // No presentation ID (or one never opened), while confirmation is granted,
        // unexpired, and matches epoch/generation/Zen/revocations.
        let nilPresDefaults = try RevealLockFixture.defaults()
        let nilPresScript = RevealLockScript()
        let nilPresGate = RevealLockFixture.gate(nilPresScript, clock, nilPresDefaults, locking: [.hidden])
        let nilPresDeadline = clock.start + clock.elapsed + RevealGate.longestUnlock
        await nilPresGate.unlockForPresentation([.hidden], presentationID: nil) {
            RevealGate.UnlockConfirmation(
                granted: true,
                deadline: nilPresDeadline,
                lockEpoch: nilPresGate.settings.epoch
            )
        }
        #expect(nilPresGate.isLocked(.hidden), "confirmation with no open presentation (asked == nil) must grant nothing")
        #expect(nilPresGate.sectionGrants.isEmpty && nilPresGate.presentations.grants.isEmpty)
        // An ID that was never opened is no better than none.
        await nilPresGate.unlockForPresentation([.hidden], presentationID: UUID()) {
            RevealGate.UnlockConfirmation(granted: true, deadline: nilPresDeadline, lockEpoch: nilPresGate.settings.epoch)
        }
        #expect(nilPresGate.sectionGrants.isEmpty && nilPresGate.presentations.grants.isEmpty)
        #expect(nilPresScript.asked == 0)
    }

    @Test("InProcessPressExecutor reads labels strictly through production extractStrict and refuses on any AX label error (Blocking 5, Sol S3)")
    func pressExecutorRefusesWhenLabelReadErrors() async {
        let genericItem = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.generic"), title: "Item-0", windowID: 801, instanceIndex: 0),
            windowID: 801,
            ownerPID: 55501,
            sourcePID: 55501,
            bounds: CGRect(x: 900, y: 2, width: 28, height: 24),
            title: "Item-0",
            isOnScreen: true
        )
        let genericMatch = AXStatusItemMatch(item: genericItem, hasKnownSiblings: false, hasDuplicateSiblingTitle: false)
        let namedItem = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.named"), title: "Alpha", windowID: 802, instanceIndex: 0),
            windowID: 802,
            ownerPID: 55502,
            sourcePID: 55502,
            bounds: CGRect(x: 940, y: 2, width: 28, height: 24),
            title: "Alpha",
            isOnScreen: true
        )
        let namedMatch = AXStatusItemMatch(item: namedItem, hasKnownSiblings: false, hasDuplicateSiblingTitle: false)

        // 1. Own-app pressStatusItem: inject AXLabelReader so refusal goes through production extractStrict.
        //    child1 reads title "Alpha"; child2's kAXIdentifierAttribute fails with .cannotComplete.
        //    A lenient extractor would swallow child2's error as empty labels and uniquely press child1!
        let ownPressCalls = OSAllocatedUnfairLock(initialState: 0)
        let ownIdentifierErrors = OSAllocatedUnfairLock(initialState: 0)
        let child1 = AXElement(AXUIElementCreateApplication(55502))
        let child2 = AXElement(AXUIElementCreateApplication(55503))
        let ownHooks = InProcessPressExecutor.TestHooks(
            extrasBarChildren: { _ in
                [
                    InProcessPressBarChild(element: child1.raw, pid: 55502, labels: AXRawElementLabels(title: "Alpha"), candidates: [child1.raw]),
                    InProcessPressBarChild(element: child2.raw, pid: 55502, labels: AXRawElementLabels(title: "Alpha"), candidates: [child2.raw]),
                ]
            },
            labelReader: {
                AXLabelReader(
                    stringAttribute: { elem, attr in
                        if CFEqual(elem, child2.raw), attr == kAXIdentifierAttribute {
                            ownIdentifierErrors.withLock { $0 += 1 }
                            return .error(.cannotComplete)
                        }
                        if CFEqual(elem, child1.raw), attr == kAXTitleAttribute {
                            return .value("Alpha")
                        }
                        return .absent
                    },
                    children: { _ in .absent },
                    setMessagingTimeout: { _, _ in .success }
                )
            },
            pressElement: { _, _, _, _ in
                ownPressCalls.withLock { $0 += 1 }
                return .pressed
            }
        )
        let ownOutcome = await InProcessPressExecutor.$testHooks.withValue(ownHooks) {
            await InProcessPressExecutor.pressStatusItem(
                pid: 55502,
                match: namedMatch,
                action: kAXPressAction,
                authorization: .unconstrained()
            )
        }
        #expect(ownIdentifierErrors.withLock { $0 } == 1, "own-app press must read identifier through production extractStrict")
        #expect(ownOutcome == .refused(.identityUnverified), "AX label error on any sibling must refuse own-app press")
        #expect(ownPressCalls.withLock { $0 } == 0)

        // 2. Hosted MenuBarAgent pressHostedItem: inject AXLabelReader whose kAXIdentifierAttribute fails.
        //    A lenient extractor would return empty labels, passing verifyHostedChild for sole generic Item-0!
        let hostedPressCalls = OSAllocatedUnfairLock(initialState: 0)
        let hostedIdentifierErrors = OSAllocatedUnfairLock(initialState: 0)
        let hostedChild = AXElement(AXUIElementCreateApplication(55501))
        let hostedHooks = InProcessPressExecutor.TestHooks(
            hostedBarChildren: {
                [
                    InProcessPressBarChild(
                        element: hostedChild.raw,
                        pid: 55501,
                        labels: AXRawElementLabels(title: "Battery"),
                        candidates: [hostedChild.raw]
                    ),
                ]
            },
            labelReader: {
                AXLabelReader(
                    stringAttribute: { _, attr in
                        if attr == kAXIdentifierAttribute {
                            hostedIdentifierErrors.withLock { $0 += 1 }
                            return .error(.cannotComplete)
                        }
                        return .absent
                    },
                    children: { _ in .absent },
                    setMessagingTimeout: { _, _ in .success }
                )
            },
            pressResolved: { _, _, _, _ in
                hostedPressCalls.withLock { $0 += 1 }
                return .pressed
            }
        )
        let hostedOutcome = await InProcessPressExecutor.$testHooks.withValue(hostedHooks) {
            await InProcessPressExecutor.pressHostedItem(
                sourcePID: 55501,
                match: genericMatch,
                authorization: .unconstrained()
            )
        }
        #expect(hostedIdentifierErrors.withLock { $0 } == 1, "hosted press must read identifier through production extractStrict")
        #expect(hostedOutcome == .refused(.identityUnverified), "AX label error on hosted child must refuse generic press")
        #expect(hostedPressCalls.withLock { $0 } == 0)
    }

    @Test("confirmsUnlock grants nothing when answered after Zen starts or after a real relock")
    func confirmsUnlockReturnsFalseWhenAnsweredAfterZenStartOrRelock() async {
        // 1. Dialog answered after Zen Mode starts confirms nothing (MB-REV-016).
        let zenGate = gate(locking: [.hidden])
        script.holdsDialog = true
        defer { script.abort() }
        let zenExited = RevealLockStickySignal()
        let zenTask = Task {
            defer { zenExited.fire() }
            return await zenGate.confirmsUnlock()
        }
        let zenHeld = await waitForHeldPrompt(script, count: 1, stopIf: zenExited)
        zenGate.noteZenStarted()
        if zenHeld { script.release(.granted) } else { script.abort() }
        #expect(!(await zenTask.value))

        // 2. Dialog answered after a real relock confirms nothing.
        let relockExited = RevealLockStickySignal()
        let relockTask = Task {
            defer { relockExited.fire() }
            return await zenGate.confirmsUnlock()
        }
        let relockHeld = await waitForHeldPrompt(script, count: 2, stopIf: relockExited)
        zenGate.relockAndHide()
        if relockHeld { script.release(.granted) } else { script.abort() }
        #expect(!(await relockTask.value))

        // 3. Uninterrupted dialog still confirms unlock.
        script.holdsDialog = false
        #expect(await zenGate.confirmsUnlock())
    }

    @Test("InProcessPressExecutor routes own PID to MainActor and foreign PID off main thread")
    func inProcessExecutorRoutingAndPreRunRefusal() async {
        let ownOnMain = await InProcessPressExecutor.run(
            forPID: getpid(),
            authorization: .unconstrained(),
            work: { Thread.isMainThread },
            onRefused: { _ in false }
        )
        #expect(ownOnMain)

        let foreignOnMain = await InProcessPressExecutor.run(
            forPID: getpid() + 100_000,
            authorization: .unconstrained(),
            work: { Thread.isMainThread },
            onRefused: { _ in true }
        )
        #expect(!foreignOnMain)

        // Revoked while waiting in pressQueue (passes pre-queue check, refused at post-slot check).
        let queueGate = PressCommitGate(initial: PressCommitSnapshot())
        let queueAuth = PressAuthorization(
            gate: queueGate,
            capturedSecurityGeneration: 0,
            capturedZenStarts: 0,
            scope: .item(key: "com.example.x:Item", boundGrant: .unprotected),
            deputy: nil
        )
        let enteredBlocker = OSAllocatedUnfairLock(initialState: false)
        let releaseBlocker = DispatchSemaphore(value: 0)
        defer { releaseBlocker.signal() }
        let blockerTask = Task {
            await InProcessPressExecutor.run(
                forPID: getpid() + 100_001,
                authorization: .unconstrained(),
                work: {
                    enteredBlocker.withLock { $0 = true }
                    _ = releaseBlocker.wait(timeout: .now() + 5)
                    return true
                },
                onRefused: { _ in false }
            )
        }
        let enteredDeadline = ContinuousClock.now + .seconds(5)
        while !enteredBlocker.withLock({ $0 }), ContinuousClock.now < enteredDeadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(enteredBlocker.withLock { $0 }, "blocker must acquire pressQueue before queueing next task")

        let enqueued = OSAllocatedUnfairLock(initialState: false)
        let ran = OSAllocatedUnfairLock(initialState: false)
        // Enqueue while STILL authorized so pre-queue check passes and work waits behind blocker.
        let queuedTask = Task {
            await InProcessPressExecutor.$onEnqueuedForTesting.withValue({ enqueued.withLock { $0 = true } }) {
                await InProcessPressExecutor.run(
                    forPID: getpid() + 100_002,
                    authorization: queueAuth,
                    work: {
                        ran.withLock { $0 = true }
                        return PressDispatchOutcome.delivered(reactionObserved: false)
                    },
                    onRefused: { .refused($0) }
                )
            }
        }
        // Deterministic signal from pressQueue.async enqueue rather than wall-clock sleep.
        let enqueuedDeadline = ContinuousClock.now + .seconds(5)
        while !enqueued.withLock({ $0 }), ContinuousClock.now < enqueuedDeadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(enqueued.withLock { $0 }, "queued press must signal pressQueue.async submission")
        queueGate.update { $0.isTerminating = true }
        releaseBlocker.signal()

        let outcome = await queuedTask.value
        _ = await blockerTask.value
        #expect(outcome == .refused(.terminating))
        #expect(!ran.withLock { $0 })
    }

    // MARK: Production sink wiring for pressStatusItem, pressHostedItem, pressHostedItemByProcess, and DirectPresser (M1, M3)

    @Test("Production pressStatusItem, pressHostedItem, pressHostedItemByProcess, and DirectPresser.performAuthorizedPress honor mayCommit")
    func productionPressWrappersHonorMayCommitAtEverySink() async throws {
        let foreignPID = getpid() + 100_050
        let item = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.secret"), title: "Item", windowID: 1, instanceIndex: 0),
            windowID: 1,
            ownerPID: foreignPID,
            sourcePID: foreignPID,
            bounds: CGRect(x: 900, y: 2, width: 24, height: 24),
            title: "Item",
            isOnScreen: true
        )
        let match = AXStatusItemMatch(item: item, hasKnownSiblings: false)

        // 1. Live InProcessPressExecutor.pressStatusItem production performAt closure (:86-92).
        let statusGate = gate(locking: [.hidden])
        RevealLockFixture.assign(["com.example.secret:Item": .hidden], in: defaults)
        let statusAdmitted = try #require(await statusGate.admitItemPress("com.example.secret:Item", origin: .request, isConcealed: true))
        let statusPerformCalls = OSAllocatedUnfairLock(initialState: 0)
        let statusCommitGate = statusGate.commitGate
        let statusHooks = InProcessPressExecutor.TestHooks(
            extrasBarChildren: { _ in
                let elem = AXUIElementCreateApplication(foreignPID)
                // Revoke right after bar read, before production performAt calls commitElement.
                statusCommitGate.update { $0.securityGeneration += 1 }
                return [.init(element: elem, pid: foreignPID, labels: AXRawElementLabels(title: "Item"), candidates: [elem])]
            },
            pressElement: { _, _, _, mayCommit in
                guard mayCommit() else { return .refused }
                statusPerformCalls.withLock { $0 += 1 }
                return .pressed
            }
        )
        let statusOutcome = await InProcessPressExecutor.$testHooks.withValue(statusHooks) {
            await InProcessPressExecutor.pressStatusItem(
                pid: foreignPID,
                match: match,
                action: kAXPressAction,
                authorization: statusAdmitted.authorization
            )
        }
        #expect(statusOutcome == .refused(.authorizationRevoked))
        #expect(statusPerformCalls.withLock { $0 } == 0)

        // 2. Live InProcessPressExecutor.pressHostedItem production mayCommit (:176).
        let hostedGate = gate(locking: [.hidden])
        RevealLockFixture.assign(["com.example.secret:Item": .hidden], in: defaults)
        let hostedAdmitted = try #require(await hostedGate.admitItemPress("com.example.secret:Item", origin: .request, isConcealed: true))
        let hostedPerformCalls = OSAllocatedUnfairLock(initialState: 0)
        let hostedCommitGate = hostedGate.commitGate
        let hostedHooks = InProcessPressExecutor.TestHooks(
            hostedBarChildren: {
                let elem = AXUIElementCreateApplication(foreignPID)
                // Revoke after hosted bar lookup completes, before pressResolvedElements mayCommit runs.
                hostedCommitGate.update { $0.securityGeneration += 1 }
                return [.init(element: elem, pid: foreignPID, labels: AXRawElementLabels(title: "Item"), candidates: [elem])]
            },
            pressResolved: { _, _, _, mayCommit in
                guard mayCommit() else { return .refused }
                hostedPerformCalls.withLock { $0 += 1 }
                return .pressed
            }
        )
        let hostedOutcome = await InProcessPressExecutor.$testHooks.withValue(hostedHooks) {
            await InProcessPressExecutor.pressHostedItem(
                sourcePID: foreignPID,
                match: match,
                authorization: hostedAdmitted.authorization
            )
        }
        #expect(hostedOutcome == .refused(.authorizationRevoked))
        #expect(hostedPerformCalls.withLock { $0 } == 0)

        // 3. Live InProcessPressExecutor.pressHostedItemByProcess production mayCommit (:238-245):
        //    (a) lock turned on during hosted bar lookup; (b) process bundle stops matching before commit.
        //    Defaults of their own: steps 1 and 2 switched Hidden's lock on in `defaults`, and gate(locking: [])
        //    only turns switches on, so a process-only grant there is refused before either step runs.
        let processDefaults = try RevealLockFixture.defaults()
        let procGate = RevealLockFixture.gate(script, clock, processDefaults, locking: [])
        let procAuth = try #require(procGate.processOnlyAuthorization(bundle: "com.example.secret", deputy: nil))
        let procCommitGate = procGate.commitGate
        let procPerformCalls = OSAllocatedUnfairLock(initialState: 0)
        let procLockHooks = InProcessPressExecutor.TestHooks(
            hostedBarChildren: {
                let elem = AXUIElementCreateApplication(foreignPID)
                procCommitGate.update { $0.lockSwitches.insert(.hidden) }
                return [.init(element: elem, pid: foreignPID, labels: AXRawElementLabels(), candidates: [elem])]
            },
            pressResolved: { _, _, _, mayCommit in
                guard mayCommit() else { return .refused }
                procPerformCalls.withLock { $0 += 1 }
                return .pressed
            },
            processMatchesBundle: { _, _ in true }
        )
        let procLockOutcome = await InProcessPressExecutor.$testHooks.withValue(procLockHooks) {
            await InProcessPressExecutor.pressHostedItemByProcess(sourcePID: foreignPID, authorization: procAuth)
        }
        #expect(procLockOutcome == .refused(.authorizationRevoked))
        #expect(procPerformCalls.withLock { $0 } == 0)

        let procBundleGate = RevealLockFixture.gate(script, clock, processDefaults, locking: [])
        let procBundleAuth = try #require(procBundleGate.processOnlyAuthorization(bundle: "com.example.secret", deputy: nil))
        let bundleStillMatches = OSAllocatedUnfairLock(initialState: true)
        let procBundleHooks = InProcessPressExecutor.TestHooks(
            hostedBarChildren: {
                let elem = AXUIElementCreateApplication(foreignPID)
                // PID was reused by a different app between queue entry and commit.
                bundleStillMatches.withLock { $0 = false }
                return [.init(element: elem, pid: foreignPID, labels: AXRawElementLabels(), candidates: [elem])]
            },
            pressResolved: { _, _, _, mayCommit in
                guard mayCommit() else { return .refused }
                procPerformCalls.withLock { $0 += 1 }
                return .pressed
            },
            processMatchesBundle: { _, _ in bundleStillMatches.withLock { $0 } }
        )
        let procBundleOutcome = await InProcessPressExecutor.$testHooks.withValue(procBundleHooks) {
            await InProcessPressExecutor.pressHostedItemByProcess(sourcePID: foreignPID, authorization: procBundleAuth)
        }
        #expect(procBundleOutcome == .refused(.authorizationRevoked))
        #expect(procPerformCalls.withLock { $0 } == 0)

        // 4. Live MenuBarItemDirectPresser.performAuthorizedPress production mayCommit (:188).
        let directGate = gate(locking: [.hidden])
        RevealLockFixture.assign(["com.example.secret:Item": .hidden], in: defaults)
        let directAdmitted = try #require(await directGate.admitItemPress("com.example.secret:Item", origin: .request, isConcealed: true))
        let directCommitGate = directGate.commitGate
        let directSpyCommits = OSAllocatedUnfairLock(initialState: 0)
        let spyPresser = SpyMenuBarItemPresser { mayCommit in
            // Revoke right before the presser evaluates performAuthorizedPress's mayCommit closure.
            directCommitGate.update { $0.securityGeneration += 1 }
            guard mayCommit() else {
                return MenuBarItemPressOutcome(didOpen: false, wasRefused: true, diagnosticDescription: "refused")
            }
            directSpyCommits.withLock { $0 += 1 }
            return MenuBarItemPressOutcome(didOpen: true, diagnosticDescription: "opened")
        }
        let directHooks = MenuBarItemDirectPresser.DirectPressHooks(
            isTrusted: { true },
            pressPoint: { _, _, _ in .point(CGPoint(x: 912, y: 14)) },
            hitElement: { _ in (AXUIElementCreateApplication(foreignPID), foreignPID) },
            inspectElement: { _ in
                AXStatusItemMatch.HitTestInspection(
                    isConfirmedContainer: true,
                    containerLabels: AXRawElementLabels(title: "Item"),
                    leafLabels: nil,
                    barChildrenLabels: [AXRawElementLabels(title: "Item")],
                    containerBarIndex: 0
                )
            },
            performPress: nil
        )
        let directOutcome = await MenuBarItemPresserProvider.$testOverride.withValue(spyPresser) {
            await MenuBarItemDirectPresser.$testHooks.withValue(directHooks) {
                await MenuBarItemDirectPresser.press(
                    item: item,
                    hasKnownSiblings: false,
                    hasDuplicateSiblingTitle: false,
                    authorization: directAdmitted.authorization
                )
            }
        }
        if case .refused(.authorizationRevoked) = directOutcome {
            // Expected refusal from performAuthorizedPress's mayCommit closure.
        } else {
            Issue.record("Expected .refused(.authorizationRevoked) from performAuthorizedPress, got \(directOutcome)")
        }
        #expect(directSpyCommits.withLock { $0 } == 0)
    }
}
