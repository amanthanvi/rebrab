//
//  ModuleHostTests+Round8Tests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import os
import Testing
@testable import Thaw
import ThawModuleKit

extension ModuleHostTests {
    @Test("Round 8 Item 1: stale preflight writes no verdict, preserves newer catalog verdict, and catalog revision bumps on manifest/verdict/URL change")
    func stalePreflightWritesNoVerdictAndCatalogRevisionBumpsOnEachChange() async throws {
        // 1b. Non-enabled direct start with same-URL trusted revision bump during `.preflighting`:
        //     ends as stale `.stopped`, preserves `.launch` verdict, zero stale spawns, and subsequent fresh start succeeds!
        let dirSystem = FakeSystem()
        let dirURL = dirSystem.addModule("widgets")
        dirSystem.savedEnabled = []
        let dirHost = makeHost(dirSystem)
        let dirManifest = try #require(dirHost.modules[dirURL]?.manifest)
        let dirCalls = OSAllocatedUnfairLock(initialState: 0)
        dirSystem.verifyBundleOverride = { url in
            let call = dirCalls.withLock { count -> Int in
                count += 1
                return count
            }
            if call == 1 {
                await MainActor.run {
                    dirSystem.teams[url] = "EVIL"
                    dirHost.refresh()
                    dirSystem.teams[url] = "TEAM"
                    dirHost.refresh()
                }
            }
            return ModuleHost.PreLaunchBundleCheck(manifest: dirManifest, verdict: .launch, teamID: "TEAM", canonicalURL: url)
        }
        var queued = false
        dirSystem.beforeSpawnDispatchOverride = { queued = true }
        await dirHost.requestStart(identifier: "widgets", showWindow: false, enableIfNeeded: false)
        #expect(!queued, "The stale result must stop at preflight, before the disabled guard could mask it")
        #expect(dirSystem.launchesBegun == 0, "Revision bump during preflight must abort stale attempt with zero spawns")
        #expect(dirHost.installed["widgets"]?.verdict == .launch, "Trusted same-URL refresh must keep .launch verdict intact")
        #expect(dirHost.modules[dirURL]?.state == .stopped)
        await dirHost.start(dirURL)
        #expect(queued && dirSystem.launchesBegun == 1, "Fresh admission after stale preflight must succeed")
        #expect(dirHost.modules[dirURL]?.state == .running(101))

        // 1c. `.needsNewerThaw` downgrade during `.preflighting`:
        //     stale preflight writes nothing to `installed`, keeping `.needsNewerThaw(requiredAPIVersion: 99)` (NOT `.untrusted`)!
        let newerSystem = FakeSystem()
        let newerURL = newerSystem.addModule("widgets")
        let newerHost = makeHost(newerSystem)
        let newerOldManifest = try #require(newerHost.modules[newerURL]?.manifest)
        newerSystem.verifyBundleOverride = { url in
            await MainActor.run {
                newerSystem.infos[url]?[ModuleManifest.minimumAPIVersionKey] = 99
                newerHost.refresh()
            }
            return ModuleHost.PreLaunchBundleCheck(manifest: newerOldManifest, verdict: .launch, teamID: "TEAM", canonicalURL: url)
        }
        await newerHost.start(newerURL)
        #expect(newerSystem.launchesBegun == 0)
        #expect(newerHost.installed["widgets"]?.verdict == .needsNewerThaw(requiredAPIVersion: 99))
        #expect(newerHost.modules[newerURL]?.state == .refused(.needsNewerThaw(requiredAPIVersion: 99)))
        newerSystem.verifyBundleOverride = nil
        newerSystem.infos[newerURL]?[ModuleManifest.minimumAPIVersionKey] = 1
        newerHost.refresh()
        await newerHost.setEnabled(true, identifier: "widgets")
        #expect(newerHost.modules[newerURL]?.state == .running(101))

        // 1d. `commitRefreshCatalog` bumps `catalogRevision` on each of manifest, verdict, and canonical URL change (and NOT when unchanged).
        let revSystem = FakeSystem()
        let revURL1 = revSystem.addModule("triggers")
        let revHost = makeHost(revSystem)
        let r0 = try #require(revHost.installed["triggers"]?.revision)
        revHost.refresh()
        #expect(revHost.installed["triggers"]?.revision == r0, "Unchanged refresh must not bump catalog revision")

        revSystem.infos[revURL1]?["CFBundleName"] = "Triggers Renamed"
        revHost.refresh()
        let rManifest = try #require(revHost.installed["triggers"]?.revision)
        #expect(rManifest != r0, "Manifest change must bump catalog revision")

        revSystem.teams[revURL1] = "OTHER"
        revHost.refresh()
        let rVerdict = try #require(revHost.installed["triggers"]?.revision)
        #expect(rVerdict != rManifest, "Verdict change must bump catalog revision")

        revSystem.teams[revURL1] = "TEAM"
        revHost.refresh()
        let rRestored = try #require(revHost.installed["triggers"]?.revision)
        let revURL2 = URL(filePath: "/Modules/triggers-moved.app")
        revSystem.bundles = [revURL2]
        revSystem.infos[revURL2] = revSystem.infos[revURL1]
        revSystem.teams[revURL2] = "TEAM"
        revHost.refresh()
        let rURL = try #require(revHost.installed["triggers"]?.revision)
        #expect(rURL != rRestored, "Canonical URL change must bump catalog revision")
    }

    @Test("Round 8 Item 2: Open deadline holds across delayed timer entry, synchronous liveness, multi-caller direct exit, and handover")
    func openDeadlineHoldsOnDelayedTimerSyncLivenessDirectExitAndHandover() async throws {
        // 2a. Delayed timer entry: clock crosses deadline BEFORE the timer task runs -> ZERO waitForLaunchTimeout sleep!
        let delaySystem = FakeSystem()
        let delayURL = delaySystem.addModule("widgets")
        let delayPreGate = TestGate()
        delaySystem.verifyBundleOverride = { url in
            await delayPreGate.wait()
            let manifest = await MainActor.run { delaySystem.infos[url].flatMap(ModuleManifest.init(infoDictionary:)) }
            return ModuleHost.PreLaunchBundleCheck(manifest: manifest, verdict: .launch, teamID: "TEAM", canonicalURL: url)
        }
        let delayHost = makeHost(delaySystem)
        delayHost.transition("widgets", on: .startRequested(enableIfNeeded: true))
        // Advance clock past deadline synchronously on MainActor BEFORE the newly created timer Task gets its first turn!
        delaySystem.monotonicClock += .seconds(16)
        await waitForLifecycle { delayHost.modules[delayURL]?.state == .launchFailed }
        delayPreGate.open()
        #expect(delaySystem.launchTimeoutWaits.isEmpty, "Timer entering past its absolute deadline must fire immediately without sleeping again")
        #expect(delayHost.modules[delayURL]?.state == .launchFailed)

        // 2b. Send is commit point: clock crossing deadline during synchronous pre-send liveness aborts BEFORE `'rapp'`!
        let syncSystem = FakeSystem()
        let syncURL = syncSystem.addModule("widgets")
        let syncHost = makeHost(syncSystem)
        await syncHost.start(syncURL)
        #expect(syncHost.modules[syncURL]?.state == .running(101))
        let syncTimerGate = TestGate()
        syncSystem.launchTimeoutTestGate = syncTimerGate
        syncSystem.onLivenessRead = { pid in
            if pid == 101 {
                syncSystem.monotonicClock += .seconds(16)
            }
        }
        await syncHost.openWindow(of: .widgets)
        syncTimerGate.open()
        #expect(syncSystem.reopenEventsSent.isEmpty, "Deadline crossed during synchronous pre-send liveness must abort before sending 'rapp'")
        #expect(syncHost.modules[syncURL]?.notice == .reopenUnavailable)

        // Conversely, once `'rapp'` send begins in time, crossing the deadline during send still publishes true `.dispatched` outcome!
        let commitSystem = FakeSystem()
        let commitURL = commitSystem.addModule("widgets")
        let commitHost = makeHost(commitSystem)
        await commitHost.start(commitURL)
        commitSystem.onReopenAttempt = { _ in
            commitSystem.monotonicClock += .seconds(20)
        }
        await commitHost.openWindow(of: .widgets)
        #expect(commitSystem.reopenEventsSent == [101], "Send started in time commits and finishes normally")
        #expect(commitSystem.activatedAfterReopen == [101])
        #expect(commitHost.modules[commitURL]?.notice == nil)

        // 2c. Two Open callers share a reopen. When it discovers an exit, the later request
        // outlives the first deadline and follows the crash-policy restart without skipping backoff.
        let multiSystem = FakeSystem()
        let multiURL = multiSystem.addModule("widgets")
        let multiHost = makeHost(multiSystem)
        await multiHost.start(multiURL)
        multiSystem.launchTimeoutWaits = []
        let multiPreflightGate = TestGate()
        let multiRestartGate = TestGate()
        let timerGate = TestGate()
        defer {
            multiPreflightGate.open()
            multiRestartGate.open()
            timerGate.open()
        }
        multiSystem.waitTestGate = multiRestartGate
        multiSystem.launchTimeoutTestGate = timerGate
        let manifest = try #require(multiHost.modules[multiURL]?.manifest)
        multiSystem.verifyBundleOverride = { url in
            await multiPreflightGate.wait()
            return ModuleHost.PreLaunchBundleCheck(manifest: manifest, verdict: .launch, teamID: "TEAM", canonicalURL: url)
        }
        let c1 = Task { await multiHost.openWindow(of: .widgets) }
        guard await waitForLifecycle({ !multiSystem.launchTimeoutWaits.isEmpty }) else { return }
        let firstDeadline = multiSystem.monotonicClock + .seconds(15)
        multiSystem.monotonicClock += .seconds(5)
        let c2 = Task { await multiHost.openWindow(of: .widgets) }
        guard await waitForLifecycle({ multiSystem.launchTimeoutWaits.count == 2 }) else { return }
        multiSystem.instances.removeValue(forKey: 101)
        multiPreflightGate.open()
        await c1.value
        await c2.value
        #expect(multiHost.modules[multiURL]?.state == .restarting)
        #expect(multiSystem.launchesBegun == 1)
        multiSystem.monotonicClock = firstDeadline
        multiRestartGate.open()
        await waitForLifecycle { multiSystem.reopenEventsSent == [102] }
        #expect(multiHost.modules[multiURL]?.state == .running(102))
        #expect(multiSystem.windowsShown == [multiURL])

        // 2d. Exact exit after a pending foreground Open has expired:
        //     drops foreground window intent while STILL starting the enabled replacement in background!
        let hoSystem = FakeSystem()
        let hoV1 = hoSystem.addModule("triggers")
        hoSystem.instantStopRetries = true
        hoSystem.stopRetryDelays = [0.001, 0.001]
        let hoHost = makeHost(hoSystem)
        await hoHost.start(hoV1)
        let hoID = try #require(hoHost.runningInstance(for: "triggers")?.identity)

        hoSystem.livenessOverrideByPID[101] = .unknown
        hoSystem.bundles = []
        hoHost.refresh()
        await waitForLifecycle { hoHost.modules[hoV1]?.state == .stopUnresolved(hoID) }
        // User clicks Open while unresolved (records foreground intent with deadline t0 + 15 s, enables triggers).
        await hoHost.openWindow(of: .triggers)
        let hoV2 = URL(filePath: "/Modules/triggers-v2.app")
        hoSystem.bundles = [hoV2]
        hoSystem.infos[hoV2] = hoSystem.infos[hoV1]
        hoSystem.teams[hoV2] = "TEAM"
        hoHost.refresh()
        // Advance clock past the 15 s Open deadline BEFORE predecessor 101 exits!
        hoSystem.monotonicClock += .seconds(20)
        hoSystem.livenessOverrideByPID.removeValue(forKey: 101)
        hoSystem.exit(101)
        await waitForLifecycle { hoHost.modules[hoV2]?.state == .running(102) }
        #expect(hoSystem.launched == [hoV1, hoV2], "Enabled replacement handover must still start even after foreground Open expired")
        #expect(!hoSystem.windowsShown.contains(hoV2), "Expired foreground Open intent must be dropped (no window shown after 15 s)")
    }

    @Test("Round 8 Items 5, 6 & 8: stop-phase tokens/tags ignore cross-phase timeouts; isolated waiterless/expired/enabled/notAttempted guards")
    func stopPhaseTagsAndIsolatedRound8Guards() async throws {
        // Item 5: Transition from `.retryAwaitingPoliteQuit` -> `.retryGrace` rotates `stopToken`, and cross-phase/stale timeouts are ignored!
        let spSystem = FakeSystem()
        let spURL = spSystem.addModule("triggers")
        spSystem.instantStopRetries = true
        spSystem.stopRetryDelays = [0.1, 0.25, 0.5, 1.0, 2.0]
        spSystem.retryForceGraceSeconds = 5.0
        spSystem.retryPostForceSettleSeconds = 0.25
        let spHost = makeHost(spSystem)
        await spHost.start(spURL)
        let spID = try #require(spHost.runningInstance(for: "triggers")?.identity)
        spSystem.livenessOverrideByPID[101] = .unknown
        await spHost.setEnabled(false, identifier: "triggers")
        await waitForLifecycle { spHost.modules[spURL]?.state == .stopUnresolved(spID) }
        let waitPhaseGate = TestGate()
        let graceGate = TestGate()
        let prevStopRetryWaits = spSystem.stopRetryWaits.count
        spSystem.stopRetryTestGate = waitPhaseGate
        await spHost.retryUnresolvedStop(identifier: "triggers", identity: spID)
        guard case let .stopping(waitStopping) = spHost.slots["triggers"]?.slot,
              case .retryAwaitingPoliteQuit = waitStopping.phase
        else {
            Issue.record("Expected slot to enter .stopping(.retryAwaitingPoliteQuit) while liveness is .unknown")
            waitPhaseGate.open()
            return
        }
        let waitToken = waitStopping.stopToken
        await waitForLifecycle { spSystem.stopRetryWaits.count != prevStopRetryWaits }
        spSystem.livenessOverrideByPID[101] = .alive
        spSystem.stopRetryTestGate = graceGate
        waitPhaseGate.open()
        for _ in 0 ..< 200 {
            if case let .stopping(cur) = spHost.slots["triggers"]?.slot, case .retryGrace = cur.phase { break }
            await Task.yield()
        }
        guard case let .stopping(graceStopping) = spHost.slots["triggers"]?.slot,
              case let .retryGrace(_, forceAt) = graceStopping.phase
        else {
            Issue.record("Expected slot to transition from .retryAwaitingPoliteQuit into .retryGrace")
            graceGate.open()
            return
        }
        #expect(graceStopping.stopToken != waitToken, "Transitioning into .retryGrace must rotate stopToken")
        // Inject cross-phase wait timeout with SAME current token AND stale wait token -> MUST both be ignored!
        spHost.transition("triggers", on: .stopTimedOut(stopToken: graceStopping.stopToken, phase: .retryAwaitingPoliteQuit, identity: spID))
        spHost.transition("triggers", on: .stopTimedOut(stopToken: waitToken, phase: .retryGrace, identity: spID))
        if case let .stopping(stillGrace) = spHost.slots["triggers"]?.slot, case .retryGrace = stillGrace.phase {
            // Expected: still in retryGrace!
        } else {
            Issue.record("Cross-phase .retryAwaitingPoliteQuit timeout must not clear .retryGrace")
        }
        spSystem.monotonicClock = forceAt
        spHost.transition("triggers", on: .stopTick(stopToken: graceStopping.stopToken, phase: .retryAwaitingPoliteQuit, identity: spID))
        #expect(spSystem.forceTerminated.isEmpty, "A wrong-phase tick with the current token must not force")
        spSystem.stopRetryTestGate = nil
        graceGate.open()
        await waitForLifecycle { !spSystem.forceTerminated.isEmpty }
        #expect(spSystem.forceTerminated == [101], "Retry Stop still escalates after ignoring cross-phase wait timeout")

        // Item 6 #1: Waiterless late reopen isolates `now < pending.deadline` alone (waiters is empty, rejects BEFORE dispatch/liveness!).
        let wlSystem = FakeSystem()
        let wlURL = wlSystem.addModule("widgets")
        let wlHost = makeHost(wlSystem)
        await wlHost.start(wlURL)
        wlSystem.launchTimeoutWaits = []
        var wlLivenessReads = 0
        wlSystem.onLivenessRead = { _ in wlLivenessReads += 1 }
        let wlTimerGate = TestGate()
        wlSystem.launchTimeoutTestGate = wlTimerGate
        let wlVerifyGate = TestGate()
        let wlManifest = try #require(wlHost.modules[wlURL]?.manifest)
        let wlDone = TestGate()
        wlSystem.verifyBundleOverride = { url in
            await wlVerifyGate.wait()
            await MainActor.run { wlSystem.monotonicClock += .seconds(16) }
            defer { Task { @MainActor in wlDone.open() } }
            return ModuleHost.PreLaunchBundleCheck(manifest: wlManifest, verdict: .launch, teamID: "TEAM", canonicalURL: url)
        }
        wlHost.beginGuardedReopen(
            identifier: "widgets",
            request: .init(deadline: wlSystem.monotonicClock + .seconds(15)),
            waiters: []
        )
        for _ in 0 ..< 100 where wlSystem.launchTimeoutWaits.isEmpty { await Task.yield() }
        wlVerifyGate.open()
        await wlDone.wait()
        await waitForLifecycle { wlHost.modules[wlURL]?.notice == .reopenUnavailable }
        wlTimerGate.open()
        #expect(wlLivenessReads == 0, "Expired reopen preflight must reject before invoking dispatchVerifiedReopen/liveness")
        #expect(wlSystem.reopenEventsSent.isEmpty, "Waiterless reopen past pending.deadline must NOT dispatch 'rapp'")
        #expect(wlHost.modules[wlURL]?.notice == .reopenUnavailable)

        // Item 6 #3: `claimQueuedSpawnForIssuance` enabled guard alone.
        let reqSystem = FakeSystem()
        let reqURL = reqSystem.addModule("widgets")
        reqSystem.savedEnabled = []
        var reqEnteredClaim = false
        reqSystem.beforeSpawnDispatchOverride = { reqEnteredClaim = true }
        let reqHost = makeHost(reqSystem)
        // Leave the module disabled through preflight to exercise the guard immediately before launch.
        await reqHost.requestStart(identifier: "widgets", showWindow: false, enableIfNeeded: false)
        #expect(reqEnteredClaim, "Test must reach claimQueuedSpawnForIssuance before rejection")
        #expect(reqSystem.launchesBegun == 0, "A disabled module must stop before launch")
        #expect(reqHost.modules[reqURL]?.state == .stopped)

        // Item 8 (Carbon nit 6): Pre-send `.notAttempted` returns `.refused` WITHOUT invoking post-send mismatch!
        var livenessCalls = 0
        var sent = false
        let notAttemptedProc = launchedProcess(
            pid: 901,
            bundleURL: reqURL,
            ownerURL: reqURL,
            ownerIdentifier: "widgets",
            reopenAttempt: { _, canCommitSend in
                ModuleHost.dispatchLiveReopenEvent(
                    pid: 901,
                    isTerminated: { true },
                    canCommitSend: canCommitSend,
                    prepareSend: { _ in
                        {
                            sent = true
                            return 0
                        }
                    }
                )
            },
            liveness: {
                livenessCalls += 1
                return livenessCalls == 1 ? .alive : .exited
            }
        )
        #expect(notAttemptedProc.requestReopen() == .refused, "Pre-send .notAttempted must return .refused without post-send mismatch")
        #expect(livenessCalls == 1, "Pre-send .notAttempted must not perform a post-send liveness sample")
        #expect(!sent)
    }
}
