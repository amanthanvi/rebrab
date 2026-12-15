//
//  ModuleHostTests+LifecycleR4Tests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Carbon
import Foundation
import Observation
import os
import SwiftUI
import Testing
@testable import Thaw
@testable import ThawModuleKit

extension ModuleHostTests {
    // MARK: Amendment 1 — Launch Reservation Without Ceiling (R7-09a, R7-09b, R7-10, R7-11)

    @Test("Amendment 1: Launch reservation outlives 15 s callerDeadline and 60 s, shows Still starting…, blocks second spawn, and stops late return until exact exit")
    func launchReservationOutlivesCallerDeadlineAndBlocksSecondSpawnPast60s() async throws {
        let system = FakeSystem()
        let url = system.addModule("widgets")
        let (launchGate, releaseLaunch) = AsyncStream<Void>.makeStream()
        let (timeoutGate, fireTimeout) = AsyncStream<Void>.makeStream()
        system.launchGate = launchGate
        system.launchTimeoutGate = timeoutGate
        system.launchCallerTimeout = 15
        system.stopRetryDelays = [0.005, 0.005]
        let host = makeHost(system)

        // 1. Start A at t = 0 (callerDeadline = 15 s); LaunchServices hangs in .spawning.
        let startA = Task { await host.start(url) }
        while system.launchesBegun == 0 || system.launchTimeoutWaits.isEmpty { await Task.yield() }
        // Advance to t = 5 s and merge a foreground Open (waiter deadline = 20 s > callerDeadline 15 s) so `.spawning`
        // timeout at t = 15 s must settle surviving merged waiters too (R7-09a).
        system.monotonicClock += .seconds(5)
        let mergedOpen = Task { await host.openWindow(of: .widgets) }
        for _ in 0 ..< 100 {
            if case let .launching(attempt) = host.slots["widgets"]?.slot, !attempt.reopenWaiters.isEmpty { break }
            await Task.yield()
        }

        // 2. Fire 15 s callerDeadline at t = 15 s: both caller A and mergedOpen settle promptly without hanging,
        //    row shows "Still starting…", and slot stays reserved in .launching(.spawning)!
        guard case let .launching(spawningAttempt) = host.slots["widgets"]?.slot else {
            Issue.record("Expected slot in .launching(.spawning)")
            return
        }
        system.monotonicClock += .seconds(10)
        host.transition("widgets", on: .launchCallerTimedOut(opToken: spawningAttempt.opToken))
        fireTimeout.finish()
        await runWithinBound(label: "caller settles at callerDeadline") {
            await startA.value
            await mergedOpen.value
        }
        #expect(host.modules[url]?.notice == .stillStarting)
        #expect(ModulesSettingsPane.summary(for: "widgets", state: host.modules[url]!.state, notice: host.modules[url]?.notice) == "Still starting…")
        #expect(system.launchesBegun == 1)

        // 3. Advance monotonic clock past 60 s (75 s total): On -> Off -> On and fresh Start STILL issue ZERO second spawn!
        system.monotonicClock += .seconds(60)
        await runWithinBound(label: "Off during hung spawn") { await host.setEnabled(false, identifier: "widgets") }
        await runWithinBound(label: "On during hung spawn past 60s") { await host.setEnabled(true, identifier: "widgets") }
        await runWithinBound(label: "extra Start during hung spawn past 60s") { await host.start(url) }
        #expect(system.launchesBegun == 1, "No second LaunchServices spawn is possible while slot holds reservation past 60 s")

        // 4. LaunchServices finally completes with A (pid 101) while cancelRequested is set:
        //    NEVER adopts A into .running, transitions to .stopping(101), sends polite quit, and STILL blocks B until A exits!
        system.launchGate = nil
        system.launchTimeoutGate = nil
        releaseLaunch.finish()
        for _ in 0 ..< 200 where system.terminated.isEmpty {
            await Task.yield()
        }
        #expect(system.terminated == [101], "Late completion while cancelRequested must stop returned child 101")
        #expect(system.postLaunchChecks.isEmpty, "Late completion while cancelRequested must enter stopping immediately without verifying")
        #expect(host.runningInstance(for: "widgets") == nil, "Late completion must NEVER adopt A into .running")
        #expect(system.launchesBegun == 1, "Admission stays blocked in stopping until A actually exits")

        // 5. Exact exit of A (101) hands over cleanly to pendingStart and spawns B (102) ONCE!
        system.exit(101)
        for _ in 0 ..< 200 where host.modules[url]?.state != .running(102) {
            await Task.yield()
        }
        #expect(system.launched == [url, url])
        #expect(host.modules[url]?.state == .running(102))

        // 6. R7-09a & R7-10: callerDeadline in .preflighting -> idle(.launchFailed); callerDeadline in .verifying -> stopping(exitOutcome: .launchFailed).
        let preSystem = FakeSystem()
        let preURL = preSystem.addModule("triggers")
        let (preflightGate, releasePreflight) = AsyncStream<Void>.makeStream()
        let (preTimeoutGate, firePreTimeout) = AsyncStream<Void>.makeStream()
        preSystem.launchTimeoutGate = preTimeoutGate
        preSystem.verifyBundleOverride = { url in
            for await _ in preflightGate {}
            return ModuleHost.PreLaunchBundleCheck(manifest: nil, verdict: .notAModule, teamID: nil, canonicalURL: url)
        }
        let preHost = makeHost(preSystem)
        let preTask = Task { await preHost.start(preURL) }
        while preSystem.preLaunchChecks.isEmpty { await Task.yield() }
        firePreTimeout.finish()
        await runWithinBound(label: "preflight caller timeout") { await preTask.value }
        releasePreflight.finish()
        #expect(preHost.modules[preURL]?.state == .launchFailed)
        #expect(preSystem.launchesBegun == 0)

        let verifySystem = FakeSystem()
        let verifyURL = verifySystem.addModule("automation")
        let (verGate, releaseVer) = AsyncStream<Void>.makeStream()
        let (verTimeoutGate, fireVerTimeout) = AsyncStream<Void>.makeStream()
        verifySystem.launchTimeoutGate = verTimeoutGate
        verifySystem.verifyProcessOverride = { _, _, _, _ in
            for await _ in verGate {}
            return .verified
        }
        let verifyHost = makeHost(verifySystem)
        let verTask = Task { await verifyHost.start(verifyURL) }
        while verifySystem.postLaunchChecks.isEmpty { await Task.yield() }
        fireVerTimeout.finish()
        await runWithinBound(label: "verifying caller timeout") { await verTask.value }
        releaseVer.finish()
        #expect(verifySystem.terminated == [101], "Timeout in .verifying must stop the owned child")
        #expect(verifyHost.runningInstance(for: "automation") == nil)
        verifySystem.exit(101)
        for _ in 0 ..< 100 where verifyHost.modules[verifyURL]?.state != .launchFailed {
            await Task.yield()
        }
        #expect(verifyHost.modules[verifyURL]?.state == .launchFailed, "Exit after verifying timeout preserves .launchFailed outcome")
    }

    // MARK: Amendment 2 — Disjoint Guards, Confirmed Liveness, Re-Verification & Deadline Checks (R7-07, R7-08)

    @Test("Amendment 2: early exit never publishes running; livenessUnknown re-verifies with frozen team; late verification past deadline is rejected")
    func earlyExitNeverPublishesRunningLivenessUnknownReverifiesAndDeadlineRejectsLateVerify() async throws {
        // 1. R7-07a & R7-07b: Neither .processExited nor final liveness() == .exited EVER publishes .running!
        for mode in ["processExited", "finalExited"] {
            let system = FakeSystem()
            let url = system.addModule("widgets")
            var observedStates: [ModuleHost.State] = []
            if mode == "processExited" {
                system.verifyProcessOverride = { process, _, _, _ in
                    process.pid == 101 ? .processExited : .verified
                }
            } else {
                system.verifyProcessOverride = { process, _, _, _ in
                    if process.pid == 101 {
                        await MainActor.run { _ = system.instances.removeValue(forKey: 101) }
                    }
                    return .verified
                }
            }
            let host = ModuleHost(
                environment: system.environment(),
                restartPolicy: ModuleRestartPolicy(window: 600, maxCrashes: 1, baseDelay: 1, maxDelay: 30)
            )
            host.refresh()
            // Sample modules state continuously during launch via onModuleQuit & direct observation.
            host.onModuleQuit = { _ in
                if let state = host.modules[url]?.state { observedStates.append(state) }
            }
            await host.start(url)
            if let state = host.modules[url]?.state { observedStates.append(state) }
            #expect(!observedStates.contains(.running(101)), "Early exit (\(mode)) must NEVER publish transient .running(101)")
            #expect(host.modules[url]?.state == .gaveUp)
            #expect(host.runningInstance(for: "widgets") == nil)
        }

        // 2. R7-08a: Verifier returning .livenessUnknown polls on .unknown, then RE-RUNS signature verification
        //    once liveness recovers to .alive (never skips signing check, never persists sticky .untrusted!).
        let reverifySystem = FakeSystem()
        let reverifyURL = reverifySystem.addModule("triggers")
        let (pollGate, releasePoll) = AsyncStream<Void>.makeStream()
        reverifySystem.launchPollGate = pollGate
        let verifyCalls = OSAllocatedUnfairLock(initialState: 0)
        reverifySystem.verifyProcessOverride = { _, _, _, teamID in
            let call = verifyCalls.withLock { count -> Int in
                count += 1
                return count
            }
            #expect(teamID == "TEAM", "Re-verification after .livenessUnknown must reuse frozen preflight teamID")
            return call == 1 ? .livenessUnknown : .verified
        }
        let reverifyHost = makeHost(reverifySystem)
        let launchTask = Task { await reverifyHost.start(reverifyURL) }
        for _ in 0 ..< 200 where reverifySystem.launchPollWaits.isEmpty { await Task.yield() }
        #expect(!reverifySystem.launchPollWaits.isEmpty, "Verifier .livenessUnknown must schedule liveness poll")
        #expect(reverifyHost.runningInstance(for: "triggers") == nil, "Must not publish .running while .livenessUnknown")
        #expect(reverifyHost.modules[reverifyURL]?.verdict == .launch, "Must not persist sticky .untrusted on .livenessUnknown")
        reverifySystem.launchPollGate = nil
        releasePoll.finish()
        await runWithinBound(label: "livenessUnknown re-verify") { await launchTask.value }
        #expect(verifyCalls.withLock { $0 } == 2, "Recovered .alive after .livenessUnknown must re-run signature verification")
        #expect(reverifyHost.modules[reverifyURL]?.state == .running(101))

        // 3. R7-08b: Final liveness .unknown after .verified polls WITHOUT re-verifying and publishes .running once .alive!
        let finalPollSystem = FakeSystem()
        let finalPollURL = finalPollSystem.addModule("widgets")
        let (finalGate, releaseFinal) = AsyncStream<Void>.makeStream()
        finalPollSystem.launchPollGate = finalGate
        let finalVerifyCalls = OSAllocatedUnfairLock(initialState: 0)
        finalPollSystem.verifyProcessOverride = { process, _, _, _ in
            finalVerifyCalls.withLock { $0 += 1 }
            await MainActor.run { finalPollSystem.livenessOverrideByPID[process.pid] = .unknown }
            return .verified
        }
        let finalPollHost = makeHost(finalPollSystem)
        let finalTask = Task { await finalPollHost.start(finalPollURL) }
        for _ in 0 ..< 200 where finalPollSystem.launchPollWaits.isEmpty { await Task.yield() }
        #expect(!finalPollSystem.launchPollWaits.isEmpty, "Final .unknown liveness must poll instead of publishing .running")
        #expect(finalPollHost.runningInstance(for: "widgets") == nil)
        finalPollSystem.livenessOverrideByPID[101] = .alive
        finalPollSystem.launchPollGate = nil
        releaseFinal.finish()
        await runWithinBound(label: "final unknown poll recovery") { await finalTask.value }
        #expect(finalVerifyCalls.withLock { $0 } == 1, "Already-verified instance publishes on recovered .alive")
        #expect(finalPollHost.modules[finalPollURL]?.state == .running(101))

        // 4. Sol 7: Verification result arriving AFTER monotonicNow >= callerDeadline BEFORE callerTimerTask runs
        //    is rejected and enters stopping(exitOutcome: .launchFailed) without ever publishing .running!
        let lateVerifySystem = FakeSystem()
        let lateVerifyURL = lateVerifySystem.addModule("automation")
        let (neverFireTimer, holdTimer) = AsyncStream<Void>.makeStream()
        defer { holdTimer.finish() }
        lateVerifySystem.launchTimeoutGate = neverFireTimer
        lateVerifySystem.launchCallerTimeout = 15
        lateVerifySystem.verifyProcessOverride = { _, _, _, _ in
            await MainActor.run { lateVerifySystem.monotonicClock += .seconds(20) }
            return .verified
        }
        let lateVerifyHost = makeHost(lateVerifySystem)
        await lateVerifyHost.start(lateVerifyURL)
        #expect(lateVerifyHost.runningInstance(for: "automation") == nil, "Verification past absolute callerDeadline must NOT publish .running")
        #expect(lateVerifySystem.terminated == [101], "Verification past absolute callerDeadline must stop child 101")
        lateVerifySystem.exit(101)
        for _ in 0 ..< 100 where lateVerifyHost.modules[lateVerifyURL]?.state != .launchFailed {
            await Task.yield()
        }
        #expect(lateVerifyHost.modules[lateVerifyURL]?.state == .launchFailed)
    }

    // MARK: Amendment 3 — One Bounded, Guarded Open Path & PID-Addressed 'rapp' (R7-12, R7-13, R7-30)

    @Test("Amendment 3: PID-addressed 'rapp' builds valid event, verifies pre/post checks, handles postSendMismatch, idle absence, and merged Open")
    func reopenRappPrePostChecksPostSendMismatchIdleAbsenceAndMergedOpen() async throws {
        // 1. R7-12: makeReopenAppleEvent constructs kCoreEventClass / kAEReopenApplication addressed to typeKernelProcessID.
        let pid: pid_t = 4242
        let event = ModuleHost.makeReopenAppleEvent(forPID: pid)
        #expect(event.eventClass == AEEventClass(kCoreEventClass))
        #expect(event.eventID == AEEventID(kAEReopenApplication))
        let target = try #require(event.attributeDescriptor(forKeyword: AEKeyword(keyAddressAttr)))
        #expect(target.descriptorType == DescType(typeKernelProcessID))
        let decodedPID = target.data.withUnsafeBytes { $0.load(as: pid_t.self) }
        #expect(decodedPID == pid)
        #expect(ModuleHost.dispatchLiveReopenEvent(pid: 0, isTerminated: { false }, canCommitSend: { true }) == .notAttempted)

        // Closed-window ModuleWindowController restores window cleanly on show().
        let controller = ModuleWindowController(title: "Reopen Test") { Text("Test") }
        // Shown where nothing can be seen, and the module isn't activated: only the presenter would do either.
        controller.present = { window in
            OffDesktop.treat(window)
            window.orderFrontRegardless()
        }
        controller.show()
        if let window = NSApp.windows.first(where: { $0.title == "Reopen Test" }) {
            #expect(OffDesktop.isInvisible(window), "the module's window is up where nothing can be seen")
            #expect(!window.isKeyWindow, "and it holds no keys")
            window.close()
            #expect(!window.isVisible)
            controller.show()
            #expect(window.isVisible)
            window.close()
        }

        // 2. R7-13a/b/c + post-send mismatch: pre-send ownership/liveness checks AND post-send (pid, startTime) check!
        let postSystem = FakeSystem()
        let postURL = postSystem.addModule("widgets")
        let postHost = makeHost(postSystem)
        await postHost.start(postURL)
        postSystem.postSendMismatchPIDs.insert(101)
        await postHost.openWindow(of: .widgets)
        #expect(postSystem.reopenEventsSent == [101], "Pre-send check passed and dispatched 'rapp'")
        #expect(postSystem.activatedAfterReopen.isEmpty, "Post-send mismatch MUST skip activate")
        #expect(postSystem.launched == [postURL], "Post-send mismatch MUST NOT spawn a fallback replacement")
        #expect(postHost.modules[postURL]?.notice == .reopenUnavailable)

        // Direct isolated LaunchedProcess.requestReopen() checks: unknown ownership, unknown liveness, exited!
        let unownedReopen = ModuleHost.LaunchedProcess(
            pid: 901,
            bundleIdentifier: "com.thaw.module.widgets",
            bundleURL: postURL,
            ownerURL: postURL,
            ownerIdentifier: "widgets",
            startTime: 9_010_000,
            ownership: .unknown,
            application: UInt64(901),
            lookup: { 901 },
            matches: { $0 == $1 },
            terminate: { _ in false },
            reopen: { _ in true },
            liveness: { .alive }
        )
        let assertions = OSAllocatedUnfairLock<[String]>(initialState: [])
        do {
            #if DEBUG
            let oldHook = ModuleHost.ownershipAssertionFailureHook.withLock { hook in
                let prev = hook
                hook = ModuleHost.OwnershipAssertionFailureHook { msg in assertions.withLock { $0.append(msg) } }
                return prev
            }
            defer { ModuleHost.ownershipAssertionFailureHook.withLock { $0 = oldHook } }
            #endif
            #expect(unownedReopen.requestReopen() == .refused)
        }

        let reopenInvoked = OSAllocatedUnfairLock(initialState: false)
        let unknownLiveReopen = ModuleHost.LaunchedProcess(
            pid: 902,
            bundleIdentifier: "com.thaw.module.widgets",
            bundleURL: postURL,
            ownerURL: postURL,
            ownerIdentifier: "widgets",
            startTime: 9_020_000,
            ownership: .positivelyAttributed,
            application: UInt64(902),
            lookup: { 902 },
            matches: { $0 == $1 },
            terminate: { _ in false },
            reopen: { _ in reopenInvoked.withLock { $0 = true }; return true },
            liveness: { .unknown }
        )
        #expect(unknownLiveReopen.requestReopen() == .refused)
        #expect(!reopenInvoked.withLock { $0 }, "Pre-send .unknown liveness must refuse BEFORE sending 'rapp'")

        let exitedReopen = ModuleHost.LaunchedProcess(
            pid: 903,
            bundleIdentifier: "com.thaw.module.widgets",
            bundleURL: postURL,
            ownerURL: postURL,
            ownerIdentifier: "widgets",
            startTime: 9_030_000,
            ownership: .positivelyAttributed,
            application: UInt64(903),
            lookup: { nil },
            matches: { $0 == $1 },
            terminate: { _ in false },
            reopen: { _ in reopenInvoked.withLock { $0 = true }; return true },
            liveness: { .exited }
        )
        #expect(exitedReopen.requestReopen() == .exited)
        #expect(!reopenInvoked.withLock { $0 }, "Pre-send .exited liveness must return .exited BEFORE sending 'rapp'")

        // 3. R7-13d: The guarded Open refuses a window when an unmanaged copy is present or indeterminate.
        let ownedID = ModuleHost.ProcessIdentity(pid: 500, startTime: 5_000_000)
        let fullSize = MemoryLayout<kinfo_proc>.size
        let liveAbsent = await ModuleHost.checkUnownedRunningLive(
            canonicalURL: postURL,
            bundleIdentifier: "com.thaw.module.widgets",
            ownedIdentities: [ownedID],
            runningApplications: { _ in [(pid: 500, bundleURL: postURL, isTerminated: false)] },
            queryProc: { _ in ModuleHost.KernelProcQuery(returnCode: 0, populatedBytes: fullSize, pid: 500, stat: SRUN, flags: 0, startTime: 5_000_000) }
        )
        #expect(liveAbsent == .absent, "Already-owned identity must not count as unmanaged")
        let livePresent = await ModuleHost.checkUnownedRunningLive(
            canonicalURL: postURL,
            bundleIdentifier: "com.thaw.module.widgets",
            ownedIdentities: [ownedID],
            runningApplications: { _ in [(pid: 501, bundleURL: postURL, isTerminated: false)] },
            queryProc: { _ in ModuleHost.KernelProcQuery(returnCode: 0, populatedBytes: fullSize, pid: 501, stat: SRUN, flags: 0, startTime: 5_010_000) }
        )
        #expect(livePresent == .present(pid: 501))
        let liveIndeterminate = await ModuleHost.checkUnownedRunningLive(
            canonicalURL: postURL,
            bundleIdentifier: "com.thaw.module.widgets",
            ownedIdentities: [],
            runningApplications: { _ in [(pid: 502, bundleURL: postURL, isTerminated: false)] },
            queryProc: { _ in ModuleHost.KernelProcQuery(returnCode: -1, populatedBytes: 0, pid: -1, stat: 0, flags: 0, startTime: nil) }
        )
        #expect(liveIndeterminate == .indeterminate)

        for presence in [ModuleHost.UnownedPresenceResult.present(pid: 888), .indeterminate] {
            let unownedSystem = FakeSystem()
            let unownedURL = unownedSystem.addModule("triggers")
            unownedSystem.savedEnabled = []
            unownedSystem.unownedPresenceResult = presence
            let unownedHost = makeHost(unownedSystem)

            await unownedHost.openWindow(of: .triggers)
            #expect(unownedHost.isEnabled("triggers"), "Open… still persists enabled intent")
            #expect(unownedSystem.launched == [unownedURL], "Enabling starts its own background instance")
            #expect(unownedSystem.windowsShown.isEmpty, "Open must refuse a window when an unmanaged or indeterminate copy exists")
            if case .unmanagedInstancePresent = unownedHost.modules[unownedURL]?.notice {
                let copy = ModulesSettingsPane.summary(for: "triggers", state: unownedHost.modules[unownedURL]!.state, notice: unownedHost.modules[unownedURL]?.notice)
                #expect(copy.contains("Already open outside"))
            } else {
                Issue.record("Expected .unmanagedInstancePresent notice for presence \(presence)")
            }
        }

        // 4. R7-13e: Open… merged into in-flight background launch persists enabled, leaves the spawn in the background,
        //    and routes through beginGuardedReopen to send 'rapp' once .running!
        let mergeSystem = FakeSystem()
        let mergeURL = mergeSystem.addModule("widgets")
        let (bgGate, releaseBG) = AsyncStream<Void>.makeStream()
        mergeSystem.launchGate = bgGate
        let mergeHost = makeHost(mergeSystem)

        let bgTask = Task { await mergeHost.start(mergeURL, showingWindow: false) }
        while mergeSystem.launchesBegun == 0 { await Task.yield() }
        // Clear only the saved intent after issuance, so the Open must write it again.
        mergeHost.persistEnabled(false, identifier: "widgets")
        let openTask = Task { await mergeHost.openWindow(of: .widgets) }
        #expect(await settingsLinkWait(timeout: .seconds(5)) { mergeHost.isEnabled("widgets") && mergeSystem.savedEnabled == ["widgets"] })
        #expect(mergeSystem.launchesBegun == 1, "Merged Open… must not spawn a second instance")
        mergeSystem.launchGate = nil
        releaseBG.finish()
        await bgTask.value
        await openTask.value
        #expect(mergeSystem.launched == [mergeURL])
        #expect(mergeSystem.reopenEventsSent == [101], "Merged Open… must dispatch guarded 'rapp' upon entering .running")
        #expect(mergeSystem.activatedAfterReopen == [101])

        // 5. R7-30: Reopen preflight is bounded by reopenDeadline and aborts cleanly on Disable or Timeout!
        let timeoutSystem = FakeSystem()
        let timeoutURL = timeoutSystem.addModule("widgets")
        let timeoutHost = makeHost(timeoutSystem)
        await timeoutHost.start(timeoutURL)

        let (reopenPreflightGate, releaseReopenPreflight) = AsyncStream<Void>.makeStream()
        let (reopenTimerGate, fireReopenTimer) = AsyncStream<Void>.makeStream()
        timeoutSystem.launchTimeoutGate = reopenTimerGate
        timeoutSystem.verifyBundleOverride = { url in
            for await _ in reopenPreflightGate {}
            return ModuleHost.PreLaunchBundleCheck(manifest: nil, verdict: .notAModule, teamID: nil, canonicalURL: url)
        }
        let reopenTask = Task { await timeoutHost.openWindow(of: .widgets) }
        while timeoutSystem.preLaunchChecks.count < 2 { await Task.yield() }
        fireReopenTimer.finish()
        await runWithinBound(label: "reopen preflight timeout") { await reopenTask.value }
        releaseReopenPreflight.finish()
        #expect(timeoutHost.modules[timeoutURL]?.notice == .reopenUnavailable)
        #expect(timeoutSystem.reopenEventsSent.isEmpty)
        #expect(timeoutSystem.launched == [timeoutURL])
    }

    // MARK: Amendment 4 — Exact-Identity Retry Stop, Accepted Quit + 5 s Grace & Unified Handover (R7-01, R7-03..R7-06, R7-27, R7-28)

    @Test("Amendment 4: Retry Stop requires identity match, accepted polite quit, and 5 s monotonic grace; ordinary Disable never escalates; exitOutcome & quitSentAt preserved")
    func stoppingAcceptedPoliteQuitFiveSecondGraceExplicitRetryAndHandover() async throws {
        // 1. R7-01: Retry Stop isolates exact ProcessIdentity match against a NEWER .stopUnresolved with SAME PID + DIFFERENT startTime!
        let idSystem = FakeSystem()
        let idURL = idSystem.addModule("triggers")
        idSystem.fixedPID = 101
        idSystem.nextStartTimes = [1_000_001, 2_000_002]
        idSystem.stopRetryDelays = [0.001, 0.001]
        idSystem.instantStopRetries = true
        let idHost = makeHost(idSystem)

        // Start instance 1 (101, 1_000_001), exit cleanly, start instance 2 (101, 2_000_002) and push instance 2 into .stopUnresolved.
        await idHost.start(idURL)
        let oldID = try #require(idHost.runningInstance(for: "triggers")?.identity)
        idSystem.exit(101)
        await idHost.moduleDidTerminate(identity: oldID)
        await idHost.setEnabled(false, identifier: "triggers")
        await idHost.setEnabled(true, identifier: "triggers")
        let newerID = try #require(idHost.runningInstance(for: "triggers")?.identity)
        #expect(oldID.pid == newerID.pid && oldID.startTime != newerID.startTime)

        idSystem.livenessOverrideByIdentity[newerID] = .unknown
        await idHost.setEnabled(false, identifier: "triggers")
        for _ in 0 ..< 200 where idHost.modules[idURL]?.state != .stopUnresolved(newerID) {
            await Task.yield()
        }
        await idHost.setEnabled(true, identifier: "triggers")
        idSystem.livenessOverrideByIdentity[newerID] = .alive

        // Stale Retry Stop targeting oldID (same PID, wrong startTime) MUST be a complete no-op!
        await idHost.retryUnresolvedStop(identifier: "triggers", identity: oldID)
        #expect(idSystem.terminated.isEmpty, "Stale Retry Stop with same PID but older startTime must NOT signal newer unresolved instance")
        #expect(idHost.isEnabled("triggers"))

        // 2. Amendment 4 (refused polite quit NEVER escalates to forceTerminate; accepted polite quit waits full >= 5 s grace!):
        let graceSystem = FakeSystem()
        let graceURL = graceSystem.addModule("triggers")
        graceSystem.instantStopRetries = true
        // Delays: 2.0 (cum 2.0 < 5), 2.0 (cum 4.0 < 5), 1.5 (cum 5.5 >= 5 -> FORCE!), 0.5 (cum 6.0 -> timeout).
        graceSystem.stopRetryDelays = [2.0, 2.0, 1.5, 0.5]
        graceSystem.retryForceGraceSeconds = 5.0
        let graceHost = makeHost(graceSystem)
        await graceHost.start(graceURL)
        let graceID = try #require(graceHost.runningInstance(for: "triggers")?.identity)
        graceSystem.livenessOverrideByPID[101] = .unknown
        await graceHost.setEnabled(false, identifier: "triggers")
        for _ in 0 ..< 400 where graceHost.modules[graceURL]?.state != .stopUnresolved(graceID) {
            await Task.yield()
        }
        await graceHost.setEnabled(true, identifier: "triggers")
        graceSystem.livenessOverrideByPID[101] = .alive

        // 2a. Refused polite quit NEVER sets retryAcceptedQuitAt and NEVER escalates to forceTerminate!
        graceSystem.failTerminatePIDs.insert(101)
        graceSystem.stopRetryWaits = []
        await graceHost.retryUnresolvedStop(identifier: "triggers", identity: graceID)
        for _ in 0 ..< 400 where graceSystem.stopRetryWaits.count < 4 {
            await Task.yield()
        }
        for _ in 0 ..< 400 {
            if case .stopUnresolved = graceHost.slots["triggers"]?.slot { break }
            await Task.yield()
        }
        #expect(graceSystem.terminated.isEmpty)
        #expect(graceSystem.forceTerminated.isEmpty, "Refused polite quit must NEVER set retryAcceptedQuitAt or escalate to forceTerminate")

        // 2b. Accepted polite quit + >= 5 s monotonic grace escalates to forceTerminate; < 5 s ticks do NOT!
        graceSystem.failTerminatePIDs.remove(101)
        graceSystem.stopRetryWaits = []
        var forceCountAtTick: [Int] = []
        graceSystem.onStopRetryWait = { _ in
            forceCountAtTick.append(graceSystem.forceTerminated.count)
        }
        await graceHost.retryUnresolvedStop(identifier: "triggers", identity: graceID)
        for _ in 0 ..< 400 where graceSystem.forceTerminated.isEmpty {
            await Task.yield()
        }
        #expect(graceSystem.terminated == [101], "Explicit Retry Stop must send polite quit first")
        #expect(forceCountAtTick.count >= 3)
        #expect(forceCountAtTick.prefix(2).allSatisfy { $0 == 0 }, "Must NOT forceTerminate before 5 s grace elapses")
        #expect(graceSystem.forceTerminated == [101], "Explicit Retry Stop must escalate to forceTerminate once >= 5 s passes after accepted polite quit")
        #expect(graceHost.isEnabled("triggers"), "Retry Stop must NEVER change enabledIdentifiers")

        // 2c. Also verify default schedule [0.1, 0.25, 0.5, 1.0, 2.0] (sum 3.85 < 5.0) extends past 5 s grace and forces cleanly!
        let defaultSchedSystem = FakeSystem()
        let defaultSchedURL = defaultSchedSystem.addModule("widgets")
        defaultSchedSystem.instantStopRetries = true
        defaultSchedSystem.stopRetryDelays = [0.1, 0.25, 0.5, 1.0, 2.0]
        defaultSchedSystem.retryForceGraceSeconds = 5.0
        let defaultSchedHost = makeHost(defaultSchedSystem)
        await defaultSchedHost.start(defaultSchedURL)
        let defaultID = try #require(defaultSchedHost.runningInstance(for: "widgets")?.identity)
        defaultSchedSystem.livenessOverrideByPID[101] = .unknown
        await defaultSchedHost.setEnabled(false, identifier: "widgets")
        for _ in 0 ..< 400 where defaultSchedHost.modules[defaultSchedURL]?.state != .stopUnresolved(defaultID) {
            await Task.yield()
        }
        defaultSchedSystem.livenessOverrideByPID[101] = .alive
        await defaultSchedHost.retryUnresolvedStop(identifier: "widgets", identity: defaultID)
        for _ in 0 ..< 400 where defaultSchedSystem.forceTerminated.isEmpty {
            await Task.yield()
        }
        #expect(defaultSchedSystem.terminated == [101])
        #expect(defaultSchedSystem.forceTerminated == [101], "Default production stopRetryDelays schedule must extend past 5 s grace cleanly")

        // 4. R7-05b: Ordinary Disable (stopRequested) on .stopUnresolved NEVER escalates even past 5 s!
        let ordSystem = FakeSystem()
        let ordURL = ordSystem.addModule("widgets")
        ordSystem.instantStopRetries = true
        ordSystem.stopRetryDelays = [3.0, 3.0]
        ordSystem.retryForceGraceSeconds = 5.0
        let ordHost = makeHost(ordSystem)
        await ordHost.start(ordURL)
        let ordID = try #require(ordHost.runningInstance(for: "widgets")?.identity)
        await ordHost.setEnabled(false, identifier: "widgets")
        for _ in 0 ..< 200 where ordHost.modules[ordURL]?.state != .stopUnresolved(ordID) {
            await Task.yield()
        }
        #expect(ordSystem.terminated == [101])
        #expect(ordSystem.forceTerminated.isEmpty)
        // Second Disable on .stopUnresolved keeps .stopUnresolved, preserves quitSentAt (no duplicate quit!), and NEVER forces!
        await ordHost.setEnabled(false, identifier: "widgets")
        for _ in 0 ..< 200 where ordSystem.stopRetryWaits.count < 4 {
            await Task.yield()
        }
        #expect(ordHost.modules[ordURL]?.state == .stopUnresolved(ordID))
        #expect(ordSystem.terminated == [101], "Preserved monotonic quitSentAt prevents duplicate polite quit on automatic Disable")
        #expect(ordSystem.forceTerminated.isEmpty, "Ordinary Disable on .stopUnresolved must NEVER escalate to forceTerminate")

        // Shutdown with existing quitSentAt != nil does NOT send another polite quit (Amendment 4)!
        ordHost.stopAll()
        #expect(ordSystem.terminated == [101], "Shutdown must respect quitSentAt and not re-send polite quit")

        // 5. R7-03 & R7-27: Start on untrusted disk never overwrites .stopUnresolved; removed bundle projects .stopUnresolved;
        //    setEnabled(false) during stopping/stopUnresolved clears pendingStart!
        let remSystem = FakeSystem()
        let remURL = remSystem.addModule("triggers")
        remSystem.instantStopRetries = true
        remSystem.stopRetryDelays = [0.001, 0.001]
        let remHost = makeHost(remSystem)
        await remHost.start(remURL)
        let remID = try #require(remHost.runningInstance(for: "triggers")?.identity)
        remSystem.livenessOverrideByPID[101] = .unknown
        await remHost.setEnabled(false, identifier: "triggers")
        for _ in 0 ..< 200 where remHost.modules[remURL]?.state != .stopUnresolved(remID) {
            await Task.yield()
        }
        // Disk tampered to untrusted + Start attempted -> must NOT overwrite .stopUnresolved with .refused(.untrusted)!
        remSystem.teams[remURL] = "EVIL"
        remHost.refresh()
        await remHost.setEnabled(true, identifier: "triggers")
        #expect(remHost.modules[remURL]?.state == .stopUnresolved(remID))
        // Bundle completely removed from disk -> frozen .stopUnresolved row stays projected with diskBundleChanged!
        remSystem.bundles = []
        remHost.refresh()
        #expect(remHost.modules[remURL]?.state == .stopUnresolved(remID))
        #expect(remHost.modules[remURL]?.diskBundleChanged == true)
        #expect(remHost.url(ofModule: "triggers") == remURL)
        // Re-adding valid bundle + foreground Open (pendingStart.foreground is set) then Disable clears pendingStart so exact exit does NOT launch!
        remSystem.bundles = [remURL]
        remSystem.teams[remURL] = "TEAM"
        remHost.refresh()
        #expect(remHost.modules[remURL]?.state == .stopUnresolved(remID))
        await remHost.openWindow(of: .triggers)
        let retryHeld = TestGate()
        remSystem.stopRetryTestGate = retryHeld
        await remHost.setEnabled(false, identifier: "triggers")
        if case let .stopping(stopping) = remHost.slots["triggers"]?.slot {
            #expect(stopping.pendingStart == nil, "Disable clears the foreground handover before testing the enabled switch at exit")
        } else {
            Issue.record("Expected a held stop before the predecessor exits")
        }
        retryHeld.open()
        remSystem.livenessOverrideByPID.removeValue(forKey: 101)
        remSystem.exit(101)
        for _ in 0 ..< 200 {
            if remHost.ownsIdentityInAnySlot(remID) == nil, remSystem.launchesBegun > 1 { break }
            await Task.yield()
        }
        try? await Task.sleep(for: .milliseconds(25))
        #expect(remHost.ownsIdentityInAnySlot(remID) == nil)
        #expect(remSystem.launchesBegun == 1, "Disable during stopUnresolved must clear pendingStart even when showingWindow was requested")
        #expect(remSystem.launched == [remURL], "Disable during stopUnresolved must clear pendingStart even when showingWindow was requested")
        #expect(remHost.modules[remURL]?.state == .stopped)

        // 6. R7-28: StoppingState.exitOutcome preserves .refused(.untrusted) across stopping -> idle without auto-handover!
        let refSystem = FakeSystem()
        let refURL = refSystem.addModule("widgets")
        refSystem.verifyProcessOverride = { _, _, _, _ in .untrusted(reason: "tampered") }
        let refHost = makeHost(refSystem)
        await refHost.start(refURL)
        #expect(refSystem.terminated == [101])
        let refID = ModuleHost.ProcessIdentity(pid: 101, startTime: 1_010_000)
        refSystem.exit(101)
        for _ in 0 ..< 200 where refHost.ownsIdentityInAnySlot(refID) != nil {
            await Task.yield()
        }
        #expect(refHost.modules[refURL]?.state == .refused(.untrusted))
        #expect(refSystem.launched == [refURL], "No auto-handover after trust refusal")
    }

    // MARK: Amendment 5 — Frozen Active Slot Identity, Precedence, In-Place Role Change & Cards Dedup (R7-16, R7-17)

    @Test("Amendment 5: active verified slot beats earlier launchable sibling; in-place role change cannot hijack slot; synthetic cards deduplicate")
    func frozenSlotIdentityRefreshPrecedenceInPlaceRoleChangeAndCardsDedup() async throws {
        // 1. R7-16: Earlier same-team LAUNCHABLE sibling does NOT displace active verified running slot!
        let sibSystem = FakeSystem()
        let runningURL = sibSystem.addModule("automation")
        let sibHost = makeHost(sibSystem)
        await sibHost.start(runningURL)
        #expect(sibHost.modules[runningURL]?.state == .running(101))

        let earlierLaunchable = URL(filePath: "/Modules/00-sibling-automation.app")
        sibSystem.bundles.insert(earlierLaunchable, at: 0)
        sibSystem.infos[earlierLaunchable] = sibSystem.infos[runningURL]
        sibSystem.teams[earlierLaunchable] = "TEAM"
        sibHost.refresh()

        #expect(sibHost.modules[runningURL]?.state == .running(101))
        #expect(sibHost.modules[runningURL]?.notice == nil)
        #expect(sibHost.modules[runningURL]?.diskBundleChanged == false)
        #expect(sibHost.modules[earlierLaunchable] == nil)
        #expect(sibSystem.terminated.isEmpty, "Active verified slot (priority 3) must beat earlier same-team launchable sibling (priority 1)")

        // 2. Amendment 5: In-place manifest role change at active URL U from "triggers" to "widgets"
        //    keeps frozen "triggers" row with .diskBundleChanged, withholds "widgets" while "triggers" is active,
        //    refuses "triggers" reopen, and exposes "widgets" cleanly ONLY after "triggers" exits + refresh!
        let swapSystem = FakeSystem()
        let activeURL = swapSystem.addModule("triggers")
        let swapHost = makeHost(swapSystem)
        await swapHost.start(activeURL)
        #expect(swapHost.modules[activeURL]?.state == .running(101))

        swapSystem.infos[activeURL]?[ModuleManifest.identifierKey] = "widgets"
        swapSystem.infos[activeURL]?["CFBundleIdentifier"] = "com.thaw.module.widgets"
        swapSystem.infos[activeURL]?["CFBundleName"] = "Rebrab Widgets"
        swapHost.refresh()

        #expect(swapHost.modules[activeURL]?.manifest?.identifier == "triggers", "Frozen active manifest stays 'triggers'")
        #expect(swapHost.modules[activeURL]?.state == .running(101))
        #expect(swapHost.modules[activeURL]?.diskBundleChanged == true)
        #expect(swapHost.url(ofModule: "triggers") == activeURL)
        #expect(swapHost.url(ofModule: "widgets") == nil, "In-place role change at active U must NOT admit 'widgets' while 'triggers' is active")

        // Attempting Open… on frozen "triggers" sees changed manifest on disk and refuses reopen while keeping diskBundleChanged (Sol S2)!
        await swapHost.openWindow(of: .triggers)
        #expect(swapSystem.reopenEventsSent.isEmpty)
        #expect(swapHost.modules[activeURL]?.notice == .reopenRefused(.untrusted))
        #expect(swapHost.modules[activeURL]?.diskBundleChanged == true)

        // Disabling "widgets" must NOT touch running "triggers"; disabling "triggers" stops 101 cleanly!
        await swapHost.setEnabled(false, identifier: "widgets")
        #expect(swapSystem.terminated.isEmpty)
        await swapHost.setEnabled(false, identifier: "triggers")
        #expect(swapSystem.terminated == [101])
        swapSystem.exit(101)
        for _ in 0 ..< 100 where swapHost.modules[activeURL]?.manifest?.identifier != "widgets" {
            await Task.yield()
        }
        // Carbon 5: returning a withheld in-place role-changed slot to idle re-runs refresh projection automatically!
        #expect(swapHost.modules[activeURL]?.manifest?.identifier == "widgets")
        #expect(swapHost.modules[activeURL]?.state == .idle)
        #expect(swapHost.url(ofModule: "widgets") == activeURL)

        // 3. R7-17: ModulesSettingsPane.moduleCards deduplicates synthetic multi-URL duplicate-identifier input deterministically.
        //    Place the winning Active entry at urlA (sorted FIRST) and the losing Older entry at urlB (sorted SECOND)!
        let urlA = URL(filePath: "/Modules/a.app")
        let urlB = URL(filePath: "/Modules/b.app")
        let id = ModuleHost.ProcessIdentity(pid: 202, startTime: 2_020_000)
        let synthetic: [URL: ModuleHost.Module] = [
            urlA: ModuleHost.Module(
                manifest: ModuleManifest(identifier: "widgets", name: "Active", bundleIdentifier: "com.thaw.module.widgets", version: "1", minimumAPIVersion: 1),
                verdict: .launch,
                state: .stopUnresolved(id),
                diskBundleChanged: true
            ),
            urlB: ModuleHost.Module(
                manifest: ModuleManifest(identifier: "widgets", name: "Older", bundleIdentifier: "com.thaw.module.widgets", version: "1", minimumAPIVersion: 1),
                verdict: .launch,
                state: .idle
            ),
        ]
        let cards = ModulesSettingsPane.moduleCards(from: synthetic)
        #expect(cards.map(\.id) == ["widgets"])
        #expect(cards.first?.name == "Active")
        #expect(cards.first?.summary.contains("Couldn't stop cleanly") == true)
        #expect(cards.first?.summary.contains("changed") == true)
    }

    // MARK: Amendment 2 & 7 — Ownership Boundaries, Stale Tokens & Scripts Readiness Reset (R7-14, R7-15, R7-22..R7-26, R7-29)

    @Test("Amendment 7: cross-slot identity collision, forceTerminate guards, stale tokens across all phases, and Scripts readiness reset")
    func ownershipCollisionsForceTerminateGuardsStaleTokensAndScriptsReset() async throws {
        // 1. R7-15: Cross-slot ownsIdentityInAnySlot collision rejects a launch returning another slot's (pid, startTime)
        //    across running, stopping, and stopUnresolved!
        let colSystem = FakeSystem()
        let triggersURL = colSystem.addModule("triggers")
        let widgetsURL = colSystem.addModule("widgets")
        colSystem.fixedPID = 101
        colSystem.nextStartTimes = [7_770_000, 7_770_000]
        let colHost = makeHost(colSystem)
        await colHost.start(triggersURL)
        #expect(colHost.modules[triggersURL]?.state == .running(101))

        await colHost.start(widgetsURL)
        #expect(colHost.modules[widgetsURL]?.state == .refused(.untrusted))
        #expect(colHost.modules[widgetsURL]?.notice == .unownedLaunchReturned(pid: 101))
        #expect(colHost.modules[triggersURL]?.state == .running(101), "Colliding launch must NOT disturb Triggers' running slot")
        #expect(colSystem.terminated.isEmpty, "Colliding launch must NEVER terminate Triggers' process")

        // 2. R7-29a & R7-29b: requestForceTermination enforces ownership AND fresh .alive liveness independently!
        let forceCalls = OSAllocatedUnfairLock(initialState: 0)
        let url = URL(filePath: "/Modules/widgets.app")
        let unknownForce = ModuleHost.LaunchedProcess(
            pid: 601,
            bundleIdentifier: "com.thaw.module.widgets",
            bundleURL: url,
            ownerURL: url,
            ownerIdentifier: "widgets",
            startTime: 6_010_000,
            ownership: .unknown,
            application: UInt64(601),
            lookup: { 601 },
            matches: { $0 == $1 },
            terminate: { _ in false },
            forceTerminate: { _ in forceCalls.withLock { $0 += 1 }; return true },
            liveness: { .alive }
        )
        let unknownLivenessForce = ModuleHost.LaunchedProcess(
            pid: 602,
            bundleIdentifier: "com.thaw.module.widgets",
            bundleURL: url,
            ownerURL: url,
            ownerIdentifier: "widgets",
            startTime: 6_020_000,
            ownership: .positivelyAttributed,
            application: UInt64(602),
            lookup: { 602 },
            matches: { $0 == $1 },
            terminate: { _ in false },
            forceTerminate: { _ in forceCalls.withLock { $0 += 1 }; return true },
            liveness: { .unknown }
        )
        let assertions = OSAllocatedUnfairLock<[String]>(initialState: [])
        do {
            #if DEBUG
            let oldHook = ModuleHost.ownershipAssertionFailureHook.withLock { hook in
                let prev = hook
                hook = ModuleHost.OwnershipAssertionFailureHook { msg in assertions.withLock { $0.append(msg) } }
                return prev
            }
            defer { ModuleHost.ownershipAssertionFailureHook.withLock { $0 = oldHook } }
            #endif
            #expect(!unknownForce.requestForceTermination())
            #expect(!unknownLivenessForce.requestForceTermination())
        }
        #expect(forceCalls.withLock { $0 } == 0, "requestForceTermination must never invoke forceTerminate on unknown ownership or unknown liveness")

        // 3. R7-23, R7-24, R7-25, R7-26: Stale tokens with otherwise VALID live state & identity are ignored!
        // 3a. R7-23 (stale preflightCompleted / launchReturned / launchCallerTimedOut during active .launching):
        let tokSystem = FakeSystem()
        let tokURL = tokSystem.addModule("widgets")
        let (preflightGate, releasePreflight) = AsyncStream<Void>.makeStream()
        tokSystem.verifyBundleOverride = { url in
            for await _ in preflightGate {}
            let manifest = await MainActor.run { tokSystem.infos[url].flatMap(ModuleManifest.init(infoDictionary:)) }
            return ModuleHost.PreLaunchBundleCheck(manifest: manifest, verdict: .launch, teamID: "TEAM", canonicalURL: url)
        }
        let tokHost = makeHost(tokSystem)
        let preTask = Task { await tokHost.start(tokURL) }
        while tokSystem.preLaunchChecks.isEmpty { await Task.yield() }

        // Deliver a STALE opToken = 999_999 preflight refusal & timeout while real opToken is in .preflighting!
        tokHost.transition("widgets", on: .preflightCompleted(opToken: 999_999, check: ModuleHost.PreLaunchBundleCheck(manifest: nil, verdict: .untrusted, teamID: nil)))
        tokHost.transition("widgets", on: .launchCallerTimedOut(opToken: 999_999))
        #expect(tokHost.modules[tokURL]?.state == .idle, "Stale opToken must NOT fail or cancel active preflight")
        tokSystem.verifyBundleOverride = nil
        releasePreflight.finish()
        await preTask.value
        #expect(tokHost.modules[tokURL]?.state == .running(101))

        // 3b. R7-26 (stale reopenPreflightCompleted & reopenTimedOut during active pendingReopen):
        let (reopenGate, releaseReopen) = AsyncStream<Void>.makeStream()
        tokSystem.verifyBundleOverride = { url in
            for await _ in reopenGate {}
            let manifest = await MainActor.run { tokSystem.infos[url].flatMap(ModuleManifest.init(infoDictionary:)) }
            return ModuleHost.PreLaunchBundleCheck(manifest: manifest, verdict: .launch, teamID: "TEAM", canonicalURL: url)
        }
        let liveID = try #require(tokHost.runningInstance(for: "widgets")?.identity)
        let openTask = Task { await tokHost.openWindow(of: .widgets) }
        while tokSystem.preLaunchChecks.count < 2 { await Task.yield() }
        tokHost.transition("widgets", on: .reopenPreflightCompleted(opToken: 999_999, identity: liveID, check: ModuleHost.PreLaunchBundleCheck(manifest: nil, verdict: .untrusted, teamID: nil)))
        tokHost.transition("widgets", on: .reopenTimedOut(opToken: 999_999, identity: liveID))
        #expect(tokHost.modules[tokURL]?.notice == nil, "Stale reopen opToken must NOT refuse or time out active reopen")
        tokSystem.verifyBundleOverride = nil
        releaseReopen.finish()
        await openTask.value
        #expect(tokSystem.reopenEventsSent == [101])

        // 3c. R7-24 (stale stopTick & stopTimedOut during active .stopping):
        let (stopGate, releaseStop) = AsyncStream<Void>.makeStream()
        tokSystem.stopRetryGate = stopGate
        tokSystem.livenessOverrideByPID[101] = .alive
        await tokHost.setEnabled(false, identifier: "widgets")
        tokHost.transition("widgets", on: .stopTimedOut(stopToken: 999_999, phase: .automatic, identity: liveID))
        tokHost.transition("widgets", on: .stopTick(stopToken: 999_999, phase: .automatic, identity: liveID))
        #expect(tokHost.modules[tokURL]?.state == .stopped, "Stale stopToken must NOT push active stopping into .stopUnresolved")
        tokSystem.livenessOverrideByPID.removeValue(forKey: 101)
        tokSystem.exit(101)
        releaseStop.finish()
        for _ in 0 ..< 100 where tokHost.ownsIdentityInAnySlot(liveID) != nil {
            await Task.yield()
        }

        // 3d. R7-25 (stale restartTimerFired during active .restarting):
        let rstSystem = FakeSystem()
        let rstURL = rstSystem.addModule("triggers")
        let (waitGate, releaseWait) = AsyncStream<Void>.makeStream()
        rstSystem.waitGate = waitGate
        let rstHost = makeHost(rstSystem)
        await rstHost.start(rstURL)
        rstSystem.exit(101)
        while rstSystem.waits.isEmpty { await Task.yield() }
        #expect(rstHost.modules[rstURL]?.state == .restarting)
        rstHost.transition("triggers", on: .restartTimerFired(opToken: 999_999))
        #expect(rstHost.modules[rstURL]?.state == .restarting, "Stale restartTimerFired opToken must leave slot in .restarting")
        #expect(rstSystem.launchesBegun == 1, "Stale restartTimerFired opToken must NOT trigger a launch")
        rstSystem.waitGate = nil
        releaseWait.finish()
        for _ in 0 ..< 200 where rstHost.modules[rstURL]?.state != .running(102) {
            await Task.yield()
        }
        #expect(rstHost.modules[rstURL]?.state == .running(102))

        // 4. R7-22: Scripts readiness resets via reportQuit on every transition out of .running!
        let scriptsSystem = FakeSystem()
        let scriptsURL = scriptsSystem.addModule("automation")
        let scriptsHost = makeHost(scriptsSystem)
        var quitBundleIDs: [String] = []
        scriptsHost.onModuleQuit = { quitBundleIDs.append($0) }
        await scriptsHost.start(scriptsURL)
        #expect(scriptsHost.modules[scriptsURL]?.state == .running(101))
        await scriptsHost.setEnabled(false, identifier: "automation")
        #expect(quitBundleIDs == ["com.thaw.module.automation"])
        #expect(scriptsSystem.scriptsBacklogEnabled.last == false)
    }
}
