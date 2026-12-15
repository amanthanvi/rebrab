//
//  ModuleHostTests+Round7Tests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import os
import Testing
@testable import Thaw
import ThawModuleKit

extension ModuleHostTests {
    // MARK: Sol B1 & Carbon 6 — Queued Spawn Guards, Pre-Dispatch Candidate/Revision & Deadline Checks

    @Test("Sol B1 & Carbon 6: queued spawn aborts on Disable, deadline expiry, or changed launchable candidate before LaunchServices")
    func queuedSpawnChecksDisableExpiryAndChangedCandidateBeforeIssuance() async throws {
        // 1. Disable between preflight completion and actual LaunchServices issuance -> ZERO spawn, no reservation!
        let disSystem = FakeSystem()
        let disURL = disSystem.addModule("widgets")
        let (disGate, releaseDis) = AsyncStream<Void>.makeStream()
        let disEntered = AsyncStream<Void>.makeStream()
        disSystem.beforeSpawnDispatchOverride = {
            disEntered.continuation.yield()
            for await _ in disGate {}
        }
        let disHost = makeHost(disSystem)
        let disTask = Task { await disHost.start(disURL, showingWindow: true) }
        for await _ in disEntered.stream { break }
        await disHost.setEnabled(false, identifier: "widgets")
        #expect(disHost.slots["widgets"]?.slot.isIdle == true, "Disable during queuedSpawn must return to idle immediately without holding a LaunchServices reservation")
        releaseDis.finish()
        await disTask.value
        #expect(disSystem.launchesBegun == 0, "Disable during queuedSpawn must abort before LaunchServices")
        #expect(disHost.modules[disURL]?.state == .stopped)

        // 2. Absolute deadline expiry between preflight completion and issuance -> ZERO spawn, .launchFailed!
        let expSystem = FakeSystem()
        let expURL = expSystem.addModule("widgets")
        let (expTimeoutGate, releaseExpTimeout) = AsyncStream<Void>.makeStream()
        expSystem.launchTimeoutGate = expTimeoutGate
        let (expGate, releaseExp) = AsyncStream<Void>.makeStream()
        let expEntered = AsyncStream<Void>.makeStream()
        expSystem.beforeSpawnDispatchOverride = {
            expEntered.continuation.yield()
            for await _ in expGate {}
        }
        let expHost = makeHost(expSystem)
        let expTask = Task { await expHost.start(expURL) }
        for await _ in expEntered.stream { break }
        expSystem.monotonicClock += .seconds(16)
        releaseExp.finish()
        await expTask.value
        releaseExpTimeout.finish()
        #expect(expSystem.launchConfigurationsPrepared == 0, "The claim must reject an expired queued spawn before launch preparation")
        #expect(expSystem.launchesBegun == 0, "Expired queuedSpawn must abort before LaunchServices")
        #expect(expHost.modules[expURL]?.state == .launchFailed)

        // 3. Changed-but-still-launchable candidate (different manifest version/name at SAME URL) during queuedSpawn!
        let chgSystem = FakeSystem()
        let chgURL = chgSystem.addModule("widgets")
        let (chgGate, releaseChg) = AsyncStream<Void>.makeStream()
        let chgEntered = AsyncStream<Void>.makeStream()
        chgSystem.beforeSpawnDispatchOverride = {
            chgEntered.continuation.yield()
            for await _ in chgGate {}
        }
        let chgHost = makeHost(chgSystem)
        let chgTask = Task { await chgHost.start(chgURL) }
        for await _ in chgEntered.stream { break }
        chgSystem.infos[chgURL]?["CFBundleName"] = "Rebrab Widgets v2"
        chgHost.refresh()
        chgSystem.beforeSpawnDispatchOverride = { [weak chgSystem] in
            #expect(chgSystem?.launchesBegun == 0, "The stale candidate must never launch")
        }
        releaseChg.finish()
        await chgTask.value
        #expect(await settingsLinkWait(timeout: .seconds(5)) { chgHost.modules[chgURL]?.state == .running(101) })
        #expect(chgSystem.preLaunchChecks == [chgURL, chgURL], "Only a freshly checked replacement may start")
        #expect(chgSystem.launchesBegun == 1)

        // 3b. Pure catalog revision change (downgrade then restore -> same URL, manifest, and .launch verdict, ONLY revision bumped)!
        let revSystem = FakeSystem()
        let revURL = revSystem.addModule("widgets")
        let (revGate, releaseRev) = AsyncStream<Void>.makeStream()
        let revEntered = AsyncStream<Void>.makeStream()
        revSystem.beforeSpawnDispatchOverride = {
            revEntered.continuation.yield()
            for await _ in revGate {}
        }
        let revHost = makeHost(revSystem)
        let revTask = Task { await revHost.start(revURL) }
        for await _ in revEntered.stream { break }
        revSystem.teams[revURL] = "EVIL"
        revHost.refresh()
        revSystem.teams[revURL] = "TEAM"
        revHost.refresh()
        revSystem.beforeSpawnDispatchOverride = { [weak revSystem] in
            #expect(revSystem?.launchesBegun == 0, "The stale candidate must never launch")
        }
        releaseRev.finish()
        await revTask.value
        #expect(await settingsLinkWait(timeout: .seconds(5)) { revHost.modules[revURL]?.state == .running(101) })
        #expect(revSystem.preLaunchChecks == [revURL, revURL], "Only a freshly checked replacement may start")
        #expect(revSystem.launchesBegun == 1)

        // 4. Carbon 6 #1: Concurrent `installed` downgrade to untrusted during verifyBundleOverride (ahead of preflightCompleted).
        let downSystem = FakeSystem()
        let downURL = downSystem.addModule("widgets")
        let downHost = makeHost(downSystem)
        let originalManifest = try #require(downHost.modules[downURL]?.manifest)
        downSystem.verifyBundleOverride = { url in
            await MainActor.run {
                downSystem.teams[url] = "EVIL"
                downHost.refresh()
            }
            return ModuleHost.PreLaunchBundleCheck(manifest: originalManifest, verdict: .launch, teamID: "TEAM", canonicalURL: url)
        }
        await downHost.start(downURL)
        #expect(downSystem.launchesBegun == 0, "Downgraded catalog entry during preflight must block launch")
        #expect(downHost.modules[downURL]?.state == .refused(.untrusted))

        // 4b. Isolated `currentBundle.verdict == .launch` guard with unchanged catalog revision!
        let verdictSystem = FakeSystem()
        let verdictURL = verdictSystem.addModule("widgets")
        var verdictEnteredQueuedSpawn = false
        verdictSystem.beforeSpawnDispatchOverride = { verdictEnteredQueuedSpawn = true }
        let verdictHost = makeHost(verdictSystem)
        let vManifest = try #require(verdictHost.modules[verdictURL]?.manifest)
        verdictSystem.verifyBundleOverride = { url in
            await MainActor.run {
                verdictHost.installed["widgets"]?.verdict = .untrusted
            }
            return ModuleHost.PreLaunchBundleCheck(manifest: vManifest, verdict: .launch, teamID: "TEAM", canonicalURL: url)
        }
        await verdictHost.start(verdictURL)
        #expect(!verdictEnteredQueuedSpawn, "verdict != .launch in installed catalog must fail at preflightCompleted without queuing a spawn")
        #expect(verdictSystem.launchesBegun == 0, "verdict != .launch in installed catalog must block launch independently of revision")
        #expect(verdictHost.modules[verdictURL]?.state == .refused(.untrusted))

        // 5. Carbon 6 #2: `preflightCompleted` arrives past `callerDeadline` ahead of `callerTimerTask`!
        let latePreSystem = FakeSystem()
        let latePreURL = latePreSystem.addModule("widgets")
        var latePreEnteredQueuedSpawn = false
        latePreSystem.beforeSpawnDispatchOverride = { latePreEnteredQueuedSpawn = true }
        let (lpGate, releaseLP) = AsyncStream<Void>.makeStream()
        latePreSystem.launchTimeoutGate = lpGate
        let latePreHost = makeHost(latePreSystem)
        let lpManifest = try #require(latePreHost.modules[latePreURL]?.manifest)
        latePreSystem.verifyBundleOverride = { url in
            await MainActor.run { latePreSystem.monotonicClock += .seconds(16) }
            return ModuleHost.PreLaunchBundleCheck(manifest: lpManifest, verdict: .launch, teamID: "TEAM", canonicalURL: url)
        }
        await latePreHost.start(latePreURL)
        releaseLP.finish()
        #expect(!latePreEnteredQueuedSpawn, "preflightCompleted past callerDeadline must fail immediately without queuing a spawn")
        #expect(latePreSystem.launchesBegun == 0, "preflightCompleted winning MainActor past callerDeadline must not spawn")
        #expect(latePreHost.modules[latePreURL]?.state == .launchFailed)

        // 6. Carbon 6 #3: `launchReturned` arrives past `callerDeadline` ahead of `callerTimerTask`!
        let lateSpawnSystem = FakeSystem()
        let lateSpawnURL = lateSpawnSystem.addModule("widgets")
        let (lsTimeoutGate, releaseLSTimeout) = AsyncStream<Void>.makeStream()
        lateSpawnSystem.launchTimeoutGate = lsTimeoutGate
        let (lsLaunchGate, releaseLSLaunch) = AsyncStream<Void>.makeStream()
        lateSpawnSystem.launchGate = lsLaunchGate
        let lateSpawnHost = makeHost(lateSpawnSystem)
        let lsTask = Task { await lateSpawnHost.start(lateSpawnURL) }
        while lateSpawnSystem.launchesBegun == 0 { await Task.yield() }
        lateSpawnSystem.monotonicClock += .seconds(16)
        releaseLSLaunch.finish()
        await lsTask.value
        releaseLSTimeout.finish()
        #expect(lateSpawnSystem.postLaunchChecks.isEmpty, "launchReturned past callerDeadline must stop without entering .verifying")
        #expect(lateSpawnSystem.terminated == [101], "launchReturned past callerDeadline must stop the late owned process")
    }

    // MARK: Sol B2 & Carbon 6 #4 — Single Absolute 15 s Budget Per Open

    @Test("Sol B2 & Carbon 6 #4: merged Open and direct-Open exit follow-up share one absolute 15 s budget; independent waiter expiry")
    func openCarriesSingleAbsoluteFifteenSecondBudgetAcrossMergedAndDirectExit() async throws {
        // 1. Merged Open at t = 0 while background launch verifies at t = 14.9 s -> reopen schedules ~0.1 s (NOT 15 s)!
        let mSystem = FakeSystem()
        let mURL = mSystem.addModule("widgets")
        let mTimeoutGate = TestGate()
        mSystem.launchTimeoutTestGate = mTimeoutGate
        let mVerifyGate = TestGate()
        let mVerifyStarted = TestGate()
        mSystem.verifyProcessOverride = { _, _, _, _ in
            await MainActor.run { mVerifyStarted.open() }
            await mVerifyGate.wait()
            return .verified
        }
        let mHost = makeHost(mSystem)
        let bgTask = Task { await mHost.start(mURL) }
        await mVerifyStarted.wait()
        for _ in 0 ..< 100 where mSystem.launchTimeoutWaits.isEmpty { await Task.yield() }

        // Foreground Open merges at t = 0.0 s (absolute deadline = 15.0 s).
        let mergedOpenTask = Task { await mHost.openWindow(of: .widgets) }
        while mHost.slots["widgets"]?.slot.activeInstance != nil {
            if case let .launching(attempt) = mHost.slots["widgets"]?.slot, attempt.foreground != nil { break }
            await Task.yield()
        }

        // Launch verification finishes at t = 14.9 s, while reopen preflight stays pending!
        let reopenPreflightGate = TestGate()
        mSystem.verifyBundleOverride = { url in
            await reopenPreflightGate.wait()
            let manifest = await MainActor.run { mSystem.infos[url].flatMap(ModuleManifest.init(infoDictionary:)) }
            return ModuleHost.PreLaunchBundleCheck(manifest: manifest, verdict: .launch, teamID: "TEAM", canonicalURL: url)
        }
        let reopenStartClock = mSystem.monotonicClock
        mSystem.monotonicClock += .seconds(14.9)
        mVerifyGate.open()
        await bgTask.value
        for _ in 0 ..< 100 where mSystem.launchTimeoutWaits.count < 2 {
            await Task.yield()
        }
        if case let .running(runningState) = mHost.slots["widgets"]?.slot,
           let pendingReopen = runningState.pendingReopen
        {
            #expect(pendingReopen.deadline <= reopenStartClock + .seconds(15.05), "PendingReopen deadline must stay anchored at the caller's original 15 s deadline")
        } else {
            Issue.record("Expected pendingReopen to be active after merged Open at 14.9 s")
        }
        let reopenWait = try #require(mSystem.launchTimeoutWaits.last)
        #expect(reopenWait > 0 && reopenWait < 0.25, "Merged Open at 14.9 s must schedule ~0.1 s remaining budget, not a fresh 15 s (got \(reopenWait))")

        // Release timeout gate -> Open settles at 15.0 s without waiting another 15 s!
        mTimeoutGate.open()
        await runWithinBound(label: "merged Open expires on original 15 s budget") {
            await mergedOpenTask.value
        }
        #expect(mHost.modules[mURL]?.notice == .reopenUnavailable)
        reopenPreflightGate.open()

        // 1b. Independent per-waiter expiry when two Open callers arrive at t = 0 s and t = 5 s on a pending reopen!
        let indSystem = FakeSystem()
        let indURL = indSystem.addModule("widgets")
        let indHost = makeHost(indSystem)
        await indHost.start(indURL)
        indSystem.launchTimeoutWaits = []
        let indPreflightGate = TestGate()
        let indManifest = try #require(indHost.modules[indURL]?.manifest)
        indSystem.verifyBundleOverride = { url in
            await indPreflightGate.wait()
            return ModuleHost.PreLaunchBundleCheck(manifest: indManifest, verdict: .launch, teamID: "TEAM", canonicalURL: url)
        }
        let indTimerGate = TestGate()
        indSystem.launchTimeoutTestGate = indTimerGate
        var w1Done = false
        var w2Done = false
        let open1 = Task {
            await indHost.openWindow(of: .widgets)
            w1Done = true
        }
        for _ in 0 ..< 50 where indSystem.launchTimeoutWaits.isEmpty { await Task.yield() }
        indSystem.monotonicClock += .seconds(5)
        let open2 = Task {
            await indHost.openWindow(of: .widgets)
            w2Done = true
        }
        for _ in 0 ..< 50 where indSystem.launchTimeoutWaits.count < 2 { await Task.yield() }
        // Release timer gate: clock advances +10 s to t = 15 s; Waiter 1 (deadline 15 s) settles while Waiter 2 (deadline 20 s) stays alive!
        let indTimerGate2 = TestGate()
        indSystem.launchTimeoutTestGate = indTimerGate2
        indTimerGate.open()
        for _ in 0 ..< 100 where !w1Done { await Task.yield() }
        #expect(w1Done, "Earlier Open caller (deadline 15 s) must expire independently at 15 s")
        #expect(!w2Done, "Later Open caller (deadline 20 s) must remain waiting within its own 15 s budget")
        indPreflightGate.open()
        await open1.value
        await open2.value
        indTimerGate2.open()
        #expect(w2Done)
        #expect(indSystem.reopenEventsSent == [101], "Pending reopen still dispatches for remaining non-expired Waiter 2")

        // 2. Direct Open hitting `.exited` at t = 10.0 s passes remaining ~5.0 s budget to follow-up launch (NOT 15.0 s)!
        let dSystem = FakeSystem()
        let dURL = dSystem.addModule("widgets")
        let dHost = makeHost(dSystem)
        await dHost.start(dURL)
        #expect(dHost.modules[dURL]?.state == .running(101))
        dSystem.launchTimeoutWaits = []
        let dTimeoutGate = TestGate()
        dSystem.launchTimeoutTestGate = dTimeoutGate
        let dVerifyGate1 = TestGate()
        let dLaunchGate = TestGate()
        let dManifest = try #require(dHost.modules[dURL]?.manifest)
        let verifyCount = OSAllocatedUnfairLock(initialState: 0)
        dSystem.verifyBundleOverride = { url in
            let attempt = verifyCount.withLock { count -> Int in
                count += 1
                return count
            }
            if attempt == 1 {
                await dVerifyGate1.wait()
                // Process dies during the 10 s reopen preflight -> pre-send liveness sees `.exited` before `'rapp'`.
                await MainActor.run {
                    dSystem.monotonicClock += .seconds(10)
                    dSystem.instances.removeValue(forKey: 101)
                }
            }
            return ModuleHost.PreLaunchBundleCheck(manifest: dManifest, verdict: .launch, teamID: "TEAM", canonicalURL: url)
        }
        let dOpenTask = Task { await dHost.openWindow(of: .widgets) }
        for _ in 0 ..< 100 where dSystem.launchTimeoutWaits.isEmpty { await Task.yield() }
        dSystem.launchTestGate = dLaunchGate
        dVerifyGate1.open()
        await waitForLifecycle { dSystem.launchTimeoutWaits.count >= 2 }
        let followUpWait = try #require(dSystem.launchTimeoutWaits.last)
        dLaunchGate.open()
        await dOpenTask.value
        await waitForLifecycle { dSystem.reopenEventsSent == [102] }
        dTimeoutGate.open()
        #expect(followUpWait > 4.5 && followUpWait < 5.5, "Follow-up launch after direct-Open exit at 10 s must schedule ~5 s remaining (got \(followUpWait))")
        #expect(dSystem.reopenEventsSent == [102])

        // 2b. Waiterless direct-exit fallback also carries remaining ~5 s deadline when `activeWaiters` is empty (R8-B2b)!
        let dwSystem = FakeSystem()
        let dwURL = dwSystem.addModule("widgets")
        let dwHost = makeHost(dwSystem)
        await dwHost.start(dwURL)
        dwSystem.launchTimeoutWaits = []
        let dwTimeoutGate = TestGate()
        dwSystem.launchTimeoutTestGate = dwTimeoutGate
        let dwVerifyGate = TestGate()
        let dwLaunchGate = TestGate()
        let dwManifest = try #require(dwHost.modules[dwURL]?.manifest)
        let dwCalls = OSAllocatedUnfairLock(initialState: 0)
        dwSystem.verifyBundleOverride = { url in
            let attempt = dwCalls.withLock { count -> Int in
                count += 1
                return count
            }
            if attempt == 1 {
                await dwVerifyGate.wait()
                await MainActor.run {
                    dwSystem.monotonicClock += .seconds(10)
                    dwSystem.instances.removeValue(forKey: 101)
                }
            }
            return ModuleHost.PreLaunchBundleCheck(manifest: dwManifest, verdict: .launch, teamID: "TEAM", canonicalURL: url)
        }
        dwHost.beginGuardedReopen(
            identifier: "widgets",
            request: .init(deadline: dwSystem.monotonicClock + .seconds(15)),
            waiters: []
        )
        for _ in 0 ..< 100 where dwSystem.launchTimeoutWaits.isEmpty { await Task.yield() }
        dwSystem.launchTestGate = dwLaunchGate
        dwVerifyGate.open()
        await waitForLifecycle { dwSystem.launchTimeoutWaits.count >= 2 }
        let dwFollowUpWait = try #require(dwSystem.launchTimeoutWaits.last)
        #expect(dwFollowUpWait > 4.5 && dwFollowUpWait < 5.5, "Waiterless direct-exit follow-up at 10 s must keep ~5 s deadline (got \(dwFollowUpWait))")
        dwLaunchGate.open()
        await waitForLifecycle { dwSystem.reopenEventsSent == [102] }
        dwTimeoutGate.open()
        #expect(dwSystem.reopenEventsSent == [102])

        // 3. Carbon 6 #4: `reopenPreflightCompleted` wins MainActor past `pending.deadline` ahead of `timerTask`!
        let lrSystem = FakeSystem()
        let lrURL = lrSystem.addModule("widgets")
        let lrHost = makeHost(lrSystem)
        await lrHost.start(lrURL)
        lrSystem.launchTimeoutWaits = []
        let lrGate = TestGate()
        lrSystem.launchTimeoutTestGate = lrGate
        let lrVerifyGate = TestGate()
        let lrManifest = try #require(lrHost.modules[lrURL]?.manifest)
        lrSystem.verifyBundleOverride = { url in
            await lrVerifyGate.wait()
            await MainActor.run { lrSystem.monotonicClock += .seconds(16) }
            return ModuleHost.PreLaunchBundleCheck(manifest: lrManifest, verdict: .launch, teamID: "TEAM", canonicalURL: url)
        }
        let lrOpenTask = Task { await lrHost.openWindow(of: .widgets) }
        for _ in 0 ..< 100 where lrSystem.launchTimeoutWaits.isEmpty { await Task.yield() }
        lrVerifyGate.open()
        await lrOpenTask.value
        lrGate.open()
        #expect(lrSystem.reopenEventsSent.isEmpty, "reopenPreflightCompleted past pending.deadline must NOT dispatch 'rapp'")
        #expect(lrHost.modules[lrURL]?.notice == .reopenUnavailable)
    }

    // MARK: Sol B3 & Carbon 1 — Retry Stop Own 5 s Grace Clock, Late Acceptance & Timer Slippage

    @Test("Sol B3 & Carbon 1: Retry Stop escalates 5 s after late accepted polite quit, survives timer slippage, and bounds post-force settle")
    func retryStopEscalatesAfterLatePoliteQuitAcceptanceAndSurvivesTimerSlippage() async throws {
        // 1. Unknown liveness at t0, recovers to .alive on Tick 1 (0.10 s) with production schedule [0.1, 0.25, 0.5, 1.0, 2.0]!
        let lateSystem = FakeSystem()
        let lateURL = lateSystem.addModule("triggers")
        lateSystem.instantStopRetries = true
        lateSystem.stopRetryDelays = [0.1, 0.25, 0.5, 1.0, 2.0]
        lateSystem.retryForceGraceSeconds = 5.0
        lateSystem.retryPostForceSettleSeconds = 1.0
        let lateHost = makeHost(lateSystem)
        await lateHost.start(lateURL)
        let lateID = try #require(lateHost.runningInstance(for: "triggers")?.identity)

        lateSystem.livenessOverrideByPID[101] = .unknown
        await lateHost.setEnabled(false, identifier: "triggers")
        for _ in 0 ..< 400 where lateHost.modules[lateURL]?.state != .stopUnresolved(lateID) {
            await Task.yield()
        }
        #expect(lateHost.modules[lateURL]?.state == .stopUnresolved(lateID))

        // Retry Stop starts while .unknown at t0; flips to .alive right on Tick 1!
        var retryTickCount = 0
        var acceptedTime: ContinuousClock.Instant?
        var forceTime: ContinuousClock.Instant?
        lateSystem.onStopRetryWait = { _ in
            retryTickCount += 1
            if retryTickCount == 1 {
                lateSystem.livenessOverrideByPID[101] = .alive
            }
            if acceptedTime == nil, !lateSystem.terminated.isEmpty {
                acceptedTime = lateSystem.monotonicClock
            }
            if forceTime == nil, !lateSystem.forceTerminated.isEmpty {
                forceTime = lateSystem.monotonicClock
            }
        }
        await lateHost.retryUnresolvedStop(identifier: "triggers", identity: lateID)
        for _ in 0 ..< 800 {
            if !lateSystem.forceTerminated.isEmpty,
               case .stopUnresolved = lateHost.slots["triggers"]?.slot
            { break }
            await Task.yield()
        }
        #expect(lateSystem.terminated == [101], "Late-recovered Retry Stop must accept polite quit on Tick 1")
        #expect(lateSystem.forceTerminated == [101], "Late-accepted polite quit must escalate 5 s after acceptance, not expire at t0 + 5.15 s")
        if let acceptedTime, let forceTime {
            #expect(forceTime - acceptedTime >= .seconds(5), "Escalation must respect full 5 s grace from late acceptance")
        }
        #expect(lateHost.modules[lateURL]?.state == .stopUnresolved(lateID), "Post-force window must still settle bounded into .stopUnresolved if target doesn't exit")
        let settledToUnresolvedSlot: Bool = if case .stopUnresolved = lateHost.slots["triggers"]?.slot { true } else { false }
        #expect(settledToUnresolvedSlot, "Post-force window must settle the slot itself out of .stopping back to .stopUnresolved")

        // 2. Refused polite quit at t0 & Tick 1, accepted on Tick 2 (0.35 s)!
        let refSystem = FakeSystem()
        let refURL = refSystem.addModule("triggers")
        refSystem.instantStopRetries = true
        refSystem.stopRetryDelays = [0.1, 0.25, 0.5, 1.0, 2.0]
        refSystem.retryForceGraceSeconds = 5.0
        refSystem.retryPostForceSettleSeconds = 0.5
        let refHost = makeHost(refSystem)
        await refHost.start(refURL)
        let refID = try #require(refHost.runningInstance(for: "triggers")?.identity)

        refSystem.failTerminatePIDs.insert(101)
        await refHost.setEnabled(false, identifier: "triggers")
        for _ in 0 ..< 400 where refHost.modules[refURL]?.state != .stopUnresolved(refID) {
            await Task.yield()
        }
        var refTicks = 0
        refSystem.onStopRetryWait = { _ in
            refTicks += 1
            if refTicks == 2 { refSystem.failTerminatePIDs.remove(101) }
        }
        await refHost.retryUnresolvedStop(identifier: "triggers", identity: refID)
        for _ in 0 ..< 800 where refSystem.forceTerminated.isEmpty {
            await Task.yield()
        }
        #expect(refSystem.terminated == [101])
        #expect(refSystem.forceTerminated == [101], "Polite quit accepted on Tick 2 (0.35 s) must still escalate after 5 s grace")

        // 3. Accepted at t0 with 50 ms timer overshoot per sleep (Carbon 1 scenario #2)!
        let slipSystem = FakeSystem()
        let slipURL = slipSystem.addModule("widgets")
        slipSystem.instantStopRetries = true
        slipSystem.stopRetryDelays = [0.1, 0.25, 0.5, 1.0, 2.0]
        slipSystem.stopRetryOvershootSeconds = 0.05
        slipSystem.retryForceGraceSeconds = 5.0
        let slipHost = makeHost(slipSystem)
        await slipHost.start(slipURL)
        let slipID = try #require(slipHost.runningInstance(for: "widgets")?.identity)

        slipSystem.livenessOverrideByPID[101] = .unknown
        await slipHost.setEnabled(false, identifier: "widgets")
        for _ in 0 ..< 400 where slipHost.modules[slipURL]?.state != .stopUnresolved(slipID) {
            await Task.yield()
        }
        slipSystem.livenessOverrideByPID[101] = .alive
        await slipHost.retryUnresolvedStop(identifier: "widgets", identity: slipID)
        for _ in 0 ..< 800 where slipSystem.forceTerminated.isEmpty {
            await Task.yield()
        }
        #expect(slipSystem.forceTerminated == [101], "50 ms timer slippage per sleep must NOT preempt force escalation")

        // 4. Liveness turns `.unknown` during the 5 s grace -> force decision MUST re-check liveness and NOT escalate!
        let unkSystem = FakeSystem()
        let unkURL = unkSystem.addModule("widgets")
        unkSystem.instantStopRetries = true
        unkSystem.stopRetryDelays = [0.1, 0.25, 0.5, 1.0, 2.0]
        unkSystem.retryForceGraceSeconds = 5.0
        unkSystem.retryPostForceSettleSeconds = 0.25
        let unkHost = makeHost(unkSystem)
        await unkHost.start(unkURL)
        let unkID = try #require(unkHost.runningInstance(for: "widgets")?.identity)
        unkSystem.livenessOverrideByPID[101] = .unknown
        await unkHost.setEnabled(false, identifier: "widgets")
        for _ in 0 ..< 400 where unkHost.modules[unkURL]?.state != .stopUnresolved(unkID) {
            await Task.yield()
        }
        unkSystem.livenessOverrideByPID[101] = .alive
        var unkTicks = 0
        unkSystem.onStopRetryWait = { _ in
            unkTicks += 1
            if unkTicks == 2 { unkSystem.livenessOverrideByPID[101] = .unknown }
        }
        await unkHost.retryUnresolvedStop(identifier: "widgets", identity: unkID)
        for _ in 0 ..< 800 {
            if case .stopUnresolved = unkHost.slots["widgets"]?.slot { break }
            await Task.yield()
        }
        #expect(unkSystem.terminated == [101])
        #expect(unkSystem.forceTerminated.isEmpty, "Retry Stop force decision must re-check liveness == .alive and skip escalation when .unknown")
    }

    // MARK: Sol B4, Carbon 4 & 5 — Replacement During Removal Stop + In-Place Role Change Refresh

    @Test("Sol B4 & Carbon 4: replacement discovered in a second refresh during removal/unresolved stop starts on exact exit")
    func replacementFoundDuringRemovalStopStartsOnExactExit() async throws {
        let system = FakeSystem()
        let v1 = system.addModule("triggers")
        system.instantStopRetries = true
        system.stopRetryDelays = [0.001, 0.001]
        let host = makeHost(system)
        await host.start(v1)
        let id101 = try #require(host.runningInstance(for: "triggers")?.identity)

        // Refresh #1: remove v1 with NO replacement installed -> enters .stopping(.bundleRemoved) -> .stopUnresolved!
        system.livenessOverrideByPID[101] = .unknown
        system.bundles = []
        host.refresh()
        for _ in 0 ..< 200 where host.modules[v1]?.state != .stopUnresolved(id101) {
            await Task.yield()
        }
        #expect(host.modules[v1]?.state == .stopUnresolved(id101))
        #expect(host.modules[v1]?.diskBundleChanged == true)

        // Refresh #2: valid replacement v2 arrives while id101 is STILL unresolved -> must wait for exact exit!
        let v2 = URL(filePath: "/Modules/triggers-v2.app")
        system.bundles = [v2]
        system.infos[v2] = system.infos[v1]
        system.teams[v2] = "TEAM"
        host.refresh()
        #expect(system.launched == [v1], "v2 must NOT launch while predecessor id101 is still unresolved")

        // Exact exit of id101 automatically starts v2!
        system.livenessOverrideByPID.removeValue(forKey: 101)
        system.exit(101)
        for _ in 0 ..< 200 where host.modules[v2]?.state != .running(102) {
            await Task.yield()
        }
        #expect(system.launched == [v1, v2], "Replacement v2 discovered during .bundleRemoved stop must launch on exact exit")
        #expect(host.modules[v2]?.state == .running(102))

        // Explicit Disable during .bundleRemoved stop still suppresses handover even if a replacement arrives!
        let dSystem = FakeSystem()
        let d1 = dSystem.addModule("widgets")
        dSystem.instantStopRetries = true
        dSystem.stopRetryDelays = [0.001, 0.001]
        let dHost = makeHost(dSystem)
        await dHost.start(d1)
        dSystem.livenessOverrideByPID[101] = .unknown
        dSystem.bundles = []
        dHost.refresh()
        await dHost.setEnabled(false, identifier: "widgets")
        let d2 = URL(filePath: "/Modules/widgets-v2.app")
        dSystem.bundles = [d2]
        dSystem.infos[d2] = dSystem.infos[d1]
        dSystem.teams[d2] = "TEAM"
        dHost.refresh()
        dSystem.livenessOverrideByPID.removeValue(forKey: 101)
        dSystem.exit(101)
        try? await Task.sleep(for: .milliseconds(25))
        #expect(dSystem.launched == [d1], "Explicit Disable must suppress replacement handover")
    }

    // MARK: Sol S1, S2 & B6 — Failed 'rapp' Post-Send Sampling, Dual Disk-Change Rendering & Timed-Out Scripts Readiness

    @Test("Sol S1, S2 & B6: failed 'rapp' send samples post-send identity; disk change renders alongside action notices; timed-out Scripts leaves isListening false")
    func failedRappPostSendIdentityDualNoticeRenderingAndTimedOutScriptsReadiness() async throws {
        // 1. Sol S1: attempted `'rapp'` send returning false STILL samples post-send identity and returns .postSendMismatch first!
        let url = URL(filePath: "/Modules/widgets.app")
        var currentLiveness: ModuleHost.ProcessLiveness = .alive
        var livenessReads = 0
        let sendErrorMismatchProc = ModuleHost.LaunchedProcess(
            pid: 801,
            bundleIdentifier: "com.thaw.module.widgets",
            bundleURL: url,
            ownerURL: url,
            ownerIdentifier: "widgets",
            startTime: 8_010_000,
            ownership: .positivelyAttributed,
            application: UInt64(801),
            lookup: { 801 },
            matches: { $0 == $1 },
            terminate: { _ in false },
            reopen: { _ in
                currentLiveness = .exited
                return false
            },
            liveness: {
                livenessReads += 1
                return currentLiveness
            }
        )
        #expect(sendErrorMismatchProc.requestReopen() == .postSendMismatch, "Failed 'rapp' send with post-send liveness mismatch must return .postSendMismatch before .refused")
        #expect(livenessReads == 2, "Must sample liveness immediately before AND after failed 'rapp' send")

        // When send fails and post-send liveness stays .alive, returns .refused (still sampled twice!).
        var aliveReads = 0
        let sendErrorAliveProc = ModuleHost.LaunchedProcess(
            pid: 802,
            bundleIdentifier: "com.thaw.module.widgets",
            bundleURL: url,
            ownerURL: url,
            ownerIdentifier: "widgets",
            startTime: 8_020_000,
            ownership: .positivelyAttributed,
            application: UInt64(802),
            lookup: { 802 },
            matches: { $0 == $1 },
            terminate: { _ in false },
            reopen: { _ in false },
            liveness: {
                aliveReads += 1
                return .alive
            }
        )
        #expect(sendErrorAliveProc.requestReopen() == .refused)
        #expect(aliveReads == 2)

        // 2. Sol S2: Frozen running row with BOTH diskBundleChanged == true AND failed Open renders BOTH texts in card & row!
        let note = ModulesSettingsPane.diskBundleChangedText
        let cardSummary = ModulesSettingsPane.summary(
            for: "triggers",
            state: .running(101),
            notice: .reopenUnavailable,
            diskBundleChanged: true
        )
        #expect(cardSummary.contains(note), "Card summary must retain disk-change note alongside .reopenUnavailable")
        #expect(cardSummary.contains(ModulesSettingsPane.noticeText(for: .reopenUnavailable)!))

        let rowDetail = try #require(
            ModulesSettingsPane.rowDetailText(notice: .reopenUnavailable, diskBundleChanged: true)
        )
        #expect(rowDetail.contains(note), "Row detail must retain disk-change note alongside .reopenUnavailable")
        #expect(rowDetail.contains(ModulesSettingsPane.noticeText(for: .reopenUnavailable)!))

        let failedSummary = ModulesSettingsPane.summary(
            for: "triggers",
            state: .launchFailed,
            notice: nil,
            diskBundleChanged: true
        )
        #expect(failedSummary.contains(note), "Launch-failed card summary must also retain disk-change note")

        // 3. Sol B6 / Carbon 3: timed-out Scripts verification leaves scriptsRunning false and isListening false!
        let sSystem = FakeSystem()
        let sURL = sSystem.addModule("automation")
        sSystem.savedEnabled = ["automation"]
        let (sTimeoutGate, releaseSTimeout) = AsyncStream<Void>.makeStream()
        sSystem.launchTimeoutGate = sTimeoutGate
        let (sVerifyGate, releaseSVerify) = AsyncStream<Void>.makeStream()
        let sVerifyEntered = AsyncStream<Void>.makeStream()
        sSystem.verifyProcessOverride = { _, _, _, _ in
            sVerifyEntered.continuation.yield()
            for await _ in sVerifyGate {}
            return .verified
        }
        var backlog = ProfileSwitchBacklog()
        var env = sSystem.environment()
        env.setScriptsEnabled = { backlog.setEnabled($0) }
        env.setScriptsRunning = { backlog.setModuleRunning($0) }
        let sHost = ModuleHost(environment: env)
        sHost.remote = { nil }
        sHost.refresh()
        let sTask = Task { await sHost.start(sURL) }
        for await _ in sVerifyEntered.stream { break }
        // Early listening notification arrives during .verifying, then verification times out!
        #expect(backlog.moduleListening(at: .now).isEmpty)
        #expect(!backlog.isListening)
        releaseSTimeout.finish()
        await sTask.value
        releaseSVerify.finish()
        #expect(!backlog.isListening, "Timed-out Scripts verification must leave isListening == false")
        #expect(!backlog.isModuleRunning, "Unverified timed-out Scripts must never be marked running")

        // 3b. Verified Scripts entering `.running` marks it running, so its authenticated `ready` drains.
        // (#423: readiness arrives over the socket only after authentication waits for the launch, so no query.)
        let okSystem = FakeSystem()
        let okURL = okSystem.addModule("automation")
        okSystem.savedEnabled = ["automation"]
        var okBacklog = ProfileSwitchBacklog()
        var okEnv = okSystem.environment()
        okEnv.setScriptsEnabled = { okBacklog.setEnabled($0) }
        okEnv.setScriptsRunning = { okBacklog.setModuleRunning($0) }
        let okHost = ModuleHost(environment: okEnv)
        okHost.remote = { nil }
        okHost.refresh()
        await okHost.start(okURL)
        #expect(okHost.modules[okURL]?.state == .running(101))
        #expect(okBacklog.isModuleRunning, "Entering verified .running must mark Scripts running")
    }
}
