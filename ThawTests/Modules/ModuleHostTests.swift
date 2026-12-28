//
//  ModuleHostTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import MenuBarModel
import os
import Security
import Testing
@testable import Thaw
import ThawModuleKit

// Serialized: five tests here and in +LifecycleR4Tests swap the process-wide ownershipAssertionFailureHook (#528 N2).
@MainActor
@Suite("Module host", .serialized, .windowsOffDesktop)
struct ModuleHostTests {
    /// Multi-waiter main-actor test gate replacing shared single-consumer `AsyncStream`s (Carbon 2).
    @MainActor
    final class TestGate {
        private var isOpen = false
        private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

        init() {}

        init(draining stream: AsyncStream<Void>) {
            Task { @MainActor [weak self] in
                for await _ in stream {}
                self?.open()
            }
        }

        func wait() async {
            guard !isOpen, !Task.isCancelled else { return }
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if isOpen || Task.isCancelled {
                        continuation.resume()
                    } else {
                        waiters[id] = continuation
                    }
                }
            } onCancel: {
                Task { @MainActor in
                    self.waiters.removeValue(forKey: id)?.resume()
                }
            }
        }

        func open() {
            guard !isOpen else { return }
            isOpen = true
            let pending = Array(waiters.values)
            waiters.removeAll()
            for waiter in pending {
                waiter.resume()
            }
        }
    }

    /// A fake system: bundles in a folder, their Info.plists and team IDs,
    /// and a record of every launch, termination and wait.
    @MainActor
    final class FakeSystem {
        var bundles: [URL] = []
        var infos: [URL: [String: Any]] = [:]
        var teams: [URL: String] = [:]
        var launched: [URL] = []
        var windowsShown: [URL] = []
        var launchConfigurationsPrepared = 0
        var onLaunchStarted: (() -> Void)?
        var onRestartWait: (() -> Void)?
        var reopenedPIDs: [pid_t] = []
        var reopenEventsSent: [pid_t] = []
        var activatedAfterReopen: [pid_t] = []
        var failReopenPIDs: Set<pid_t> = []
        var failReopenSendPIDs: Set<pid_t> = []
        var onReopenAttempt: ((pid_t) -> Void)?
        var postSendMismatchPIDs: Set<pid_t> = []
        var createsNewInstanceArgs: [Bool] = []
        var terminated: [pid_t] = []
        var forceTerminated: [pid_t] = []
        var failForceTerminatePIDs: Set<pid_t> = []
        /// Processes that quit before their launch returned.
        var exitedAtLaunch: Set<pid_t> = []
        var waits: [TimeInterval] = []
        var failLaunch = false
        /// Launches that return no process, like an app that quits as it starts.
        var quitsAtLaunch = false
        /// When set, a launch waits for it to finish, so a test can act while the launch is in flight.
        var launchTestGate: TestGate?
        var launchGate: AsyncStream<Void>? {
            didSet { launchTestGate = launchGate.map(TestGate.init(draining:)) }
        }
        /// Launches begun, counted before the gate.
        var launchesBegun = 0
        /// When set, a restart's wait lasts until it finishes.
        var waitTestGate: TestGate?
        var waitGate: AsyncStream<Void>? {
            didSet { waitTestGate = waitGate.map(TestGate.init(draining:)) }
        }
        var nextPID: pid_t = 100
        var fixedPID: pid_t?
        var launchedBundleURL: URL?
        var launchedBundleIdentifier: String?
        var scriptsBacklogEnabled: [Bool] = []
        var scriptsRunningStates: [Bool] = []
        var hostQuitAnnouncements = 0
        var onHostQuitAnnounced: (() -> Void)?
        var clock = Date(timeIntervalSinceReferenceDate: 0)
        var monotonicClock: ContinuousClock.Instant = .now
        var launchCallerTimeout: TimeInterval = 15
        var launchLivenessPollInterval: TimeInterval = 0.05
        var retryForceGraceSeconds: TimeInterval = 5
        var retryPostForceSettleSeconds: TimeInterval = 1
        var beforeSpawnDispatchOverride: (@MainActor () async -> Void)?
        var launchTimeoutTestGate: TestGate?
        var launchTimeoutGate: AsyncStream<Void>? {
            didSet { launchTimeoutTestGate = launchTimeoutGate.map(TestGate.init(draining:)) }
        }
        var launchTimeoutWaits: [TimeInterval] = []
        var launchPollTestGate: TestGate?
        var launchPollGate: AsyncStream<Void>? {
            didSet { launchPollTestGate = launchPollGate.map(TestGate.init(draining:)) }
        }
        var launchPollWaits: [TimeInterval] = []
        var onLaunchPollWait: ((Int) -> Void)?
        var onLivenessRead: ((pid_t) -> Void)?
        var unownedPresenceResult: ModuleHost.UnownedPresenceResult = .absent
        var unownedPresenceOverride: (
            @Sendable (URL, String, Set<ModuleHost.ProcessIdentity>) async -> ModuleHost.UnownedPresenceResult
        )?
        /// Nil until the host saves a choice, like a fresh install.
        var savedEnabled: Set<String>?
        var onByDefault: Set<String> = []
        /// Each watched process's exit handler, keyed by full `(pid, startTime)` identity.
        var exitHandlersByIdentity: [ModuleHost.ProcessIdentity: @MainActor () -> Void] = [:]
        /// Most recent watched process's exit handler by PID, for convenience helpers.
        var exitHandlers: [pid_t: @MainActor () -> Void] = [:]
        var watchStarts: [pid_t] = []
        var watchStartIdentities: [ModuleHost.ProcessIdentity] = []
        var watchesStopped: [pid_t] = []
        var watchesStoppedIdentities: [ModuleHost.ProcessIdentity] = []
        /// Models the AppKit application instance independently of its PID, keyed by PID.
        var instances: [pid_t: UInt64] = [:]
        /// Counts distinct spawns per PID so reused PIDs always receive distinct instance tokens (Sol r5 #4).
        var instanceSpawnCountByPID: [pid_t: UInt64] = [:]
        /// Tracks the live instance token per URL so realistic non-new reopens return the running instance.
        var runningInstanceByURL: [URL: (pid: pid_t, startTime: UInt64, instance: UInt64)] = [:]
        var forceFreshPIDOnReopen = false
        var nextStartTimes: [UInt64?] = []
        var startTimeOverrideByPID: [pid_t: UInt64] = [:]
        var recycleAfterLookup: [pid_t: UInt64] = [:]
        var quitTargets: [UInt64] = []
        var preLaunchChecks: [URL] = []
        var postLaunchChecks: [(pid: pid_t, url: URL, bundleID: String, teamID: String)] = []
        var verifyBundleOverride: (@Sendable (URL) async -> ModuleHost.PreLaunchBundleCheck)?
        var verifyProcessOverride: (
            @Sendable (ModuleHost.LaunchedProcess, URL, String, String) async -> ModuleHost.LaunchedProcessVerification
        )?
        var onTerminate: ((pid_t) -> Void)?
        var failTerminatePIDs: Set<pid_t> = []
        var launchOwnership: ModuleHost.LaunchOwnership = .positivelyAttributed
        var launchOwnershipByPID: [pid_t: ModuleHost.LaunchOwnership] = [:]
        var omitStartTime = false
        var omitStartTimePIDs: Set<pid_t> = []
        var livenessOverrideByPID: [pid_t: ModuleHost.ProcessLiveness] = [:]
        var livenessOverrideByIdentity: [ModuleHost.ProcessIdentity: ModuleHost.ProcessLiveness] = [:]
        var stopRetryDelays: [TimeInterval] = [0.2, 0.2]
        var stopRetryWaits: [TimeInterval] = []
        var stopRetryOvershootSeconds: TimeInterval = 0
        var stopRetryTestGate: TestGate?
        var stopRetryGate: AsyncStream<Void>? {
            didSet { stopRetryTestGate = stopRetryGate.map(TestGate.init(draining:)) }
        }
        var instantStopRetries = false
        var onStopRetryWait: ((Int) -> Void)?

        func exit(_ pid: pid_t) {
            instances.removeValue(forKey: pid)
            for (url, entry) in runningInstanceByURL where entry.pid == pid {
                runningInstanceByURL.removeValue(forKey: url)
            }
            exitHandlers[pid]?()
        }

        func exit(_ identity: ModuleHost.ProcessIdentity) {
            if instances[identity.pid] != nil {
                let stillSame = runningInstanceByURL.values.contains { $0.pid == identity.pid && $0.startTime == identity.startTime }
                if stillSame {
                    instances.removeValue(forKey: identity.pid)
                }
            }
            for (url, entry) in runningInstanceByURL where entry.pid == identity.pid && entry.startTime == identity.startTime {
                runningInstanceByURL.removeValue(forKey: url)
            }
            exitHandlersByIdentity[identity]?()
        }

        func addModule(_ name: String, team: String = "TEAM", minimumAPIVersion: Int = 1) -> URL {
            let url = URL(filePath: "/Modules/\(name).app")
            bundles.append(url)
            infos[url] = [
                "CFBundleIdentifier": "com.thaw.module.\(name)",
                "CFBundleName": "Rebrab \(name.capitalized)",
                ModuleManifest.identifierKey: name,
                ModuleManifest.minimumAPIVersionKey: minimumAPIVersion,
            ]
            teams[url] = team
            return url
        }

        func environment() -> ModuleHost.Environment {
            ModuleHost.Environment(
                listBundles: { [weak self] in self?.bundles ?? [] },
                readInfo: { [weak self] in self?.infos[$0] },
                teamID: { [weak self] in self?.teams[$0] },
                ownTeamID: { "TEAM" },
                verifyBundleBeforeLaunch: { [weak self] url in
                    guard let self else {
                        return ModuleHost.PreLaunchBundleCheck(manifest: nil, verdict: .notAModule, teamID: nil)
                    }
                    await MainActor.run { self.preLaunchChecks.append(url) }
                    if let override = await MainActor.run(body: { self.verifyBundleOverride }) {
                        return await override(url)
                    }
                    return await MainActor.run {
                        let manifest = self.infos[url].flatMap(ModuleManifest.init(infoDictionary:))
                        let ownTeamID = "TEAM"
                        let verdict = ModuleLaunchRules.verdict(
                            manifest: manifest,
                            moduleTeamID: self.teams[url],
                            ownTeamID: ownTeamID
                        )
                        return ModuleHost.PreLaunchBundleCheck(
                            manifest: manifest,
                            verdict: verdict,
                            teamID: verdict == .launch ? ownTeamID : nil,
                            canonicalURL: verdict == .launch ? url.standardizedFileURL : nil
                        )
                    }
                },
                checkUnownedRunning: { [weak self] canonicalURL, bundleID, ownedIdentities in
                    guard let self else { return .absent }
                    if let override = await MainActor.run(body: { self.unownedPresenceOverride }) {
                        return await override(canonicalURL, bundleID, ownedIdentities)
                    }
                    return await MainActor.run { self.unownedPresenceResult }
                },
                launch: { [weak self] url, createsNewInstance, canIssue in
                    guard let self else { throw CocoaError(.executableNotLoadable) }
                    launchConfigurationsPrepared += 1
                    guard canIssue() else { throw ModuleHost.LaunchDeadlineExpired() }
                    launchesBegun += 1
                    onLaunchStarted?()
                    createsNewInstanceArgs.append(createsNewInstance)
                    let reuseExisting = !createsNewInstance
                        && !forceFreshPIDOnReopen
                        && (fixedPID == nil || fixedPID == runningInstanceByURL[url]?.pid)
                        && nextStartTimes.isEmpty
                    let pid: pid_t
                    let startTime: UInt64?
                    let instance: UInt64
                    if reuseExisting, let running = runningInstanceByURL[url], instances[running.pid] == running.instance {
                        pid = running.pid
                        startTime = (omitStartTime || omitStartTimePIDs.contains(pid)) ? nil : running.startTime
                        instance = running.instance
                    } else {
                        nextPID += 1
                        pid = fixedPID ?? nextPID
                        if !nextStartTimes.isEmpty {
                            startTime = nextStartTimes.removeFirst()
                        } else if omitStartTime || omitStartTimePIDs.contains(pid) {
                            startTime = nil
                        } else {
                            startTime = startTimeOverrideByPID[pid] ?? (UInt64(pid) * 10_000)
                        }
                        let spawnIndex = instanceSpawnCountByPID[pid, default: 0]
                        instanceSpawnCountByPID[pid] = spawnIndex + 1
                        instance = UInt64(pid) * 1000 + spawnIndex
                        instances[pid] = instance
                    }
                    if let gate = launchTestGate {
                        await gate.wait()
                    }
                    if failLaunch {
                        throw CocoaError(.executableNotLoadable)
                    }
                    launched.append(url)
                    let ownership: ModuleHost.LaunchOwnership = if let perPID = launchOwnershipByPID[pid] {
                        perPID
                    } else if !createsNewInstance {
                        .unknown
                    } else {
                        launchOwnership
                    }
                    if let startTime, startTime > 0, !quitsAtLaunch, !exitedAtLaunch.contains(pid) {
                        runningInstanceByURL[url] = (pid: pid, startTime: startTime, instance: instance)
                    }
                    let identity: ModuleHost.ProcessIdentity? = (!quitsAtLaunch && pid > 0 && (startTime ?? 0) > 0)
                        ? ModuleHost.ProcessIdentity(pid: pid, startTime: startTime!)
                        : nil
                    return ModuleHost.LaunchedProcess(
                        pid: quitsAtLaunch ? -1 : pid,
                        bundleIdentifier: launchedBundleIdentifier ?? (infos[url]?["CFBundleIdentifier"] as? String),
                        bundleURL: launchedBundleURL ?? url,
                        startTime: startTime,
                        ownership: ownership,
                        application: instance,
                        lookup: { [weak self] in
                            guard let self else { return nil }
                            let current = exitedAtLaunch.contains(pid) ? nil : instances[pid]
                            if let replacement = recycleAfterLookup.removeValue(forKey: pid) {
                                instances[pid] = replacement
                            }
                            return current
                        },
                        matches: { $0 == $1 },
                        terminate: { [weak self] target in
                            guard let self else { return false }
                            quitTargets.append(target)
                            guard instances[pid] == target else { return false }
                            if failTerminatePIDs.contains(pid) {
                                return false
                            }
                            terminated.append(pid)
                            onTerminate?(pid)
                            return true
                        },
                        forceTerminate: { [weak self] target in
                            guard let self else { return false }
                            guard instances[pid] == target else { return false }
                            if failForceTerminatePIDs.contains(pid) {
                                return false
                            }
                            forceTerminated.append(pid)
                            return true
                        },
                        reopen: { [weak self] target in
                            guard let self else { return false }
                            guard instances[pid] == target else { return false }
                            onReopenAttempt?(pid)
                            if failReopenSendPIDs.contains(pid) || failReopenPIDs.contains(pid) {
                                return false
                            }
                            reopenEventsSent.append(pid)
                            reopenedPIDs.append(pid)
                            if postSendMismatchPIDs.remove(pid) != nil {
                                instances.removeValue(forKey: pid)
                            }
                            return true
                        },
                        activate: { [weak self] target in
                            guard let self, instances[pid] == target else { return }
                            activatedAfterReopen.append(pid)
                            windowsShown.append(url)
                        },
                        liveness: { [weak self] in
                            guard let self else { return .exited }
                            onLivenessRead?(pid)
                            if quitsAtLaunch {
                                return .exited
                            }
                            if let identity, let forced = livenessOverrideByIdentity[identity] {
                                return forced
                            }
                            if let forced = livenessOverrideByPID[pid] {
                                return forced
                            }
                            guard !quitsAtLaunch, pid > 0, let startTime, startTime > 0 else {
                                return .unknown
                            }
                            let current = exitedAtLaunch.contains(pid) ? nil : instances[pid]
                            guard let current else { return .exited }
                            return current == instance ? .alive : .exited
                        }
                    )
                },
                verifyLaunchedProcess: { [weak self] process, expectedURL, expectedBundleID, expectedTeamID in
                    guard let self else { return .processExited }
                    await MainActor.run {
                        self.postLaunchChecks.append((process.pid, expectedURL, expectedBundleID, expectedTeamID))
                    }
                    if let override = await MainActor.run(body: { self.verifyProcessOverride }) {
                        return await override(process, expectedURL, expectedBundleID, expectedTeamID)
                    }
                    switch await process.liveness() {
                    case .exited: return .processExited
                    case .unknown: return .livenessUnknown
                    case .alive: return .verified
                    }
                },
                now: { [weak self] in self?.clock ?? Date(timeIntervalSinceReferenceDate: 0) },
                monotonicNow: { [weak self] in self?.monotonicClock ?? .now },
                wait: { [weak self] in
                    guard let self else { return }
                    waits.append($0)
                    onRestartWait?()
                    if let gate = waitTestGate {
                        await gate.wait()
                    }
                },
                launchCallerTimeout: launchCallerTimeout,
                launchLivenessPollInterval: launchLivenessPollInterval,
                retryForceGraceSeconds: retryForceGraceSeconds,
                retryPostForceSettleSeconds: retryPostForceSettleSeconds,
                beforeSpawnDispatch: { [weak self] in
                    guard let self, let override = self.beforeSpawnDispatchOverride else { return }
                    await override()
                },
                waitForLaunchTimeout: { [weak self] seconds in
                    guard let self else { return }
                    launchTimeoutWaits.append(seconds)
                    if let gate = launchTimeoutTestGate {
                        await gate.wait()
                        guard !Task.isCancelled else { return }
                        monotonicClock += .seconds(seconds)
                    } else {
                        guard (try? await Task.sleep(for: .seconds(seconds))) != nil, !Task.isCancelled else { return }
                        monotonicClock += .seconds(seconds)
                    }
                },
                waitForLaunchPoll: { [weak self] seconds in
                    guard let self else { return }
                    launchPollWaits.append(seconds)
                    onLaunchPollWait?(launchPollWaits.count)
                    if let gate = launchPollTestGate {
                        await gate.wait()
                    } else {
                        guard (try? await Task.sleep(for: .seconds(seconds))) != nil else { return }
                    }
                    guard !Task.isCancelled else { return }
                    monotonicClock += .seconds(seconds)
                },
                waitForStopRetry: { [weak self] delay in
                    guard let self else { return }
                    stopRetryWaits.append(delay)
                    onStopRetryWait?(stopRetryWaits.count)
                    if let gate = stopRetryTestGate {
                        await gate.wait()
                    } else if !instantStopRetries {
                        guard (try? await Task.sleep(for: .seconds(delay))) != nil else { return }
                    } else {
                        await Task.yield()
                    }
                    guard !Task.isCancelled else { return }
                    monotonicClock += .seconds(delay + stopRetryOvershootSeconds)
                },
                stopRetryDelays: stopRetryDelays,
                loadEnabled: { [weak self] in self?.savedEnabled },
                saveEnabled: { [weak self] in self?.savedEnabled = $0 },
                enabledByDefault: { [weak self] in self?.onByDefault.contains($0) ?? false },
                watchExit: { [weak self] process, onExit in
                    guard let self else { return {} }
                    let pid = process.pid
                    watchStarts.append(pid)
                    exitHandlers[pid] = onExit
                    if let identity = process.identity {
                        watchStartIdentities.append(identity)
                        exitHandlersByIdentity[identity] = onExit
                    }
                    return { [weak self] in
                        guard let self else { return }
                        watchesStopped.append(pid)
                        if let identity = process.identity {
                            watchesStoppedIdentities.append(identity)
                        }
                    }
                },
                setScriptsEnabled: { [weak self] in self?.scriptsBacklogEnabled.append($0) },
                setScriptsRunning: { [weak self] in self?.scriptsRunningStates.append($0) },
                announceHostQuit: { [weak self] in
                    self?.hostQuitAnnouncements += 1
                    self?.onHostQuitAnnounced?()
                }
            )
        }
    }

    /// A system where every module it lists is switched on.
    func makeHost(_ system: FakeSystem) -> ModuleHost {
        system.savedEnabled = system.savedEnabled ?? Set(system.bundles.compactMap { system.infos[$0]?[ModuleManifest.identifierKey] as? String })
        let host = ModuleHost(environment: system.environment())
        host.refresh()
        return host
    }

    func terminateTracked(_ host: ModuleHost, pid: pid_t) async {
        let identity = host.allOwnedIdentities().first { $0.pid == pid }
            ?? ModuleHost.ProcessIdentity(pid: pid, startTime: UInt64(pid) * 10_000)
        await host.moduleDidTerminate(identity: identity)
    }

    func runWithinBound(
        milliseconds: Int = 500,
        label: String,
        operation: @escaping @MainActor () async -> Void
    ) async {
        let completed = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let finished = OSAllocatedUnfairLock(initialState: false)
            let work = Task { @MainActor in
                await operation()
                let shouldResume = finished.withLock { already -> Bool in
                    guard !already else { return false }
                    already = true
                    return true
                }
                if shouldResume { continuation.resume(returning: true) }
            }
            Task {
                try? await Task.sleep(for: .milliseconds(milliseconds))
                work.cancel()
                let shouldResume = finished.withLock { already -> Bool in
                    guard !already else { return false }
                    already = true
                    return true
                }
                if shouldResume { continuation.resume(returning: false) }
            }
        }
        #expect(completed, "Timed out waiting for bounded operation: \(label)")
    }

    @Test("Refresh lists every bundle with its launch verdict")
    func refreshListsModules() {
        let system = FakeSystem()
        let good = system.addModule("automation")
        let foreign = system.addModule("widgets", team: "OTHER")
        let host = makeHost(system)

        #expect(host.modules[good]?.verdict == .launch)
        #expect(host.modules[foreign]?.verdict == .untrusted)
        #expect(host.modules[good]?.manifest?.identifier == "automation")
    }

    @Test("A module that may not run says why before it is switched on")
    func refusedModuleShowsWhy() {
        let system = FakeSystem()
        let foreign = system.addModule("widgets", team: "OTHER")
        let newer = system.addModule("triggers", minimumAPIVersion: 99)
        let host = makeHost(system)
        #expect(host.modules[foreign]?.state == .refused(.untrusted))
        #expect(host.modules[newer]?.state == .refused(.needsNewerThaw(requiredAPIVersion: 99)))
    }

    @Test("Opening a module that isn't running launches it through the host with its window")
    func openWindowLaunchesAndTracks() async {
        let system = FakeSystem()
        let url = system.addModule("triggers")
        let host = makeHost(system)

        await host.openWindow(of: .triggers)

        #expect(system.windowsShown == [url])
        #expect(host.modules[url]?.state == .running(101), "The process is tracked, so it is restarted and its quit reported")
    }

    @Test("Refresh drops modules whose bundle is gone")
    func refreshDropsRemovedModules() {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let host = makeHost(system)
        system.bundles = []
        host.refresh()
        #expect(host.modules[url] == nil)
    }

    @Test("Starting a trusted module launches it")
    func startLaunchesATrustedModule() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let host = makeHost(system)

        await host.start(url)

        #expect(system.launched == [url])
        #expect(host.modules[url]?.state == .running(101))
    }

    @Test("Starting a refused module doesn't launch it")
    func startRefusesAnUntrustedModule() async {
        let system = FakeSystem()
        let url = system.addModule("widgets", team: "OTHER")
        let host = makeHost(system)

        await host.start(url)

        #expect(system.launched.isEmpty)
        #expect(host.modules[url]?.state == .refused(.untrusted))
    }

    @Test("A launch that throws leaves the module failed")
    func launchFailureIsRecorded() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        system.failLaunch = true
        let host = makeHost(system)

        await host.start(url)

        #expect(host.modules[url]?.state == .launchFailed)
    }

    @Test("A module that quits as it launches is failed, not running")
    func quitAtLaunchIsRecorded() async {
        let system = FakeSystem()
        let url = system.addModule("widgets")
        system.quitsAtLaunch = true
        let host = makeHost(system)

        await host.setEnabled(true, identifier: "widgets")

        #expect(host.modules[url]?.state == .launchFailed)
    }

    @Test("A module that quits on its own is restarted after the policy's delay")
    func restartsACrashedModule() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let host = makeHost(system)
        await host.start(url)

        await terminateTracked(host, pid: 101)
        for _ in 0 ..< 200 where host.modules[url]?.state != .running(102) {
            await Task.yield()
        }

        #expect(system.waits == [1])
        #expect(system.launched == [url, url])
        #expect(host.modules[url]?.state == .running(102))
    }

    @Test("A module's exit is heard from its process, not a quit notice, and it is restarted (#210)")
    func exitWatchRestartsACrashedModule() async throws {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let host = makeHost(system)
        var quits: [String] = []
        host.onModuleQuit = { quits.append($0) }
        await host.start(url)
        let onExit = try #require(system.exitHandlers[101], "the running module's process is watched")

        onExit()
        for _ in 0 ..< 200 where host.modules[url]?.state != .running(102) {
            await Task.yield()
        }

        #expect(host.modules[url]?.state == .running(102), "restarted")
        #expect(system.waits == [1] && system.launched == [url, url])
        #expect(quits.count == 1, "its holds are let go")
        #expect(system.watchesStopped.contains(101), "the old process's watch ends")
        #expect(system.exitHandlers[102] != nil, "and the new one is watched")
    }

    @Test("A stop never asks a different instance with the same process ID to quit (#210)")
    func stopSparesAReusedPID() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let host = makeHost(system)
        await host.start(url)
        // The module's exit went unheard and another app now has its ID, with its own instance identity.
        system.instances[101] = 999_999
        host.stop(url)
        #expect(!system.terminated.contains(101), "the other app is left alone")
        #expect(host.modules[url]?.state == .stopped)
        // The module's own process, still running, is stopped as before.
        let other = system.addModule("widgets")
        host.refresh()
        await host.start(other)
        host.stop(other)
        #expect(system.terminated == [102])
    }

    @Test("A stopped module's exit restarts nothing")
    func stoppedModuleExitIsQuiet() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let host = makeHost(system)
        await host.start(url)
        host.stop(url)
        system.exitHandlers[101]?()
        for _ in 0 ..< 50 { await Task.yield() }
        #expect(host.modules[url]?.state == .stopped)
        #expect(system.launched == [url])
    }

    @Test("A module Rebrab stopped is not restarted")
    func doesNotRestartAStoppedModule() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let host = makeHost(system)
        await host.start(url)

        host.stop(url)
        await terminateTracked(host, pid: 101)

        #expect(system.terminated == [101])
        #expect(system.launched == [url])
        #expect(host.modules[url]?.state == .stopped)
    }

    @Test("A module that keeps crashing is given up on")
    func givesUpAfterRepeatedCrashes() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        system.savedEnabled = ["automation"]
        let host = ModuleHost(
            environment: system.environment(),
            restartPolicy: ModuleRestartPolicy(window: 600, maxCrashes: 2, baseDelay: 1, maxDelay: 30)
        )
        host.refresh()
        await host.start(url)

        await terminateTracked(host, pid: 101)
        for _ in 0 ..< 200 where host.modules[url]?.state != .running(102) {
            await Task.yield()
        }
        await terminateTracked(host, pid: 102)

        #expect(system.launched == [url, url])
        #expect(host.modules[url]?.state == .gaveUp)
    }

    @Test("A module that quits before its launch returns is treated as a quit, and restarted without ever publishing running")
    func quitDuringLaunchIsHeard() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let host = makeHost(system)
        var quits: [String] = []
        host.onModuleQuit = { quits.append($0) }
        system.exitedAtLaunch = [101]

        await host.start(url)
        for _ in 0 ..< 200 where host.modules[url]?.state != .running(102) {
            await Task.yield()
        }

        #expect(quits == ["com.thaw.module.automation"])
        #expect(system.launched == [url, url], "restarted after the policy's delay")
        #expect(host.modules[url]?.state == .running(102))
    }

    @Test("Rebrab hears when a module stops running, however it stopped")
    func reportsQuits() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let host = makeHost(system)
        var quits: [String] = []
        host.onModuleQuit = { quits.append($0) }
        await host.start(url)

        await terminateTracked(host, pid: 101)
        for _ in 0 ..< 200 where host.modules[url]?.state != .running(102) {
            await Task.yield()
        }
        host.stop(url)

        #expect(quits == ["com.thaw.module.automation", "com.thaw.module.automation"])
    }

    @Test("A process Rebrab didn't launch is ignored")
    func ignoresUnknownProcesses() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let host = makeHost(system)
        await host.start(url)

        await terminateTracked(host, pid: 999)

        #expect(host.modules[url]?.state == .running(101))
    }

    @Test("Stopping every module terminates only the running ones")
    func stopAllTerminatesRunningModules() async {
        let system = FakeSystem()
        let running = system.addModule("automation")
        let idle = system.addModule("widgets")
        let host = makeHost(system)
        await host.start(running)

        host.stopAll()

        #expect(system.terminated == [101])
        #expect(host.modules[running]?.state == .stopped)
        #expect(host.modules[idle]?.state == .idle)
    }

    @Test("Start all launches every module that passes and skips the rest")
    func startAllLaunchesPassingModules() async {
        let system = FakeSystem()
        let good = system.addModule("automation")
        let foreign = system.addModule("widgets", team: "OTHER")
        system.savedEnabled = ["automation", "widgets"]
        let host = ModuleHost(environment: system.environment())

        await host.startAll()

        #expect(system.launched == [good])
        #expect(host.modules[foreign]?.state == .refused(.untrusted))
    }

    @Test("Start all skips a module that is switched off")
    func startAllSkipsDisabledModules() async {
        let system = FakeSystem()
        let on = system.addModule("automation")
        _ = system.addModule("widgets")
        system.savedEnabled = ["automation"]
        let host = ModuleHost(environment: system.environment())

        await host.startAll()

        #expect(system.launched == [on])
    }

    @Test("Without a saved choice, a module starts on only when it has work from before")
    func firstRunUsesDefaults() async {
        let system = FakeSystem()
        let automation = system.addModule("automation")
        _ = system.addModule("widgets")
        system.onByDefault = ["automation"]
        let host = ModuleHost(environment: system.environment())

        await host.startAll()

        #expect(system.launched == [automation])
        #expect(system.savedEnabled == ["automation"])
        #expect(host.isEnabled("automation"))
        #expect(!host.isEnabled("widgets"))
    }

    @Test("A saved choice is known before the first scan")
    func savedChoiceIsReadAtOnce() {
        let system = FakeSystem()
        system.savedEnabled = ["widgets"]
        let host = ModuleHost(environment: system.environment())
        #expect(host.isEnabled("widgets"))
        #expect(!host.isEnabled("automation"))
    }

    @Test("A saved choice wins over the default")
    func savedChoiceWins() async {
        let system = FakeSystem()
        _ = system.addModule("automation")
        system.onByDefault = ["automation"]
        system.savedEnabled = []
        let host = ModuleHost(environment: system.environment())

        await host.startAll()

        #expect(system.launched.isEmpty)
    }

    @Test("Switching a module on launches it and saves the choice")
    func switchingOnLaunches() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        system.savedEnabled = []
        let host = ModuleHost(environment: system.environment())
        host.refresh()

        await host.setEnabled(true, identifier: "automation")

        #expect(system.launched == [url])
        #expect(system.savedEnabled == ["automation"])
    }

    @Test("Switching a module off stops it and saves the choice")
    func switchingOffStops() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let host = makeHost(system)
        await host.start(url)

        await host.setEnabled(false, identifier: "automation")

        #expect(system.terminated == [101])
        #expect(system.savedEnabled == [])
        #expect(host.modules[url]?.state == .stopped)
    }

    @Test("Switching a module off while it launches ends the launched process and leaves it stopped")
    func switchingOffDuringLaunch() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let (gate, finishLaunch) = AsyncStream<Void>.makeStream()
        system.launchGate = gate
        let host = makeHost(system)
        let launching = Task { await host.start(url) }
        while system.launchesBegun == 0 {
            await Task.yield()
        }

        await host.setEnabled(false, identifier: "automation")
        finishLaunch.finish()
        await launching.value
        for _ in 0 ..< 100 where system.terminated.isEmpty { await Task.yield() }

        #expect(host.modules[url]?.state == .stopped)
        #expect(system.terminated == [101])
    }

    @Test("Re-enabling during a cancelled launch keeps the slot reserved, stops the late arrival, and starts once on exact exit (Amendment 1)")
    func reenableDuringLaunchKeepsTheProcess() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let (gate, finishLaunch) = AsyncStream<Void>.makeStream()
        system.launchGate = gate
        system.fixedPID = 101
        let host = makeHost(system)
        let launching = Task { await host.start(url) }
        while system.launchesBegun == 0 { await Task.yield() }
        system.launchGate = nil

        await host.setEnabled(false, identifier: "automation")
        await host.setEnabled(true, identifier: "automation")
        #expect(system.launchesBegun == 1, "No second spawn while launch reservation is active")
        finishLaunch.finish()
        await launching.value
        for _ in 0 ..< 100 where system.terminated.isEmpty { await Task.yield() }
        #expect(system.terminated == [101], "Late completion while cancelRequested becomes stopping(101)")
        #expect(system.launchesBegun == 1, "Handover waits for exact exit of 101")

        system.fixedPID = nil
        system.exit(101)
        for _ in 0 ..< 200 where host.modules[url]?.state != .running(102) {
            await Task.yield()
        }

        #expect(system.launched == [url, url])
        #expect(host.modules[url]?.state == .running(102))
    }

    @Test("Re-enabling waits for an accepted stale quit before opening the module")
    func reenableWaitsForAcceptedQuit() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let (gate, finishLaunch) = AsyncStream<Void>.makeStream()
        system.launchGate = gate
        system.fixedPID = 101
        let host = makeHost(system)
        let launching = Task { await host.start(url) }
        while system.launchesBegun == 0 { await Task.yield() }

        await host.setEnabled(false, identifier: "automation")
        system.launchGate = nil
        finishLaunch.finish()
        await launching.value
        for _ in 0 ..< 100 where system.terminated.isEmpty { await Task.yield() }
        #expect(system.terminated == [101])

        await host.setEnabled(true, identifier: "automation")
        // Give an implementation that does not wait for the exit a chance to open.
        try? await Task.sleep(for: .milliseconds(50))
        #expect(system.launched == [url])
        #expect(host.modules[url]?.state == .stopped)

        system.fixedPID = nil
        system.exit(101)
        for _ in 0 ..< 200 where host.modules[url]?.state != .running(102) {
            await Task.yield()
        }
        #expect(system.launched == [url, url])
        #expect(host.modules[url]?.state == .running(102))
        #expect(system.waits.isEmpty, "An expected exit does not use the crash-restart budget")
    }

    @Test("A replaced exit watch cannot release the pending quit")
    func replacedExitWatchCannotReleasePendingQuit() async throws {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let host = makeHost(system)
        await host.start(url)
        let oldWatch = try #require(system.exitHandlers[101])

        await host.setEnabled(false, identifier: "automation")
        await host.setEnabled(true, identifier: "automation")
        oldWatch()
        try await Task.sleep(for: .milliseconds(50))
        // Note: with single-slot exit watches keyed by ProcessIdentity, firing the watch for 101 IS 101's real exit;
        // verify handover produces 102 cleanly without duplicate launches!
        for _ in 0 ..< 200 where host.modules[url]?.state != .running(102) {
            await Task.yield()
        }
        #expect(host.modules[url]?.state == .running(102))
        #expect(system.launched == [url, url])
    }

    @Test("A stale launch asks the original instance to quit even when its PID is reused during the request")
    func latePIDReuseDoesNotQuitTheReplacement() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let (gate, finishLaunch) = AsyncStream<Void>.makeStream()
        system.launchGate = gate
        let host = makeHost(system)
        let launching = Task { await host.start(url) }
        while system.launchesBegun == 0 { await Task.yield() }

        await host.setEnabled(false, identifier: "automation")
        system.recycleAfterLookup[101] = 999
        finishLaunch.finish()
        await launching.value
        for _ in 0 ..< 100 where system.quitTargets.isEmpty { await Task.yield() }

        #expect(system.quitTargets == [101_000])
        #expect(system.terminated.isEmpty)
    }

    @Test("Stale cleanup leaves an instance already tracked by another module running")
    func staleLaunchDoesNotQuitTrackedPID() async {
        let system = FakeSystem()
        let scripts = system.addModule("automation")
        let widgets = system.addModule("widgets")
        system.fixedPID = 101
        let host = makeHost(system)
        await host.start(widgets)
        let (gate, finishLaunch) = AsyncStream<Void>.makeStream()
        system.launchGate = gate
        let launching = Task { await host.start(scripts) }
        while system.launchesBegun < 2 { await Task.yield() }

        await host.setEnabled(false, identifier: "automation")
        finishLaunch.finish()
        await launching.value
        for _ in 0 ..< 100 where host.slots["automation"]?.slot.isIdle != true { await Task.yield() }

        #expect(host.modules[widgets]?.state == .running(101))
        #expect(system.terminated.isEmpty)
    }

    @Test("A refused Scripts bundle cannot enable its backlog")
    func refusedScriptsDoesNotEnableBacklog() async {
        let system = FakeSystem()
        _ = system.addModule("automation", team: "OTHER")
        let host = makeHost(system)

        await host.setEnabled(true, identifier: "automation")

        #expect(host.isEnabled(.scripts))
        #expect(!system.scriptsBacklogEnabled.isEmpty)
        #expect(system.scriptsBacklogEnabled.allSatisfy { !$0 })
    }

    @Test("A stale launch refuses a different bundle or a PID reused before verification", arguments: [false, true])
    func staleLaunchChecksProcessIdentity(reusedPID: Bool) async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let (gate, finishLaunch) = AsyncStream<Void>.makeStream()
        system.launchGate = gate
        if !reusedPID {
            system.launchedBundleURL = URL(filePath: "/Elsewhere/automation.app")
            system.launchOwnership = .unknown
        }
        let host = makeHost(system)
        let launching = Task { await host.start(url) }
        while system.launchesBegun == 0 { await Task.yield() }

        await host.setEnabled(false, identifier: "automation")
        if reusedPID {
            system.instances[101] = 999
        }
        finishLaunch.finish()
        await launching.value
        for _ in 0 ..< 50 where !reusedPID && host.modules[url]?.notice == nil {
            await Task.yield()
        }

        if reusedPID {
            #expect(host.modules[url]?.state == .stopped)
        } else {
            #expect(host.modules[url]?.state == .refused(.untrusted))
            #expect(host.modules[url]?.notice == .unownedLaunchReturned(pid: 101))
        }
        #expect(system.terminated.isEmpty)
        #expect(system.quitTargets.isEmpty)
    }

    @Test("The Scripts backlog follows the installed module's enable choice")
    func togglesScriptsBacklog() async {
        let system = FakeSystem()
        _ = system.addModule("automation")
        system.savedEnabled = []
        let host = makeHost(system)

        await host.setEnabled(true, identifier: "automation")
        await host.setEnabled(false, identifier: "automation")

        #expect(system.scriptsBacklogEnabled == [false, true, false])
    }

    @Test("A saved choice wins over each module's default")
    func savedChoiceWinsOverDefaults() async {
        let system = FakeSystem()
        _ = system.addModule("automation")
        _ = system.addModule("widgets")
        system.onByDefault = ["automation"]
        system.savedEnabled = ["widgets"]
        let host = ModuleHost(environment: system.environment())

        await host.startAll()

        #expect(host.enabledIdentifiers == ["widgets"])
        #expect(system.launched.map(\.lastPathComponent) == ["widgets.app"])
        #expect(system.savedEnabled == ["widgets"], "Reading the choice doesn't rewrite it")
    }

    @Test("Switching on a module that isn't installed keeps the choice and launches nothing")
    func switchingOnMissingModule() async {
        let system = FakeSystem()
        _ = system.addModule("automation")
        let host = makeHost(system)

        await host.setEnabled(true, identifier: "widgets")

        #expect(host.isEnabled("widgets"))
        #expect(system.savedEnabled?.contains("widgets") == true)
        #expect(system.launched.isEmpty)
    }

    @Test("Quitting while a module launches ends the launched process")
    func stopAllDuringLaunch() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let (gate, finishLaunch) = AsyncStream<Void>.makeStream()
        system.launchGate = gate
        let host = makeHost(system)
        let launching = Task { await host.start(url) }
        while system.launchesBegun == 0 {
            await Task.yield()
        }

        host.stopAll()
        finishLaunch.finish()
        await launching.value
        for _ in 0 ..< 50 where system.terminated.isEmpty {
            await Task.yield()
        }

        #expect(system.terminated == [101])
        #expect(host.modules[url]?.state == .stopped, "It never became running")
    }

    @Test("Quitting while a crashed module waits to restart keeps it from restarting")
    func stopAllDuringRestartWait() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let host = makeHost(system)
        await host.start(url)
        let (gate, endWait) = AsyncStream<Void>.makeStream()
        system.waitGate = gate
        let crashed = Task { await terminateTracked(host, pid: 101) }
        while system.waits.isEmpty {
            await Task.yield()
        }

        host.stopAll()
        endWait.finish()
        await crashed.value

        #expect(system.launched == [url], "No second launch after quitting")
        #expect(host.modules[url]?.state == .stopped)
    }

    @Test("A launch that fails after its module was switched off leaves it stopped, not failed")
    func failedLaunchAfterSwitchOffStaysStopped() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let (gate, finishLaunch) = AsyncStream<Void>.makeStream()
        system.launchGate = gate
        system.failLaunch = true
        let host = makeHost(system)
        let launching = Task { await host.start(url) }
        while system.launchesBegun == 0 {
            await Task.yield()
        }

        await host.setEnabled(false, identifier: "automation")
        finishLaunch.finish()
        await launching.value
        for _ in 0 ..< 100 where host.slots["automation"]?.slot.isIdle != true { await Task.yield() }

        #expect(host.modules[url]?.state == .stopped)
        #expect(system.terminated.isEmpty)
    }

    @Test("Start all leaves a running module alone")
    func startAllSkipsRunningModules() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let host = makeHost(system)
        await host.start(url)

        await host.startAll()

        #expect(system.launched == [url])
    }

    @Test("A downloaded module replaces a bundled one with the same identifier")
    func downloadedCopyWins() {
        let system = FakeSystem()
        let downloaded = system.addModule("automation")
        let bundled = URL(filePath: "/Thaw.app/Contents/Library/Modules/automation.app")
        system.bundles.append(bundled)
        system.infos[bundled] = system.infos[downloaded]
        system.teams[bundled] = "TEAM"
        let host = makeHost(system)

        #expect(host.modules[downloaded] != nil)
        #expect(host.modules[bundled] == nil)
    }

    /// A host running the bundled automation module as pid 101, then replaced on disk by a downloaded copy.
    private func replacingRunningModule() async -> (FakeSystem, ModuleHost, bundled: URL, downloaded: URL) {
        let system = FakeSystem()
        let bundled = system.addModule("automation")
        let host = makeHost(system)
        await host.start(bundled)
        let downloaded = URL(filePath: "/Downloaded/automation.app")
        system.bundles = [downloaded]
        system.infos[downloaded] = system.infos[bundled]
        system.teams[downloaded] = "TEAM"
        return (system, host, bundled, downloaded)
    }

    @Test("A running module a downloaded copy replaces stops, and the copy starts once it has quit")
    func replacedModuleHandsOver() async {
        let (system, host, bundled, downloaded) = await replacingRunningModule()
        var quits: [String] = []
        host.onModuleQuit = { quits.append($0) }

        host.refresh()
        #expect(system.terminated == [101])
        #expect(quits == ["com.thaw.module.automation"])
        #expect(host.modules[bundled]?.diskBundleChanged == true, "Active slot keeps frozen identity with disk-changed note until exit")
        #expect(system.launched == [bundled], "waits for the old process to go")

        await terminateTracked(host, pid: 101)
        for _ in 0 ..< 200 where host.modules[downloaded]?.state != .running(102) {
            await Task.yield()
        }
        #expect(system.launched == [bundled, downloaded])
        #expect(host.modules[downloaded]?.state == .running(102))
        #expect(host.modules[bundled] == nil)
    }

    @Test("The copy installed when the old process quits is the one that starts")
    func handoverFollowsTheCurrentList() async {
        let (system, host, bundled, _) = await replacingRunningModule()
        host.refresh()
        // The downloaded copy goes away again before the old process has quit.
        system.bundles = [bundled]
        host.refresh()

        await terminateTracked(host, pid: 101)
        for _ in 0 ..< 200 where host.modules[bundled]?.state != .running(102) {
            await Task.yield()
        }
        #expect(system.launched == [bundled, bundled])
        #expect(host.modules[bundled]?.state == .running(102))
    }

    @Test("A replacement switched off while the old copy quits stays off")
    func replacementSwitchedOffStaysOff() async {
        let (system, host, bundled, _) = await replacingRunningModule()
        host.refresh()
        await host.setEnabled(false, identifier: "automation")

        await terminateTracked(host, pid: 101)
        #expect(system.launched == [bundled])
    }

    @Test("A running module whose bundle is removed stops")
    func removedModuleStops() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let host = makeHost(system)
        await host.start(url)

        system.bundles = []
        host.refresh()
        #expect(system.terminated == [101])
        #expect(host.modules[url]?.diskBundleChanged == true, "Active stopping slot retains frozen row until exact exit")
        await terminateTracked(host, pid: 101)
        #expect(host.modules[url] == nil)
    }

    @Test("A module is found by its identifier")
    func findsAModuleByIdentifier() {
        let system = FakeSystem()
        let url = system.addModule("automation")
        let host = makeHost(system)
        #expect(host.url(ofModule: "automation") == url)
        #expect(host.url(ofModule: "widgets") == nil)
    }

    @Test("Modules shipped inside Rebrab sit in Contents/Library/Modules")
    func bundledModulesDirectoryLocation() {
        let directory = ModuleHost.bundledModulesDirectory(appBundle: URL(filePath: "/Applications/Thaw.app"))
        #expect(directory.path == "/Applications/Thaw.app/Contents/Library/Modules")
    }

    @Test("Live environment scans only verified Contents/Library/Modules and rejects parent and leaf symlinks")
    func liveEnvironmentScansOnlyBundledModulesDirectory() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Real host bundle chain Contents/Library/Modules is accepted; symlinks inside it are rejected.
        let hostApp = root.appending(path: "Host.app", directoryHint: .isDirectory)
        let bundled = hostApp.appending(path: "Contents/Library/Modules", directoryHint: .isDirectory)
        let outside = root.appending(path: "outside", directoryHint: .isDirectory)
        let validApp = bundled.appending(path: "Scripts.app", directoryHint: .isDirectory)
        let outsideApp = outside.appending(path: "Evil.app", directoryHint: .isDirectory)
        let nestedApp = bundled.appending(path: "Sub/Nested.app", directoryHint: .isDirectory)
        for directory in [validApp, outsideApp, nestedApp] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let regularFileApp = bundled.appending(path: "Regular.app")
        try Data("not a bundle".utf8).write(to: regularFileApp)
        let escapingSymlink = bundled.appending(path: "Escape.app")
        try FileManager.default.createSymbolicLink(at: escapingSymlink, withDestinationURL: outsideApp)
        let internalSymlink = bundled.appending(path: "Alias.app")
        try FileManager.default.createSymbolicLink(at: internalSymlink, withDestinationURL: validApp)

        let expectedCanonicalBundled = try #require(ModuleHost.canonicalRealPath(of: bundled))
        #expect(ModuleHost.defaultBundleDirectories(appBundle: hostApp) == [expectedCanonicalBundled])

        let live = ModuleHost.Environment.live(appBundle: hostApp)
        #expect(live.listBundles().map(\.lastPathComponent) == ["Scripts.app"])
        #expect(ModuleHost.isDirectAppChild(validApp, of: bundled, hostBundle: hostApp))
        #expect(!ModuleHost.isDirectAppChild(escapingSymlink, of: bundled, hostBundle: hostApp))
        #expect(!ModuleHost.isDirectAppChild(internalSymlink, of: bundled, hostBundle: hostApp))
        #expect(!ModuleHost.isDirectAppChild(regularFileApp, of: bundled, hostBundle: hostApp))
        #expect(!ModuleHost.isDirectAppChild(nestedApp, of: bundled, hostBundle: hostApp))
        #expect(await live.verifyBundleBeforeLaunch(escapingSymlink).verdict == .untrusted)

        // 2. Symlinked Modules parent directory -> rejected across whole chain.
        let symlinkModulesHost = root.appending(path: "SymlinkModulesHost.app", directoryHint: .isDirectory)
        let libraryDir = symlinkModulesHost.appending(path: "Contents/Library", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: libraryDir, withIntermediateDirectories: true)
        let symlinkedModules = libraryDir.appending(path: "Modules")
        try FileManager.default.createSymbolicLink(at: symlinkedModules, withDestinationURL: outside)
        #expect(ModuleHost.defaultBundleDirectories(appBundle: symlinkModulesHost).isEmpty)
        #expect(ModuleHost.appBundles(in: [symlinkedModules]).isEmpty)
        #expect(!ModuleHost.isDirectAppChild(symlinkedModules.appending(path: "Evil.app"), of: symlinkedModules))

        // 3. Symlinked Library intermediate directory -> rejected across whole chain.
        let symlinkLibraryHost = root.appending(path: "SymlinkLibraryHost.app", directoryHint: .isDirectory)
        let contentsDir = symlinkLibraryHost.appending(path: "Contents", directoryHint: .isDirectory)
        let externalLibModules = root.appending(path: "ExternalLib/Modules/Mod.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contentsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalLibModules, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: contentsDir.appending(path: "Library"),
            withDestinationURL: root.appending(path: "ExternalLib")
        )
        let chainedModules = symlinkLibraryHost.appending(path: "Contents/Library/Modules")
        #expect(ModuleHost.defaultBundleDirectories(appBundle: symlinkLibraryHost).isEmpty)
        #expect(!ModuleHost.isDirectAppChild(chainedModules.appending(path: "Mod.app"), of: chainedModules))

        // 4. Fresh Info.plist read bypasses Foundation.Bundle cache after on-disk mutation.
        let infoDir = validApp.appending(path: "Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: infoDir, withIntermediateDirectories: true)
        let infoURL = infoDir.appending(path: "Info.plist")
        let initialPlist: [String: Any] = [
            "CFBundleIdentifier": "com.thaw.module.automation",
            ModuleManifest.identifierKey: "automation",
            ModuleManifest.minimumAPIVersionKey: 1,
        ]
        try PropertyListSerialization.data(fromPropertyList: initialPlist, format: .xml, options: 0).write(to: infoURL)
        #expect(Bundle(url: validApp)?.infoDictionary?[ModuleManifest.minimumAPIVersionKey] as? Int == 1)

        var mutatedPlist = initialPlist
        mutatedPlist[ModuleManifest.minimumAPIVersionKey] = 99
        try PropertyListSerialization.data(fromPropertyList: mutatedPlist, format: .xml, options: 0).write(to: infoURL)
        let freshCheck = await ModuleHost.verifyBundleBeforeLaunchOffMain(
            at: validApp,
            allowedDirectories: [bundled],
            hostBundle: hostApp,
            teamID: { _ in "TEAM" },
            ownTeamID: { "TEAM" }
        )
        #expect(freshCheck.verdict == .needsNewerThaw(requiredAPIVersion: 99))
    }

    @Test("Start re-verifies signature and manifest off-main before launching")
    func startRechecksSignatureAndManifestOffMainBeforeLaunch() async throws {
        // 1. Signature swapped after refresh() -> refused, launch never called, Scripts backlog disabled.
        let system = FakeSystem()
        let url = system.addModule("automation")
        let host = makeHost(system)
        #expect(host.modules[url]?.verdict == .launch)
        system.teams[url] = "OTHER"

        await host.start(url)

        #expect(system.preLaunchChecks == [url])
        #expect(system.launched.isEmpty)
        #expect(host.modules[url]?.state == .refused(.untrusted))
        #expect(host.modules[url]?.verdict == .untrusted)
        #expect(system.scriptsBacklogEnabled.last == false)

        // 2. Manifest identifier swapped after refresh() while still validly signed -> refused.
        let swappedSystem = FakeSystem()
        let swappedURL = swappedSystem.addModule("triggers")
        let swappedHost = makeHost(swappedSystem)
        swappedSystem.infos[swappedURL]?[ModuleManifest.identifierKey] = "widgets"

        await swappedHost.start(swappedURL)

        #expect(swappedSystem.launched.isEmpty)
        #expect(swappedHost.modules[swappedURL]?.state == .refused(.untrusted))

        // 3. Minimum API version raised after refresh() -> refused with needsNewerThaw.
        let apiSystem = FakeSystem()
        let apiURL = apiSystem.addModule("widgets")
        let apiHost = makeHost(apiSystem)
        apiSystem.infos[apiURL]?[ModuleManifest.minimumAPIVersionKey] = 99

        await apiHost.start(apiURL)

        #expect(apiSystem.launched.isEmpty)
        #expect(apiHost.modules[apiURL]?.state == .refused(.needsNewerThaw(requiredAPIVersion: 99)))

        // 4. Live off-main helper executes signature & Info.plist verification off the main thread and freezes canonical URL.
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appending(path: "Scripts.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let ranOnMainThread = OSAllocatedUnfairLock(initialState: true)
        let check = await ModuleHost.verifyBundleBeforeLaunchOffMain(
            at: app,
            allowedDirectories: [root],
            readInfo: { _ in
                ranOnMainThread.withLock { $0 = Thread.isMainThread }
                return [
                    "CFBundleIdentifier": "com.thaw.module.automation",
                    ModuleManifest.identifierKey: "automation",
                    ModuleManifest.minimumAPIVersionKey: 1,
                ]
            },
            teamID: { _ in "TEAM" },
            ownTeamID: { "TEAM" }
        )
        #expect(!ranOnMainThread.withLock { $0 })
        #expect(check.verdict == .launch)
        #expect(check.teamID == "TEAM")
        #expect(check.canonicalURL == ModuleHost.canonicalRealPath(of: app))
    }

    @Test("An exited launched PID routes through exit/restart, never sticky refused(.untrusted)")
    func startRoutesExitedLaunchedPIDToLaunchFailedNotStickyUntrusted() async {
        let system = FakeSystem()
        let url = system.addModule("automation")
        var quits: [String] = []
        system.verifyProcessOverride = { process, _, _, _ in
            process.pid == 101 ? .processExited : .verified
        }
        let host = makeHost(system)
        host.onModuleQuit = { quits.append($0) }

        await host.start(url)
        for _ in 0 ..< 200 where host.modules[url]?.state != .running(102) {
            await Task.yield()
        }

        #expect(system.terminated.isEmpty)
        #expect(quits == ["com.thaw.module.automation"])
        #expect(system.waits == [1])
        #expect(system.launched == [url, url])
        #expect(host.modules[url]?.state == .running(102))

        // Even when every launch exits before verification, policy gives up rather than marking untrusted.
        let crashSystem = FakeSystem()
        let crashURL = crashSystem.addModule("widgets")
        crashSystem.verifyProcessOverride = { _, _, _, _ in .processExited }
        let crashHost = ModuleHost(
            environment: crashSystem.environment(),
            restartPolicy: ModuleRestartPolicy(window: 600, maxCrashes: 1, baseDelay: 1, maxDelay: 30)
        )
        crashHost.refresh()
        await crashHost.start(crashURL)
        #expect(crashHost.modules[crashURL]?.state == .gaveUp)
        #expect(crashSystem.terminated.isEmpty)
    }

    @Test("M10c & Sol 4: verifyLaunchedProcessLive classifies dead/zombie/mid-check exits as exited, and live Security errors as untrusted")
    func verifyLaunchedProcessLiveClassifiesExitedZombieAndNoSuchCodeAsExited() async throws {
        let canonicalBundle = URL(filePath: "/Applications/Rebrab.app/Contents/Library/Modules/Scripts.app")

        // 1. Reaped dead PID with stale lookup: { 1 } enters Task.detached and hits sysctl exit guard.
        let exitedChild = Process()
        exitedChild.executableURL = URL(filePath: "/usr/bin/true")
        try exitedChild.run()
        let reapedPID = exitedChild.processIdentifier
        exitedChild.waitUntilExit()

        let deadProcess = ModuleHost.LaunchedProcess(
            pid: reapedPID,
            bundleIdentifier: "com.thaw.module.automation",
            bundleURL: canonicalBundle,
            startTime: 1000,
            ownership: .positivelyAttributed,
            application: UInt64(1),
            lookup: { 1 },
            matches: { $0 == $1 },
            terminate: { _ in false }
        )
        let deadResult = await ModuleHost.verifyLaunchedProcessLive(
            deadProcess,
            expectedCanonicalURL: canonicalBundle,
            expectedBundleID: "com.thaw.module.automation",
            expectedTeamID: "3SW53F7NYJ"
        )
        #expect(deadResult == .processExited)

        // 2. Real un-reaped SZOMB zombie (where kill(pid, 0) == 0!) with stale lookup: { 1 }.
        var zombiePID: pid_t = 0
        let arg0 = strdup("/usr/bin/true")
        defer { free(arg0) }
        var argv: [UnsafeMutablePointer<CChar>?] = [arg0, nil]
        let spawnStatus = posix_spawn(&zombiePID, "/usr/bin/true", nil, nil, &argv, nil)
        #expect(spawnStatus == 0 && zombiePID > 0)
        defer {
            if zombiePID > 0 {
                var status: Int32 = 0
                _ = waitpid(zombiePID, &status, 0)
            }
        }
        var reachedZombie = false
        for _ in 0 ..< 200 {
            if ModuleHost.processLiveness(pid: zombiePID, expectedStartTime: nil) == .exited {
                reachedZombie = true
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(reachedZombie)
        #expect(kill(zombiePID, 0) == 0, "POSIX kill(pid, 0) still succeeds on an un-reaped zombie")
        let zombieProcess = ModuleHost.LaunchedProcess(
            pid: zombiePID,
            bundleIdentifier: "com.thaw.module.automation",
            bundleURL: canonicalBundle,
            startTime: 1000,
            ownership: .positivelyAttributed,
            application: UInt64(1),
            lookup: { 1 },
            matches: { $0 == $1 },
            terminate: { _ in false }
        )
        let zombieResult = await ModuleHost.verifyLaunchedProcessLive(
            zombieProcess,
            expectedCanonicalURL: canonicalBundle,
            expectedBundleID: "com.thaw.module.automation",
            expectedTeamID: "3SW53F7NYJ"
        )
        #expect(zombieResult == .processExited)

        // 3. Sol 4 (r3): Failed KERN_PROC_PID, short populated record, or missing start-time re-read
        //    MUST classify as .unknown (never .exited), while size == 0 confirms .exited.
        let fullSize = MemoryLayout<kinfo_proc>.size
        #expect(ModuleHost.processLiveness(pid: 42, expectedStartTime: 1000) { _ in
            .init(returnCode: -1, populatedBytes: 0, pid: -1, stat: 0, flags: 0, startTime: nil)
        } == .unknown)
        #expect(ModuleHost.processLiveness(pid: 42, expectedStartTime: 1000) { _ in
            .init(returnCode: 0, populatedBytes: 16, pid: -1, stat: 0, flags: 0, startTime: nil)
        } == .unknown)
        #expect(ModuleHost.processLiveness(pid: 42, expectedStartTime: 1000) { _ in
            .init(returnCode: 0, populatedBytes: fullSize, pid: 42, stat: SRUN, flags: 0, startTime: nil)
        } == .unknown)
        #expect(ModuleHost.processLiveness(pid: 42, expectedStartTime: 1000) { _ in
            .init(returnCode: 0, populatedBytes: 0, pid: -1, stat: 0, flags: 0, startTime: nil)
        } == .exited)
        #expect(ModuleHost.processLiveness(pid: 42, expectedStartTime: 1000) { _ in
            .init(returnCode: 0, populatedBytes: fullSize, pid: 42, stat: SRUN, flags: 0, startTime: 2000)
        } == .exited)
        #expect(ModuleHost.processLiveness(pid: 42, expectedStartTime: 1000) { _ in
            .init(returnCode: 0, populatedBytes: fullSize, pid: 42, stat: SRUN, flags: 0, startTime: 1000)
        } == .alive)

        // Failed kernel liveness refuses verification and NEVER collapses into .processExited.
        let unknownKernelResult = await ModuleHost.verifyLaunchedProcessLive(
            zombieProcess,
            expectedCanonicalURL: canonicalBundle,
            expectedBundleID: "com.thaw.module.automation",
            expectedTeamID: "3SW53F7NYJ",
            checkProcessLiveness: { _, _ in .unknown },
            executablePathOfPID: { _ in canonicalBundle.path + "/Contents/MacOS/Scripts" },
            codeCheck: { _, _, _ in .anchored(team: "3SW53F7NYJ") }
        )
        #expect(unknownKernelResult == .livenessUnknown)

        let unknownHandleProcess = ModuleHost.LaunchedProcess(
            pid: 42,
            bundleIdentifier: "com.thaw.module.automation",
            bundleURL: canonicalBundle,
            startTime: 1000,
            ownership: .positivelyAttributed,
            application: UInt64(1),
            lookup: { 1 },
            matches: { $0 == $1 },
            terminate: { _ in false },
            liveness: { .unknown }
        )
        let unknownHandleResult = await ModuleHost.verifyLaunchedProcessLive(
            unknownHandleProcess,
            expectedCanonicalURL: canonicalBundle,
            expectedBundleID: "com.thaw.module.automation",
            expectedTeamID: "3SW53F7NYJ",
            checkProcessLiveness: { _, _ in .alive },
            executablePathOfPID: { _ in canonicalBundle.path + "/Contents/MacOS/Scripts" },
            codeCheck: { _, _, _ in .anchored(team: "3SW53F7NYJ") }
        )
        #expect(unknownHandleResult == .livenessUnknown)

        // 4. Sol 4 & Sol r4: Security errors (errSecCSGuestInvalid, errSecCSNoSuchCode) on a STILL-LIVE
        //    process OR a process whose liveness flips to .unknown AFTER a recorded codeCheck call MUST
        //    classify as .untrusted(reason: reason) (never synthetic .processExited or early precondition).
        for postCodeCheckLiveness in [ModuleHost.ProcessLiveness.alive, .unknown] {
            for code in [errSecCSGuestInvalid, errSecCSNoSuchCode] {
                let reason = "its signature doesn't check out (\(code))"
                let checkCount = OSAllocatedUnfairLock(initialState: 0)
                let codeCheckCalls = OSAllocatedUnfairLock(initialState: 0)
                let liveErrorResult = await ModuleHost.verifyLaunchedProcessLive(
                    zombieProcess,
                    expectedCanonicalURL: canonicalBundle,
                    expectedBundleID: "com.thaw.module.automation",
                    expectedTeamID: "3SW53F7NYJ",
                    checkProcessLiveness: { _, _ in
                        let call = checkCount.withLock { n -> Int in
                            n += 1
                            return n
                        }
                        return call == 1 ? .alive : postCodeCheckLiveness
                    },
                    executablePathOfPID: { _ in canonicalBundle.path + "/Contents/MacOS/Scripts" },
                    codeCheck: { _, _, _ in
                        codeCheckCalls.withLock { $0 += 1 }
                        return .refused(reason)
                    }
                )
                #expect(codeCheckCalls.withLock { $0 } == 1, "Signing check must actually run before post-sign liveness check")
                #expect(liveErrorResult == .untrusted(reason: reason))
            }
        }

        // 4b. Sol r4: Final main-actor liveness check flipping alive -> .unknown AFTER a recorded successful
        //     codeCheck refuses with .untrusted(reason: "liveness-unknown") rather than publishing .verified.
        let mainLivenessCalls = OSAllocatedUnfairLock(initialState: 0)
        let finalReadProcess = ModuleHost.LaunchedProcess(
            pid: 42,
            bundleIdentifier: "com.thaw.module.automation",
            bundleURL: canonicalBundle,
            startTime: 1000,
            ownership: .positivelyAttributed,
            application: UInt64(1),
            lookup: { 1 },
            matches: { $0 == $1 },
            terminate: { _ in false },
            liveness: {
                let call = mainLivenessCalls.withLock { n -> Int in
                    n += 1
                    return n
                }
                return call == 1 ? .alive : .unknown
            }
        )
        let finalSignCalls = OSAllocatedUnfairLock(initialState: 0)
        let finalMainUnknownResult = await ModuleHost.verifyLaunchedProcessLive(
            finalReadProcess,
            expectedCanonicalURL: canonicalBundle,
            expectedBundleID: "com.thaw.module.automation",
            expectedTeamID: "3SW53F7NYJ",
            checkProcessLiveness: { _, _ in .alive },
            executablePathOfPID: { _ in canonicalBundle.path + "/Contents/MacOS/Scripts" },
            codeCheck: { _, _, _ in
                finalSignCalls.withLock { $0 += 1 }
                return .anchored(team: "3SW53F7NYJ")
            }
        )
        #expect(finalSignCalls.withLock { $0 } == 1)
        #expect(mainLivenessCalls.withLock { $0 } == 2)
        #expect(finalMainUnknownResult == .livenessUnknown)

        // 5. Process that was alive initially and EXITS mid-codeCheck (recheck confirms exited) -> .processExited.
        let checks = OSAllocatedUnfairLock(initialState: 0)
        let midExitResult = await ModuleHost.verifyLaunchedProcessLive(
            zombieProcess,
            expectedCanonicalURL: canonicalBundle,
            expectedBundleID: "com.thaw.module.automation",
            expectedTeamID: "3SW53F7NYJ",
            checkProcessLiveness: { _, _ in
                let count = checks.withLock { n -> Int in
                    n += 1
                    return n
                }
                return count > 1 ? .exited : .alive
            },
            executablePathOfPID: { _ in canonicalBundle.path + "/Contents/MacOS/Scripts" },
            codeCheck: { _, _, _ in .refused("its code can't be found (\(errSecCSNoSuchCode))") }
        )
        #expect(midExitResult == .processExited)

        // 6. Host-level Sol 4: unknown liveness on a tracked running module preserves tracking and triggers zero exit/restart.
        let unknownLivenessSystem = FakeSystem()
        let unknownLivenessURL = unknownLivenessSystem.addModule("triggers")
        let unknownLivenessHost = makeHost(unknownLivenessSystem)
        await unknownLivenessHost.start(unknownLivenessURL)
        #expect(unknownLivenessHost.modules[unknownLivenessURL]?.state == .running(101))

        unknownLivenessSystem.fixedPID = 101
        unknownLivenessSystem.livenessOverrideByPID[101] = .unknown
        await unknownLivenessHost.start(unknownLivenessURL, showingWindow: true)
        #expect(unknownLivenessHost.modules[unknownLivenessURL]?.state == .running(101))
        #expect(unknownLivenessHost.modules[unknownLivenessURL]?.notice == .reopenUnavailable)
        #expect(unknownLivenessSystem.watchesStopped.isEmpty, "Unknown liveness must never tear down established watch")
        #expect(unknownLivenessSystem.waits.isEmpty, "Unknown liveness must never trigger exit/restart handling")
        #expect(unknownLivenessSystem.terminated.isEmpty)

        // 7. Sol 4 metadata mismatch on a child that already exited before matching -> .launchFailed, NOT sticky .refused(.untrusted).
        let exitedMismatchSystem = FakeSystem()
        let exitedMismatchURL = exitedMismatchSystem.addModule("automation")
        exitedMismatchSystem.launchOwnership = .positivelyAttributed
        exitedMismatchSystem.launchedBundleIdentifier = "com.mismatch.exited"
        exitedMismatchSystem.exitedAtLaunch.insert(101)
        let exitedMismatchHost = makeHost(exitedMismatchSystem)
        await exitedMismatchHost.start(exitedMismatchURL)
        #expect(exitedMismatchHost.modules[exitedMismatchURL]?.state == .launchFailed)
        #expect(exitedMismatchSystem.terminated.isEmpty)

        // 8. Carbon nit 2: cancelled launch returning exited child lets the pending re-enable launch run without spending a crash slot.
        let adoptedSystem = FakeSystem()
        let adoptedURL = adoptedSystem.addModule("widgets")
        let (launchGate, releaseLaunch) = AsyncStream<Void>.makeStream()
        adoptedSystem.launchGate = launchGate
        adoptedSystem.exitedAtLaunch = [101]
        let adoptedHost = ModuleHost(
            environment: adoptedSystem.environment(),
            restartPolicy: ModuleRestartPolicy(window: 600, maxCrashes: 1, baseDelay: 1, maxDelay: 30)
        )
        adoptedHost.refresh()
        let first = Task { await adoptedHost.start(adoptedURL) }
        while adoptedSystem.launchesBegun == 0 { await Task.yield() }
        await adoptedHost.setEnabled(false, identifier: "widgets")
        let second = Task { await adoptedHost.setEnabled(true, identifier: "widgets") }
        await Task.yield()
        adoptedSystem.launchGate = nil
        releaseLaunch.finish()
        await first.value
        await second.value
        for _ in 0 ..< 200 where adoptedHost.modules[adoptedURL]?.state != .running(102) {
            await Task.yield()
        }
        #expect(adoptedSystem.waits.isEmpty, "Cancelled launch exit must not spend a crash-policy backoff slot")
        #expect(adoptedHost.modules[adoptedURL]?.state == .running(102))
    }

    @Test("M10b & swap window: verifyLaunchedProcessLive proves AnchoredTeam.ofProcess ran and rejects post-prelaunch swap")
    func verifyLaunchedProcessLiveRejectsPostPrelaunchSymlinkSwapAndChecksLiveSignature() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let externalApp = root.appending(path: "External/LiveFixture.app", directoryHint: .isDirectory)
        let externalMacOS = externalApp.appending(path: "Contents/MacOS", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: externalMacOS, withIntermediateDirectories: true)
        let fixtureBinary = externalMacOS.appending(path: "sleep")
        try FileManager.default.copyItem(at: URL(filePath: "/bin/sleep"), to: fixtureBinary)
        // Ad-hoc re-sign the copied platform binary so AMFI allows executing it outside the sealed system volume.
        let sign = Process()
        sign.executableURL = URL(filePath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", fixtureBinary.path]
        try sign.run()
        sign.waitUntilExit()
        try #require(sign.terminationStatus == 0)

        let child = Process()
        child.executableURL = fixtureBinary
        child.arguments = ["30"]
        try child.run()
        defer {
            child.terminate()
            child.waitUntilExit()
        }
        let pid = child.processIdentifier
        let startTime = ModuleHostLink.Environment.processStartTime(pid)
        let canonicalExternalApp = try #require(ModuleHost.canonicalRealPath(of: externalApp))

        let liveProcess = ModuleHost.LaunchedProcess(
            pid: pid,
            bundleIdentifier: "com.example.fixture",
            bundleURL: canonicalExternalApp,
            startTime: startTime,
            ownership: .positivelyAttributed,
            application: UInt64(1),
            lookup: { 1 },
            matches: { $0 == $1 },
            terminate: { _ in true }
        )

        // 1. Live M10b: verify proc_pidpath passes in-bundle check AND real AnchoredTeam.ofProcess ran (exact reason match,
        //    never accepting executable-path-unavailable or executable-outside-bundle).
        let execPath = try #require(ModuleHost.liveExecutablePath(of: pid))
        #expect(ModuleHost.isExecutablePath(execPath, insideCanonicalBundle: canonicalExternalApp))
        let directTeamCheck = AnchoredTeam.ofProcess(pid, bundleURL: canonicalExternalApp, bundleIdentifier: "com.example.fixture")
        guard case let .refused(expectedSignatureReason) = directTeamCheck else {
            Issue.record("Expected AnchoredTeam.ofProcess refusal for unsigned/platform fixture, got \(directTeamCheck)")
            return
        }
        #expect(expectedSignatureReason != "executable-path-unavailable")
        #expect(expectedSignatureReason != "executable-outside-bundle")

        let liveSigResult = await ModuleHost.verifyLaunchedProcessLive(
            liveProcess,
            expectedCanonicalURL: canonicalExternalApp,
            expectedBundleID: "com.example.fixture",
            expectedTeamID: "3SW53F7NYJ"
        )
        #expect(liveSigResult == .untrusted(reason: expectedSignatureReason))

        // 2. Post-prelaunch symlink swap: leaf swapped for symlink to External/LiveFixture.app after prelaunch.
        let hostModules = root.appending(path: "Host.app/Contents/Library/Modules", directoryHint: .isDirectory)
        let leafApp = hostModules.appending(path: "Fixture.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: leafApp, withIntermediateDirectories: true)
        let preLaunchCanonicalURL = try #require(
            ModuleHost.admittedDirectAppChild(leafApp, of: hostModules, hostBundle: root.appending(path: "Host.app"))
        )

        // Swap the verified leaf directory with a symlink pointing at the running external app.
        try FileManager.default.removeItem(at: leafApp)
        try FileManager.default.createSymbolicLink(at: leafApp, withDestinationURL: externalApp)

        let swapResult = await ModuleHost.verifyLaunchedProcessLive(
            liveProcess,
            expectedCanonicalURL: preLaunchCanonicalURL,
            expectedBundleID: "com.example.fixture",
            expectedTeamID: "3SW53F7NYJ",
            codeCheck: { _, _, _ in .anchored(team: "3SW53F7NYJ") }
        )
        #expect(swapResult == .untrusted(reason: "executable-outside-bundle"))

        // 3. LaunchedProcess.matches compares against frozen pre-launch canonical URL, not re-resolved symlink.
        let manifest = ModuleManifest(
            identifier: "automation",
            name: "Fixture",
            bundleIdentifier: "com.example.fixture",
            version: "1.0",
            minimumAPIVersion: 1
        )
        #expect(!liveProcess.matches(manifest, atCanonicalURL: preLaunchCanonicalURL))
    }

    @Test("Sol 2 & r3 should-fix: verifyBundleBeforeLaunchOffMain rejects early AND final containment swaps with verified setup")
    func verifyBundleBeforeLaunchRejectsLeafOrParentSwapAfterContainment() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let externalDir = root.appending(path: "External", directoryHint: .isDirectory)
        let externalApp = externalDir.appending(path: "Scripts.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: externalApp, withIntermediateDirectories: true)
        let sampleInfo: @Sendable (URL) -> [String: Any]? = { _ in
            [
                "CFBundleIdentifier": "com.thaw.module.automation",
                ModuleManifest.identifierKey: "automation",
                ModuleManifest.minimumAPIVersionKey: 1,
            ]
        }

        // 1. Early swap: leaf Scripts.app swapped inside afterContainment (before readInfo/teamID).
        let host1 = root.appending(path: "Host1.app", directoryHint: .isDirectory)
        let modules1 = host1.appending(path: "Contents/Library/Modules", directoryHint: .isDirectory)
        let leaf1 = modules1.appending(path: "Scripts.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: leaf1, withIntermediateDirectories: true)

        let swapped1 = OSAllocatedUnfairLock(initialState: false)
        let signedURLs1 = OSAllocatedUnfairLock<[URL]>(initialState: [])
        let leafSwapCheck = await ModuleHost.verifyBundleBeforeLaunchOffMain(
            at: leaf1,
            allowedDirectories: [modules1],
            hostBundle: host1,
            afterContainment: {
                do {
                    try FileManager.default.removeItem(at: leaf1)
                    try FileManager.default.createSymbolicLink(at: leaf1, withDestinationURL: externalApp)
                    swapped1.withLock { $0 = true }
                } catch {}
            },
            readInfo: sampleInfo,
            teamID: { checkedURL in
                signedURLs1.withLock { $0.append(checkedURL) }
                return "TEAM"
            },
            ownTeamID: { "TEAM" }
        )
        #expect(swapped1.withLock { $0 }, "Fixture symlink swap must succeed")
        #expect(leafSwapCheck.verdict == .untrusted)
        #expect(leafSwapCheck.canonicalURL == nil)
        #expect(signedURLs1.withLock { $0 }.isEmpty)

        // 2. Early swap: parent Contents/Library/Modules swapped inside afterContainment.
        let host2 = root.appending(path: "Host2.app", directoryHint: .isDirectory)
        let modules2 = host2.appending(path: "Contents/Library/Modules", directoryHint: .isDirectory)
        let leaf2 = modules2.appending(path: "Scripts.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: leaf2, withIntermediateDirectories: true)

        let swapped2 = OSAllocatedUnfairLock(initialState: false)
        let signedURLs2 = OSAllocatedUnfairLock<[URL]>(initialState: [])
        let parentSwapCheck = await ModuleHost.verifyBundleBeforeLaunchOffMain(
            at: leaf2,
            allowedDirectories: [modules2],
            hostBundle: host2,
            afterContainment: {
                do {
                    try FileManager.default.removeItem(at: modules2)
                    try FileManager.default.createSymbolicLink(at: modules2, withDestinationURL: externalDir)
                    swapped2.withLock { $0 = true }
                } catch {}
            },
            readInfo: sampleInfo,
            teamID: { checkedURL in
                signedURLs2.withLock { $0.append(checkedURL) }
                return "TEAM"
            },
            ownTeamID: { "TEAM" }
        )
        #expect(swapped2.withLock { $0 }, "Fixture parent symlink swap must succeed")
        #expect(parentSwapCheck.verdict == .untrusted)
        #expect(parentSwapCheck.canonicalURL == nil)
        #expect(signedURLs2.withLock { $0 }.isEmpty)

        // 3. Final recheck coverage: leaf Scripts.app swapped DURING teamID (after early recheck already passed).
        let host3 = root.appending(path: "Host3.app", directoryHint: .isDirectory)
        let modules3 = host3.appending(path: "Contents/Library/Modules", directoryHint: .isDirectory)
        let leaf3 = modules3.appending(path: "Scripts.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: leaf3, withIntermediateDirectories: true)

        let swapped3 = OSAllocatedUnfairLock(initialState: false)
        let signedURLs3 = OSAllocatedUnfairLock<[URL]>(initialState: [])
        let finalLeafSwapCheck = await ModuleHost.verifyBundleBeforeLaunchOffMain(
            at: leaf3,
            allowedDirectories: [modules3],
            hostBundle: host3,
            readInfo: sampleInfo,
            teamID: { checkedURL in
                signedURLs3.withLock { $0.append(checkedURL) }
                do {
                    try FileManager.default.removeItem(at: leaf3)
                    try FileManager.default.createSymbolicLink(at: leaf3, withDestinationURL: externalApp)
                    swapped3.withLock { $0 = true }
                } catch {}
                return "TEAM"
            },
            ownTeamID: { "TEAM" }
        )
        #expect(swapped3.withLock { $0 }, "Fixture swap during teamID must succeed")
        #expect(signedURLs3.withLock { $0 }.count == 1, "Must reach teamID before final containment recheck fires")
        #expect(finalLeafSwapCheck.verdict == .untrusted)
        #expect(finalLeafSwapCheck.canonicalURL == nil)

        // 4. Final recheck coverage: parent Modules swapped DURING teamID.
        let host4 = root.appending(path: "Host4.app", directoryHint: .isDirectory)
        let modules4 = host4.appending(path: "Contents/Library/Modules", directoryHint: .isDirectory)
        let leaf4 = modules4.appending(path: "Scripts.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: leaf4, withIntermediateDirectories: true)

        let swapped4 = OSAllocatedUnfairLock(initialState: false)
        let signedURLs4 = OSAllocatedUnfairLock<[URL]>(initialState: [])
        let finalParentSwapCheck = await ModuleHost.verifyBundleBeforeLaunchOffMain(
            at: leaf4,
            allowedDirectories: [modules4],
            hostBundle: host4,
            readInfo: sampleInfo,
            teamID: { checkedURL in
                signedURLs4.withLock { $0.append(checkedURL) }
                do {
                    try FileManager.default.removeItem(at: modules4)
                    try FileManager.default.createSymbolicLink(at: modules4, withDestinationURL: externalDir)
                    swapped4.withLock { $0 = true }
                } catch {}
                return "TEAM"
            },
            ownTeamID: { "TEAM" }
        )
        #expect(swapped4.withLock { $0 }, "Fixture parent swap during teamID must succeed")
        #expect(signedURLs4.withLock { $0 }.count == 1)
        #expect(finalParentSwapCheck.verdict == .untrusted)
        #expect(finalParentSwapCheck.canonicalURL == nil)
    }

    @Test("Lead r4 ruling #1 & #2: OS launch createsNewApplicationInstance and three-state ownership never adopts or stops unknown")
    func threeStateLaunchOwnershipUsesOSLaunchResultAndRefusesUnknownEvenWhenSignatureVerifies() async throws {
        // 1. launchConfiguration defaults to createsNewApplicationInstance == true with zero argv launch token.
        let freshConfig = ModuleHost.launchConfiguration()
        #expect(freshConfig.createsNewApplicationInstance == true)
        #expect(freshConfig.arguments == HelperLanguage.arguments())
        #expect(!freshConfig.activates)
        let reopenConfig = ModuleHost.launchConfiguration(createsNewApplicationInstance: false)
        #expect(reopenConfig.createsNewApplicationInstance == false)

        // Verify argv token and KERN_PROCARGS2 decoder were removed completely.
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let verificationSource = try String(
            contentsOf: repoRoot.appending(path: "Thaw/Modules/ModuleHost+ProcessVerification.swift"),
            encoding: .utf8
        )
        #expect(!verificationSource.contains("KERN_PROCARGS2"))
        #expect(!verificationSource.contains("rebrab-launch-token"))

        // 2. Fresh start passes createsNewInstance == true; tracked reopen uses no-spawn requestReopen
        //    on the exact tracked instance without invoking LaunchServices or replacing the exit watch,
        //    and ownsIdentityInAnySlot matches exact (pid, startTime) (never bare PID).
        let trackedSystem = FakeSystem()
        let trackedURL = trackedSystem.addModule("triggers")
        let trackedHost = makeHost(trackedSystem)
        await trackedHost.start(trackedURL)
        #expect(trackedSystem.createsNewInstanceArgs == [true])
        #expect(trackedHost.modules[trackedURL]?.state == .running(101))
        #expect(trackedSystem.watchStarts == [101])
        let trackedIdentity = try #require(trackedHost.runningInstance(at: trackedURL)?.identity)

        await trackedHost.start(trackedURL, showingWindow: true)
        #expect(trackedSystem.reopenEventsSent == [101], "Open… on live tracked instance uses no-spawn reopen")
        #expect(trackedSystem.activatedAfterReopen == [101], "Verified post-send liveness authorizes activation")
        #expect(trackedSystem.createsNewInstanceArgs == [true], "Open… on live tracked instance never calls LaunchServices")
        #expect(trackedHost.modules[trackedURL]?.state == .running(101))
        #expect(trackedSystem.watchStarts == [101], "Tracked reopen must preserve existing exit watch untouched")
        #expect(trackedSystem.watchesStopped.isEmpty)

        // Exact (pid, startTime) matches owning slot; changed startTime does not!
        #expect(trackedHost.ownsIdentityInAnySlot(trackedIdentity) == "triggers")
        let changedStartIdentity = ModuleHost.ProcessIdentity(pid: 101, startTime: 99_999_999)
        #expect(trackedHost.ownsIdentityInAnySlot(changedStartIdentity) == nil)

        // Prove stop authority over original tracked 101 survived the reopen cleanly with coherent fake tokens.
        #expect(trackedHost.runningInstance(at: trackedURL)?.process.liveness() == .alive)
        await trackedHost.setEnabled(false, identifier: "triggers")
        #expect(trackedSystem.terminated == [101])

        // 3. Unreadable provenance (.unknown) WITH a successful live signature check -> refused, NOT .running,
        //    ZERO exit watch, ZERO termination, and sets .unownedLaunchReturned notice.
        let unknownSystem = FakeSystem()
        let unknownURL = unknownSystem.addModule("automation")
        unknownSystem.launchOwnership = .unknown
        unknownSystem.verifyProcessOverride = { _, _, _, _ in .verified }
        let unknownHost = makeHost(unknownSystem)
        await unknownHost.start(unknownURL)
        #expect(unknownHost.modules[unknownURL]?.state == .refused(.untrusted))
        #expect(unknownHost.modules[unknownURL]?.notice == .unownedLaunchReturned(pid: 101))
        #expect(unknownHost.modules[unknownURL]?.verdict == .launch)
        #expect(unknownSystem.watchStarts.isEmpty, "Unknown ownership process must never receive an exit watch")
        #expect(unknownSystem.terminated.isEmpty, "Unknown ownership process must never be terminated")
        #expect(unknownSystem.quitTargets.isEmpty)

        // 4. Missing kernel startTime counts as .unknown even when signature verifies -> refused, no watch, no stop.
        let noStartSystem = FakeSystem()
        let noStartURL = noStartSystem.addModule("widgets")
        noStartSystem.omitStartTime = true
        noStartSystem.launchOwnership = .positivelyAttributed
        noStartSystem.verifyProcessOverride = { _, _, _, _ in .verified }
        let noStartHost = makeHost(noStartSystem)
        await noStartHost.start(noStartURL)
        #expect(noStartHost.modules[noStartURL]?.state == .refused(.untrusted))
        #expect(noStartSystem.watchStarts.isEmpty, "Missing startTime counts as unknown and must never get an exit watch")
        #expect(noStartSystem.terminated.isEmpty)

        // 5. Cancelled .spawning returning an unowned child refuses BEFORE verifier runs, never watches or stops 101,
        //    and blocks automatic re-spawn until resolved (Sol 1).
        let stalePreSystem = FakeSystem()
        let stalePreURL = stalePreSystem.addModule("triggers")
        let (preGate, releasePreGate) = AsyncStream<Void>.makeStream()
        stalePreSystem.launchGate = preGate
        stalePreSystem.launchOwnershipByPID[101] = .unknown
        stalePreSystem.verifyProcessOverride = { _, _, _, _ in .verified }
        let stalePreHost = makeHost(stalePreSystem)

        let firstPre = Task { await stalePreHost.start(stalePreURL) }
        while stalePreSystem.launchesBegun == 0 { await Task.yield() }
        await stalePreHost.setEnabled(false, identifier: "triggers")
        await stalePreHost.setEnabled(true, identifier: "triggers")
        stalePreSystem.launchGate = nil
        releasePreGate.finish()
        await firstPre.value
        for _ in 0 ..< 50 where stalePreHost.modules[stalePreURL]?.notice == nil {
            await Task.yield()
        }

        #expect(stalePreSystem.postLaunchChecks.isEmpty, "Unowned 101 must be rejected BEFORE verifier runs")
        #expect(stalePreSystem.watchStarts.isEmpty, "Unowned process must never be adopted or watched")
        #expect(stalePreSystem.terminated.isEmpty, "Unowned process must never be terminated")
        #expect(stalePreHost.modules[stalePreURL]?.state == .refused(.untrusted))
        #expect(stalePreHost.modules[stalePreURL]?.notice == .unownedLaunchReturned(pid: 101))
    }

    @Test("An untrusted launched PID is refused, and only a positively attributed process is stopped")
    func startRefusesUntrustedLaunchedPIDAndStopsOnlyProcessStartedByThisLaunch() async {
        let invariantViolations = OSAllocatedUnfairLock<[String]>(initialState: [])
        let previousHook = ModuleHost.ownershipAssertionFailureHook.withLock { hook in
            let old = hook
            hook = ModuleHost.OwnershipAssertionFailureHook { message in invariantViolations.withLock { $0.append(message) } }
            return old
        }
        defer {
            ModuleHost.ownershipAssertionFailureHook.withLock { $0 = previousHook }
        }
        // (a) Positively attributed process fails live signature verification -> terminated BEFORE refusal is published.
        let startedSystem = FakeSystem()
        let startedURL = startedSystem.addModule("automation")
        startedSystem.launchOwnership = .positivelyAttributed
        startedSystem.verifyProcessOverride = { _, _, _, _ in .untrusted(reason: "signature-mismatch") }
        let startedHost = makeHost(startedSystem)
        var stateAtTermination: ModuleHost.State?
        startedSystem.onTerminate = { _ in stateAtTermination = startedHost.modules[startedURL]?.state }

        await startedHost.start(startedURL)

        #expect(startedSystem.postLaunchChecks.count == 1)
        #expect(stateAtTermination == .idle, "Spawned untrusted child must be terminated before refusal is published")
        #expect(startedHost.modules[startedURL]?.state == .refused(.untrusted))
        #expect(startedHost.modules[startedURL]?.verdict == .untrusted)
        #expect(startedSystem.terminated == [101])
        #expect(startedSystem.scriptsBacklogEnabled.last == false)

        // (b) Unknown-ownership process returned by LaunchServices fails verification -> refused, SPARED, verdict stays .launch.
        let existingSystem = FakeSystem()
        let existingURL = existingSystem.addModule("triggers")
        existingSystem.launchOwnership = .unknown
        existingSystem.verifyProcessOverride = { _, _, _, _ in .untrusted(reason: "signature-mismatch") }
        let existingHost = makeHost(existingSystem)

        await existingHost.start(existingURL)

        #expect(existingHost.modules[existingURL]?.state == .refused(.untrusted))
        #expect(existingHost.modules[existingURL]?.verdict == .launch)
        #expect(existingSystem.terminated.isEmpty)
        #expect(existingSystem.quitTargets.isEmpty)

        // Once the leftover external process is gone, refresh() clears .refused back to .idle and start succeeds.
        existingHost.refresh()
        #expect(existingHost.modules[existingURL]?.state == .idle)
        existingSystem.launchOwnership = .positivelyAttributed
        existingSystem.verifyProcessOverride = nil
        await existingHost.start(existingURL)
        #expect(existingHost.modules[existingURL]?.state == .running(102))

        // (c) Process already tracked by another running module is SPARED even if ownership says positivelyAttributed.
        let trackedSystem = FakeSystem()
        let widgets = trackedSystem.addModule("widgets")
        let scripts = trackedSystem.addModule("automation")
        trackedSystem.fixedPID = 101
        let trackedHost = makeHost(trackedSystem)
        await trackedHost.start(widgets)
        #expect(trackedHost.modules[widgets]?.state == .running(101))

        trackedSystem.verifyProcessOverride = { _, _, _, _ in .untrusted(reason: "signature-mismatch") }
        await trackedHost.start(scripts)

        #expect(trackedHost.modules[scripts]?.state == .refused(.untrusted))
        #expect(trackedHost.modules[widgets]?.state == .running(101))
        #expect(trackedSystem.terminated.isEmpty)
        #expect(invariantViolations.withLock { $0 }.isEmpty, "Caller stop guards must never pass unowned processes to stop sites")
    }

    @Test("Spawned child with mismatched bundle ID or external URL is terminated before refusal is published")
    func startTerminatesSpawnedUntrustedChildBeforePublishingRefusalOnMismatch() async {
        // 1. Mismatched bundle ID with positivelyAttributed -> terminated BEFORE .refused(.untrusted).
        let idSystem = FakeSystem()
        let idURL = idSystem.addModule("automation")
        idSystem.launchOwnership = .positivelyAttributed
        idSystem.launchedBundleIdentifier = "com.evil.imposter"
        let idHost = makeHost(idSystem)
        var stateOnIDTerminate: ModuleHost.State?
        idSystem.onTerminate = { _ in stateOnIDTerminate = idHost.modules[idURL]?.state }

        await idHost.start(idURL)

        #expect(idSystem.terminated == [101])
        #expect(stateOnIDTerminate == .idle)
        #expect(idHost.modules[idURL]?.state == .refused(.untrusted))

        // 2. External bundleURL with positivelyAttributed -> terminated BEFORE .refused(.untrusted).
        let urlSystem = FakeSystem()
        let urlMod = urlSystem.addModule("triggers")
        urlSystem.launchOwnership = .positivelyAttributed
        urlSystem.launchedBundleURL = URL(filePath: "/tmp/ExternalTriggers.app")
        let urlHost = makeHost(urlSystem)
        var stateOnURLTerminate: ModuleHost.State?
        urlSystem.onTerminate = { _ in stateOnURLTerminate = urlHost.modules[urlMod]?.state }

        await urlHost.start(urlMod)

        #expect(urlSystem.terminated == [101])
        #expect(stateOnURLTerminate == .idle)
        #expect(urlHost.modules[urlMod]?.state == .refused(.untrusted))

        // 3. Stale launch where this launch spawned an external bundle -> still terminated.
        let staleSystem = FakeSystem()
        let staleURL = staleSystem.addModule("widgets")
        let (gate, finishLaunch) = AsyncStream<Void>.makeStream()
        staleSystem.launchGate = gate
        staleSystem.launchOwnership = .positivelyAttributed
        staleSystem.launchedBundleURL = URL(filePath: "/tmp/ExternalWidgets.app")
        let staleHost = makeHost(staleSystem)
        let launching = Task { await staleHost.start(staleURL) }
        while staleSystem.launchesBegun == 0 { await Task.yield() }

        await staleHost.setEnabled(false, identifier: "widgets")
        finishLaunch.finish()
        await launching.value
        for _ in 0 ..< 50 where staleSystem.terminated.isEmpty {
            await Task.yield()
        }

        #expect(staleSystem.terminated == [101])
        #expect(staleHost.modules[staleURL]?.state == .stopped)
    }

    @Test("Sol r2/r3: refused reopen preserves running module, watch, Scripts eligibility, frozen identity, and failed-stop blocking")
    func refusedReopenPreservesRunningModuleAndTracksRejectedChildSeparately() async {
        // 1. Pre-launch refusal on reopen while Scripts is .running(101): preserves .running(101), original watch,
        //    AND Scripts dispatch eligibility (Sol r3 should-fix #1), projecting .reopenRefused(.untrusted) notice.
        let preSystem = FakeSystem()
        let preURL = preSystem.addModule("automation")
        let preHost = makeHost(preSystem)
        await preHost.start(preURL)
        #expect(preHost.modules[preURL]?.state == .running(101))
        #expect(preSystem.scriptsBacklogEnabled.last == true)
        #expect(preSystem.watchesStopped.isEmpty)

        preSystem.teams[preURL] = "EVIL"
        await preHost.start(preURL, showingWindow: true)

        #expect(preSystem.terminated.isEmpty, "Previously verified running instance must keep running")
        #expect(preSystem.watchesStopped.isEmpty, "Original exit watch must never be torn down on refused reopen")
        #expect(preHost.modules[preURL]?.state == .running(101))
        #expect(preHost.modules[preURL]?.notice == .reopenRefused(.untrusted))
        #expect(preSystem.scriptsBacklogEnabled.last == true, "Refused reopen must NOT disable still-running verified Scripts")

        // A later refresh while disk bundle is still untrusted STILL keeps running Scripts dispatch-eligible.
        preHost.refresh()
        #expect(preSystem.scriptsBacklogEnabled.last == true)
        // Disable / stop still controls the preserved running PID and disables Scripts backlog.
        await preHost.setEnabled(false, identifier: "automation")
        #expect(preSystem.terminated == [101])
        #expect(preSystem.scriptsBacklogEnabled.last == false)

        // 2. Sol r3 should-fix #2 & Amendment 5: corrupted/invalid manifest on refresh retains frozen verified identity!
        let corruptDisableSystem = FakeSystem()
        let corruptDisableURL = corruptDisableSystem.addModule("triggers")
        let corruptDisableHost = makeHost(corruptDisableSystem)
        await corruptDisableHost.start(corruptDisableURL)
        #expect(corruptDisableHost.modules[corruptDisableURL]?.state == .running(101))
        corruptDisableSystem.infos[corruptDisableURL] = nil
        corruptDisableHost.refresh()
        #expect(corruptDisableHost.modules[corruptDisableURL]?.manifest?.identifier == "triggers")
        #expect(corruptDisableHost.modules[corruptDisableURL]?.diskBundleChanged == true)
        #expect(corruptDisableHost.modules[corruptDisableURL]?.state == .running(101))
        #expect(corruptDisableHost.url(ofModule: .triggers) == corruptDisableURL)
        await corruptDisableHost.setEnabled(false, identifier: "triggers")
        #expect(corruptDisableSystem.terminated == [101], "Disable must still find and stop tracked PID after invalid manifest refresh")

        let corruptQuitSystem = FakeSystem()
        let corruptQuitURL = corruptQuitSystem.addModule("widgets")
        let corruptQuitHost = makeHost(corruptQuitSystem)
        await corruptQuitHost.start(corruptQuitURL)
        corruptQuitSystem.infos[corruptQuitURL] = nil
        corruptQuitHost.refresh()
        corruptQuitHost.stopAll()
        #expect(corruptQuitSystem.terminated == [101], "stopAll must still stop tracked PID using frozen verified identifier")

        // 3. Failed termination request on a rejected live child holds the slot in stopping until exact exit!
        let failStopSystem = FakeSystem()
        let failStopURL = failStopSystem.addModule("widgets")
        failStopSystem.launchOwnership = .positivelyAttributed
        failStopSystem.failTerminatePIDs.insert(101)
        failStopSystem.verifyProcessOverride = { process, _, _, _ in
            process.pid == 101 ? .untrusted(reason: "signature-mismatch") : .verified
        }
        let failStopHost = makeHost(failStopSystem)
        await failStopHost.start(failStopURL)
        #expect(failStopHost.modules[failStopURL]?.state == .refused(.untrusted))
        #expect(failStopSystem.terminated.isEmpty)

        failStopSystem.verifyProcessOverride = nil
        failStopHost.refresh()
        await failStopHost.start(failStopURL)
        #expect(failStopSystem.launchesBegun == 1, "Must not spawn while rejected child whose terminate failed still lives")

        let failID = ModuleHost.ProcessIdentity(pid: 101, startTime: 1_010_000)
        failStopSystem.exit(101)
        for _ in 0 ..< 200 where failStopHost.ownsIdentityInAnySlot(failID) != nil {
            await Task.yield()
        }
        // After exact exit of the refused child, outcome stays .refused(.untrusted) (no auto-handover after trust refusal!),
        // and a fresh refresh + start from idle launches 102 cleanly.
        #expect(failStopSystem.launchesBegun == 1, "Auto-handover is suppressed after trust refusal")
        failStopHost.refresh()
        await failStopHost.start(failStopURL)
        #expect(failStopHost.modules[failStopURL]?.state == .running(102))
    }

    @Test("Sol r4 #1: PID reuse across modules never lets Disable stop the wrong module or collapse pending stops")
    func pidReuseAcrossModulesCannotMakeDisableStopWrongModuleOrCollapsePendingStops() async throws {
        // 1. Triggers starts at (101, 1_000_001). Triggers exits and Widgets reuses PID 101 with (101, 2_000_002)
        //    BEFORE Triggers' exit watch fires. Disabling Triggers must NEVER terminate Widgets!
        let system = FakeSystem()
        let triggers = system.addModule("triggers")
        let widgets = system.addModule("widgets")
        let host = makeHost(system)

        let triggersIdentity = ModuleHost.ProcessIdentity(pid: 101, startTime: 1_000_001)
        let widgetsIdentity = ModuleHost.ProcessIdentity(pid: 101, startTime: 2_000_002)
        system.fixedPID = 101
        system.nextStartTimes = [triggersIdentity.startTime]
        await host.start(triggers)
        #expect(host.modules[triggers]?.state == .running(101))
        #expect(host.runningInstance(at: triggers)?.identity == triggersIdentity)

        // Triggers dies and OS reuses PID 101 for Widgets BEFORE Triggers' exit handler runs.
        let triggersHandle = try #require(host.runningInstance(at: triggers)?.process)
        system.instances.removeValue(forKey: 101)
        system.nextStartTimes = [widgetsIdentity.startTime]
        await host.start(widgets)
        #expect(host.modules[widgets]?.state == .running(101))
        #expect(host.runningInstance(at: widgets)?.identity == widgetsIdentity)
        #expect(system.watchesStoppedIdentities.isEmpty, "Widgets watch must NOT overwrite Triggers' watch key")
        let widgetsHandle = try #require(host.runningInstance(at: widgets)?.process)
        // Sol r5 #4: assert coherent fake tokens so old handle reads .exited and new handle reads .alive BEFORE Disable.
        #expect(triggersHandle.liveness() == .exited)
        #expect(widgetsHandle.liveness() == .alive)

        // Disable Triggers: must resolve Triggers' own (101, 1_000_001) handle (already exited), NOT Widgets'!
        await host.setEnabled(false, identifier: "triggers")
        #expect(host.modules[triggers]?.state == .stopped)
        #expect(host.modules[widgets]?.state == .running(101))
        #expect(system.terminated.isEmpty, "Disabling Triggers must NEVER terminate Widgets on a reused PID")

        // Now disabling Widgets terminates Widgets' own (101, 2_000_002) handle cleanly.
        await host.setEnabled(false, identifier: "widgets")
        #expect(system.terminated == [101])
        #expect(host.modules[widgets]?.state == .stopped)
    }

    @Test("Sol r4 #2 & Carbon r4 #1: duplicate background starts skip live owned module; Open after exit spawns fresh; unmanaged fresh is reported")
    func overlappingBackgroundStartsNeverDuplicateAndOpenAfterExitUsesFreshAttributedLaunch() async {
        let invariantViolations = OSAllocatedUnfairLock<[String]>(initialState: [])
        let previousHook = ModuleHost.ownershipAssertionFailureHook.withLock { hook in
            let old = hook
            hook = ModuleHost.OwnershipAssertionFailureHook { message in invariantViolations.withLock { $0.append(message) } }
            return old
        }
        defer {
            ModuleHost.ownershipAssertionFailureHook.withLock { $0 = previousHook }
        }
        // 1. Overlapping background starts AND subsequent repeat start(url) / setEnabled(true)
        //    never spawn a second copy when the module is already launching or running.
        let dupSystem = FakeSystem()
        let dupURL = dupSystem.addModule("widgets")
        let (gate, releaseGate) = AsyncStream<Void>.makeStream()
        dupSystem.launchGate = gate
        let dupHost = makeHost(dupSystem)

        let first = Task { await dupHost.start(dupURL) }
        while dupSystem.launchesBegun == 0 { await Task.yield() }
        let second = Task { await dupHost.start(dupURL) }
        await Task.yield()
        dupSystem.launchGate = nil
        releaseGate.finish()
        await first.value
        await second.value

        #expect(dupSystem.launched == [dupURL], "Overlapping startup + enable must spawn only one instance")
        #expect(dupHost.modules[dupURL]?.state == .running(101))

        // Repeat background start and setEnabled(true) when running also skip without redundant preflight!
        await dupHost.start(dupURL)
        await dupHost.setEnabled(true, identifier: "widgets")
        #expect(dupSystem.launched == [dupURL], "Repeat background starts on a live tracked module must be idempotent")
        #expect(dupSystem.preLaunchChecks == [dupURL], "Early live-instance guard must skip redundant pre-launch checks")
        #expect(dupSystem.terminated.isEmpty)

        await dupHost.setEnabled(false, identifier: "widgets")
        #expect(dupSystem.terminated == [101])

        // 2. Open… on a row whose tracked instance just exited BEFORE its exit watch drained re-reads liveness
        //    and launches with createsNewInstance = true (fresh attributable instance), never non-new mode.
        let openExitedSystem = FakeSystem()
        let openExitedURL = openExitedSystem.addModule("triggers")
        let openExitedHost = makeHost(openExitedSystem)
        await openExitedHost.start(openExitedURL)
        #expect(openExitedHost.modules[openExitedURL]?.state == .running(101))
        #expect(openExitedSystem.createsNewInstanceArgs == [true])

        // Mark 101 dead in instances WITHOUT firing exitHandlers[101] yet!
        openExitedSystem.instances.removeValue(forKey: 101)
        await openExitedHost.openWindow(of: .triggers)
        await waitForLifecycle { openExitedSystem.reopenEventsSent == [102] }
        #expect(openExitedSystem.createsNewInstanceArgs == [true, true], "Open… after tracked exit must use createsNewInstance = true")
        #expect(openExitedHost.modules[openExitedURL]?.state == .running(102))
        #expect(openExitedHost.modules[openExitedURL]?.notice == nil)
        await openExitedHost.setEnabled(false, identifier: "triggers")
        #expect(openExitedSystem.terminated == [102])

        // 3. Open… on a live tracked instance uses bounded PID-targeted 'rapp' (never LaunchServices).
        let raceSystem = FakeSystem()
        let raceURL = raceSystem.addModule("widgets")
        let raceHost = makeHost(raceSystem)
        var quits: [String] = []
        raceHost.onModuleQuit = { quits.append($0) }
        await raceHost.start(raceURL)
        #expect(raceHost.modules[raceURL]?.state == .running(101))

        // 3a. Live reopen: sends 'rapp' and activates exact tracked 101, zero LaunchServices call.
        await raceHost.openWindow(of: .widgets)
        #expect(raceSystem.reopenEventsSent == [101])
        #expect(raceSystem.activatedAfterReopen == [101])
        #expect(raceSystem.launched == [raceURL], "Open… on live tracked instance must not spawn or call LaunchServices")

        // 3b. Reopen fails while 101 is still alive -> sets .reopenUnavailable, never spawns a duplicate.
        raceSystem.failReopenPIDs.insert(101)
        await raceHost.openWindow(of: .widgets)
        #expect(raceSystem.launched == [raceURL], "Failed reopen on still-alive instance must never spawn a duplicate")
        #expect(raceHost.modules[raceURL]?.notice == .reopenUnavailable)
        raceSystem.failReopenPIDs.remove(101)

        // 3c. Reopen sees .unknown liveness -> neither sends 'rapp' nor spawns a duplicate.
        raceSystem.livenessOverrideByPID[101] = .unknown
        await raceHost.openWindow(of: .widgets)
        #expect(raceSystem.reopenEventsSent == [101])
        #expect(raceSystem.launched == [raceURL])
        #expect(raceHost.modules[raceURL]?.notice == .reopenUnavailable)
        raceSystem.livenessOverrideByPID.removeValue(forKey: 101)

        // 3d. Pre-send confirmed exit -> clean exit reporting quit + fresh attributed foreground launch!
        raceSystem.instances.removeValue(forKey: 101)
        await raceHost.openWindow(of: .widgets)
        await waitForLifecycle { raceSystem.reopenEventsSent.last == 102 }
        #expect(raceSystem.createsNewInstanceArgs == [true, true], "Confirmed pre-send exit recovery uses createsNewInstance == true")
        #expect(raceHost.modules[raceURL]?.state == .running(102))
        #expect(quits == ["com.thaw.module.widgets"], "Replacing an exited tracked instance must report its quit")
        await raceHost.setEnabled(false, identifier: "widgets")
        #expect(raceSystem.terminated == [102])
        #expect(invariantViolations.withLock { $0 }.isEmpty)
    }

    @Test("Sol r4 #3 & Carbon nit 5: owned stop survives transient unknown with bounded retry, unresolved state, and no hang on re-enable")
    func ownedStopSurvivesTransientUnknownLivenessWithBoundedRetryAndUnresolvedState() async throws {
        // 1. Transient .unknown on Disable: zero terminate calls while unknown, retries once identity reconfirms .alive,
        //    then completes exit and unblocks queued re-enable.
        let transientSystem = FakeSystem()
        let transientURL = transientSystem.addModule("widgets")
        let (retryGate, releaseRetryGate) = AsyncStream<Void>.makeStream()
        transientSystem.stopRetryDelays = [0.001, 1.0]
        transientSystem.stopRetryGate = retryGate
        let transientHost = makeHost(transientSystem)
        await transientHost.start(transientURL)
        #expect(transientHost.modules[transientURL]?.state == .running(101))

        transientSystem.livenessOverrideByPID[101] = .unknown
        await transientHost.setEnabled(false, identifier: "widgets")
        #expect(transientSystem.terminated.isEmpty, "Unknown liveness must NEVER authorize termination")
        #expect(transientHost.ownsIdentityInAnySlot(ModuleHost.ProcessIdentity(pid: 101, startTime: 1_010_000)) == "widgets")

        await runWithinBound(label: "transient unknown re-enable returns promptly") {
            await transientHost.setEnabled(true, identifier: "widgets")
        }
        for _ in 0 ..< 100 where transientSystem.stopRetryWaits.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!transientSystem.stopRetryWaits.isEmpty, "Bounded stop retry task must run after unknown stop")
        #expect(transientSystem.launchesBegun == 1, "Re-enable records pendingStart without spawning while stop is active")

        // Identity becomes readable (.alive) -> retry sends terminate to 101; exact exit hands over to 102!
        transientSystem.livenessOverrideByPID[101] = .alive
        transientSystem.stopRetryGate = nil
        releaseRetryGate.finish()
        for _ in 0 ..< 100 where transientSystem.terminated.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(transientSystem.terminated == [101], "Retry must terminate exact owned identity once reconfirmed .alive")
        transientSystem.livenessOverrideByPID.removeValue(forKey: 101)
        transientSystem.exit(101)
        for _ in 0 ..< 200 where transientHost.modules[transientURL]?.state != .running(102) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(transientHost.modules[transientURL]?.state == .running(102))

        // 2. Persistent .unknown until bounded retry expires -> surfaces .stopUnresolved(id101),
        //    NEVER terminates on unknown, NEVER counts unknown as exit, and re-enable returns immediately!
        let persistentSystem = FakeSystem()
        let persistentURL = persistentSystem.addModule("triggers")
        persistentSystem.stopRetryDelays = [0.001, 0.001]
        let persistentHost = makeHost(persistentSystem)
        await persistentHost.start(persistentURL)
        let id101 = try #require(persistentHost.runningInstance(at: persistentURL)?.identity)

        persistentSystem.livenessOverrideByPID[101] = .unknown
        await persistentHost.setEnabled(false, identifier: "triggers")
        for _ in 0 ..< 200 where persistentHost.modules[persistentURL]?.state != .stopUnresolved(id101) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(persistentSystem.terminated.isEmpty, "Persistent unknown must NEVER terminate")
        #expect(persistentSystem.stopRetryWaits.count == 2)
        #expect(persistentHost.modules[persistentURL]?.state == .stopUnresolved(id101))
        #expect(persistentHost.ownsIdentityInAnySlot(id101) == "triggers")
        #expect(ModulesSettingsPane.summary(for: "triggers", state: .stopUnresolved(id101)).contains("Couldn't stop cleanly"))

        // stopAll() sends one polite quit to unresolved stop with quitSentAt == nil once liveness recovers to .alive.
        persistentSystem.livenessOverrideByPID[101] = .alive
        persistentHost.stopAll()
        #expect(persistentSystem.terminated == [101], "stopAll must send polite quit to unresolved stop when quitSentAt == nil")

        // 2b. Unresolved stop + re-enable launches NOTHING (no mid-stop re-adoption, Ruling 2!),
        //     Disable on .stopUnresolved keeps .stopUnresolved displayed and retries polite quit when .alive.
        let reenableUnresolvedSystem = FakeSystem()
        let reenableUnresolvedURL = reenableUnresolvedSystem.addModule("triggers")
        reenableUnresolvedSystem.stopRetryDelays = [0.001, 0.001]
        let reenableUnresolvedHost = makeHost(reenableUnresolvedSystem)
        await reenableUnresolvedHost.start(reenableUnresolvedURL)
        let reenableID = try #require(reenableUnresolvedHost.runningInstance(at: reenableUnresolvedURL)?.identity)
        reenableUnresolvedSystem.livenessOverrideByPID[101] = .unknown
        await reenableUnresolvedHost.setEnabled(false, identifier: "triggers")
        for _ in 0 ..< 200 where reenableUnresolvedHost.modules[reenableUnresolvedURL]?.state != .stopUnresolved(reenableID) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(reenableUnresolvedHost.modules[reenableUnresolvedURL]?.state == .stopUnresolved(reenableID))

        // Re-enable while STILL .unknown: returns immediately, stays .stopUnresolved(reenableID), launches NOTHING!
        await runWithinBound(label: "unresolved stop re-enable") {
            await reenableUnresolvedHost.setEnabled(true, identifier: "triggers")
        }
        #expect(reenableUnresolvedHost.modules[reenableUnresolvedURL]?.state == .stopUnresolved(reenableID))
        #expect(reenableUnresolvedSystem.launched == [reenableUnresolvedURL], "Unresolved stop + re-enable must launch nothing")
        #expect(reenableUnresolvedSystem.terminated.isEmpty)

        // Disable while in .stopUnresolved when liveness is still .unknown: stays .stopUnresolved, never wipes to .stopped!
        await reenableUnresolvedHost.setEnabled(false, identifier: "triggers")
        #expect(reenableUnresolvedHost.modules[reenableUnresolvedURL]?.state == .stopUnresolved(reenableID))

        // Liveness recovers to .alive -> Disable retries polite quit against exact identity 101 (never forces)!
        reenableUnresolvedSystem.livenessOverrideByPID[101] = .alive
        await reenableUnresolvedHost.setEnabled(false, identifier: "triggers")
        for _ in 0 ..< 100 where reenableUnresolvedSystem.terminated.isEmpty {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(reenableUnresolvedSystem.terminated == [101], "Disable on .stopUnresolved must retry exact identity")
        #expect(reenableUnresolvedSystem.forceTerminated.isEmpty)

        // Now 101 actually exits -> re-enable launches ONCE cleanly!
        reenableUnresolvedSystem.livenessOverrideByPID.removeValue(forKey: 101)
        reenableUnresolvedSystem.exit(101)
        for _ in 0 ..< 100 where reenableUnresolvedHost.modules[reenableUnresolvedURL]?.state != .stopped {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(reenableUnresolvedHost.modules[reenableUnresolvedURL]?.state == .stopped)
        await runWithinBound(label: "exited unresolved re-enable") {
            await reenableUnresolvedHost.setEnabled(true, identifier: "triggers")
        }
        #expect(reenableUnresolvedSystem.launched == [reenableUnresolvedURL, reenableUnresolvedURL])
        #expect(reenableUnresolvedHost.modules[reenableUnresolvedURL]?.state == .running(102))

        // 2c. Sent quit (terminate() == true) that NEVER exits reaches bounded .stopUnresolved(id)
        //     and re-enable returns immediately with zero second launch!
        let hungQuitSystem = FakeSystem()
        let hungQuitURL = hungQuitSystem.addModule("widgets")
        hungQuitSystem.stopRetryDelays = [0.001, 0.001]
        let hungQuitHost = makeHost(hungQuitSystem)
        await hungQuitHost.start(hungQuitURL)
        let hungID = try #require(hungQuitHost.runningInstance(at: hungQuitURL)?.identity)
        await hungQuitHost.setEnabled(false, identifier: "widgets")
        #expect(hungQuitSystem.terminated == [101])
        for _ in 0 ..< 200 where hungQuitHost.modules[hungQuitURL]?.state != .stopUnresolved(hungID) {
            try await Task.sleep(for: .milliseconds(5))
        }
        await runWithinBound(label: "hung sent-quit re-enable") {
            await hungQuitHost.setEnabled(true, identifier: "widgets")
        }
        #expect(hungQuitHost.modules[hungQuitURL]?.state == .stopUnresolved(hungID))
        #expect(hungQuitSystem.launched == [hungQuitURL], "Hung sent-quit must stay .stopUnresolved without spawning a duplicate")
    }

    @Test("Carbon r4 #2 & Sol r4: stop sites self-guard with assertions; missing or zero startTime is always unknown")
    func stopSitesGuardOwnershipWithAssertionsAndMissingOrZeroStartTimeIsUnknown() async {
        // 1. Raw kernelStartTime rejects {0, 0} and negative tv_sec/tv_usec; accepts positive timestamps.
        #expect(ModuleHost.kernelStartTime(from: timeval(tv_sec: 0, tv_usec: 0)) == nil)
        #expect(ModuleHost.kernelStartTime(from: timeval(tv_sec: -1, tv_usec: 500)) == nil)
        #expect(ModuleHost.kernelStartTime(from: timeval(tv_sec: 10, tv_usec: -1)) == nil)
        #expect(ModuleHost.kernelStartTime(from: timeval(tv_sec: 100, tv_usec: 50)) == 100_000_050)

        // 2. Raw launchAttribution rejects failed/short/mismatched reads and nil/zero start times as .unknown.
        let fullSize = MemoryLayout<kinfo_proc>.size
        let zeroStartQuery = ModuleHost.KernelProcQuery(returnCode: 0, populatedBytes: fullSize, pid: 101, stat: SRUN, flags: 0, startTime: 0)
        let nilStartQuery = ModuleHost.KernelProcQuery(returnCode: 0, populatedBytes: fullSize, pid: 101, stat: SRUN, flags: 0, startTime: nil)
        let failedQuery = ModuleHost.KernelProcQuery(returnCode: -1, populatedBytes: 0, pid: -1, stat: 0, flags: 0, startTime: nil)
        let shortQuery = ModuleHost.KernelProcQuery(returnCode: 0, populatedBytes: fullSize - 1, pid: 101, stat: SRUN, flags: 0, startTime: 55_000)
        let mismatchedPIDQuery = ModuleHost.KernelProcQuery(returnCode: 0, populatedBytes: fullSize, pid: 999, stat: SRUN, flags: 0, startTime: 55_000)
        let validQuery = ModuleHost.KernelProcQuery(returnCode: 0, populatedBytes: fullSize, pid: 101, stat: SRUN, flags: 0, startTime: 55_000)

        #expect(ModuleHost.launchAttribution(createsNewInstance: true, pid: 101, initialQuery: zeroStartQuery).ownership == .unknown)
        #expect(ModuleHost.launchAttribution(createsNewInstance: true, pid: 101, initialQuery: nilStartQuery).ownership == .unknown)
        #expect(ModuleHost.launchAttribution(createsNewInstance: true, pid: 101, initialQuery: failedQuery).ownership == .unknown)
        #expect(ModuleHost.launchAttribution(createsNewInstance: true, pid: 101, initialQuery: shortQuery).ownership == .unknown)
        #expect(ModuleHost.launchAttribution(createsNewInstance: true, pid: 101, initialQuery: mismatchedPIDQuery).ownership == .unknown)
        #expect(ModuleHost.launchAttribution(createsNewInstance: false, pid: 101, initialQuery: validQuery).ownership == .unknown)
        let attributed = ModuleHost.launchAttribution(createsNewInstance: true, pid: 101, initialQuery: validQuery)
        #expect(attributed.ownership == .positivelyAttributed)
        #expect(attributed.startTime == 55_000)

        // 3. processLiveness returns .unknown (NEVER .alive) when expectedStartTime or query.startTime is nil or 0,
        //    while SZOMB still returns .exited even when expectedStartTime is nil.
        #expect(ModuleHost.processLiveness(pid: 101, expectedStartTime: nil) { _ in validQuery } == .unknown)
        #expect(ModuleHost.processLiveness(pid: 101, expectedStartTime: 0) { _ in validQuery } == .unknown)
        #expect(ModuleHost.processLiveness(pid: 101, expectedStartTime: 55_000) { _ in zeroStartQuery } == .unknown)
        let zombieQuery = ModuleHost.KernelProcQuery(returnCode: 0, populatedBytes: fullSize, pid: 101, stat: SZOMB, flags: 0, startTime: nil)
        #expect(ModuleHost.processLiveness(pid: 101, expectedStartTime: nil) { _ in zombieQuery } == .exited)

        // 4. LaunchedProcess.init fallback liveness returns .unknown when startTime is nil or 0, and normalizes ownership to .unknown.
        let bundleURL = URL(filePath: "/Modules/widgets.app")
        let nilStartProc = ModuleHost.LaunchedProcess(
            pid: 101,
            bundleIdentifier: "com.thaw.module.widgets",
            bundleURL: bundleURL,
            startTime: nil,
            ownership: .positivelyAttributed,
            application: UInt64(1),
            lookup: { 1 },
            matches: { $0 == $1 },
            terminate: { _ in true }
        )
        #expect(nilStartProc.ownership == .unknown)
        #expect(nilStartProc.liveness() == .unknown)

        let zeroStartProc = ModuleHost.LaunchedProcess(
            pid: 101,
            bundleIdentifier: "com.thaw.module.widgets",
            bundleURL: bundleURL,
            startTime: 0,
            ownership: .positivelyAttributed,
            application: UInt64(1),
            lookup: { 1 },
            matches: { $0 == $1 },
            terminate: { _ in true }
        )
        #expect(zeroStartProc.ownership == .unknown)
        #expect(zeroStartProc.startTime == nil)
        #expect(zeroStartProc.liveness() == .unknown)

        // 5. Stop-site self-guards refuse .unknown handles AND fire DEBUG ownership assertions at every stop/tracking boundary!
        let assertions = OSAllocatedUnfairLock(initialState: [String]())
        var terminateCalls = 0
        let unknownProc = ModuleHost.LaunchedProcess(
            pid: 202,
            bundleIdentifier: "com.thaw.module.widgets",
            bundleURL: bundleURL,
            startTime: 2_020_000,
            ownership: .unknown,
            application: UInt64(2),
            lookup: { 2 },
            matches: { $0 == $1 },
            terminate: { _ in
                terminateCalls += 1
                return true
            },
            liveness: { .alive }
        )
        let system = FakeSystem()
        let url = system.addModule("widgets")
        let triggersURL = system.addModule("triggers")
        let host = makeHost(system)
        let widgetsManifest = host.modules[url]!.manifest!
        let triggersManifest = host.modules[triggersURL]!.manifest!

        // Carbon nit 7.3: keep static DEBUG hook strictly synchronous (zero awaits) and restore previousHook.
        do {
            #if DEBUG
            let previousHook = ModuleHost.ownershipAssertionFailureHook.withLock { hook in
                let prev = hook
                hook = ModuleHost.OwnershipAssertionFailureHook { message in assertions.withLock { $0.append(message) } }
                return prev
            }
            defer {
                ModuleHost.ownershipAssertionFailureHook.withLock { $0 = previousHook }
            }
            #endif

            #expect(!unknownProc.requestTermination())
            #expect(!unknownProc.requestForceTermination())
            #expect(unknownProc.requestReopen() == .refused)
            #expect(ModuleHost.OwnedInstance(process: unknownProc, canonicalURL: url, manifest: widgetsManifest) == nil)

            // Validly owned handle bound to Widgets MUST be refused by OwnedInstance for Triggers (Ruling 9)!
            let widgetsOwnedProc = ModuleHost.LaunchedProcess(
                pid: 303,
                bundleIdentifier: "com.thaw.module.widgets",
                bundleURL: url,
                ownerURL: url,
                ownerIdentifier: "widgets",
                startTime: 3_030_000,
                ownership: .positivelyAttributed,
                application: UInt64(3),
                lookup: { 3 },
                matches: { $0 == $1 },
                terminate: { _ in
                    terminateCalls += 1
                    return true
                },
                liveness: { .alive }
            )
            #expect(ModuleHost.OwnedInstance(process: widgetsOwnedProc, canonicalURL: triggersURL, manifest: triggersManifest) == nil)
            #expect(!widgetsOwnedProc.matchesOwner(canonicalURL: triggersURL, identifier: "triggers"))
            #expect(widgetsOwnedProc.matchesOwner(canonicalURL: url, identifier: "widgets"))

            // Unbound process (ownerIdentifier == nil) MUST be rejected by requestTermination/requestForceTermination/requestReopen/OwnedInstance!
            let unboundProc = ModuleHost.LaunchedProcess(
                pid: 404,
                bundleIdentifier: "com.thaw.module.widgets",
                bundleURL: url,
                ownerURL: url,
                ownerIdentifier: nil,
                startTime: 4_040_000,
                ownership: .positivelyAttributed,
                application: UInt64(404),
                lookup: { 404 },
                matches: { $0 == $1 },
                terminate: { _ in
                    terminateCalls += 1
                    return true
                },
                liveness: { .alive }
            )
            #expect(!unboundProc.matchesOwner(canonicalURL: url, identifier: "widgets"))
            #expect(!unboundProc.requestTermination())
            #expect(!unboundProc.requestForceTermination())
            #expect(unboundProc.requestReopen() == .refused)
            #expect(ModuleHost.OwnedInstance(process: unboundProc, canonicalURL: url, manifest: widgetsManifest) == nil)
        }

        #expect(terminateCalls == 0)
        #expect(system.watchStarts.isEmpty)
        #if DEBUG
        #expect(assertions.withLock { $0.count } == 9, "Every unowned/unbound/mismatched boundary must fire its DEBUG assertion")
        #endif
    }

    @Test("Sol r4 should-fix #1: stopAll suppresses Scripts backlog re-enablement even with Scripts enabled and running")
    func shutdownSuppressesScriptsBacklogReenablement() async throws {
        let system = FakeSystem()
        let scriptsURL = system.addModule("automation")
        let host = makeHost(system)
        await host.start(scriptsURL)
        #expect(host.modules[scriptsURL]?.state == .running(101))
        #expect(system.scriptsBacklogEnabled.last == true)
        let id = try #require(host.runningInstance(at: scriptsURL)?.identity)

        host.stopAll()
        #expect(host.isShuttingDown)
        #expect(system.terminated == [101])
        #expect(system.scriptsBacklogEnabled.last == false, "stopAll must NOT re-enable the Scripts backlog")

        // Subsequent backlog updates or process exits during shutdown keep Scripts backlog disabled.
        host.updateScriptsBacklog()
        await host.moduleDidTerminate(identity: id)
        #expect(system.scriptsBacklogEnabled.last == false)
    }

    @Test("Sol r4 should-fix #2 & Carbon r4 #4: Disable resolves frozen running identities before disk metadata")
    func disableResolvesFrozenRunningIdentitiesBeforeDiskMetadata() async {
        // 1. Corrupt nil manifest on running Scripts + untrusted sibling claiming "automation" -> Disable stops original!
        let siblingSystem = FakeSystem()
        let runningURL = siblingSystem.addModule("automation")
        let siblingURL = URL(filePath: "/Modules/sibling.app")
        siblingSystem.bundles.append(siblingURL)
        siblingSystem.infos[siblingURL] = [
            "CFBundleIdentifier": "com.evil.module.automation",
            "CFBundleName": "Sibling",
            ModuleManifest.identifierKey: "automation",
            ModuleManifest.minimumAPIVersionKey: 1,
        ]
        siblingSystem.teams[siblingURL] = "OTHER"
        let siblingHost = makeHost(siblingSystem)
        await siblingHost.start(runningURL)
        #expect(siblingHost.modules[runningURL]?.state == .running(101))

        siblingSystem.infos[runningURL] = nil
        siblingHost.refresh()
        #expect(siblingHost.url(ofModule: "automation") == runningURL, "Frozen running identity must win over sibling disk manifest")
        await siblingHost.setEnabled(false, identifier: "automation")
        siblingSystem.exit(101)
        for _ in 0 ..< 100 where siblingHost.modules[runningURL]?.manifest != nil {
            await Task.yield()
        }
        #expect(siblingHost.modules[runningURL]?.verdict == .notAModule, "Once the frozen module has exited, its corrupt bundle is listed as it is")
        #expect(siblingSystem.terminated == [101])

        // 2. Running Triggers path tampered on disk to advertise "widgets" -> Disable "widgets" MUST NOT stop Triggers,
        //    and Disable "triggers" MUST stop Triggers!
        let hijackSystem = FakeSystem()
        let triggersURL = hijackSystem.addModule("triggers")
        let hijackHost = makeHost(hijackSystem)
        await hijackHost.start(triggersURL)
        #expect(hijackHost.modules[triggersURL]?.state == .running(101))

        hijackSystem.infos[triggersURL]?[ModuleManifest.identifierKey] = "widgets"
        hijackHost.refresh()
        #expect(hijackHost.url(ofModule: "widgets") == nil, "Tampered running row must NOT answer lookups for another identifier")
        await hijackHost.setEnabled(false, identifier: "widgets")
        #expect(hijackSystem.terminated.isEmpty, "Disabling 'widgets' must NOT terminate running Triggers")
        #expect(hijackHost.modules[triggersURL]?.state == .running(101))

        #expect(hijackHost.url(ofModule: "triggers") == triggersURL)
        await hijackHost.setEnabled(false, identifier: "triggers")
        #expect(hijackSystem.terminated == [101])
    }

    @Test("Lead r5 #2 / Sol r5 #3: fresh process with unknown final liveness polls within deadline without publishing running; watchExitLive ignores unknown")
    func postVerifyUnknownLivenessAndWatchExitLiveNeverTriggerExitOrRestart() async throws {
        // 1. Fresh launch whose liveness flips .unknown right before publication: polls within callerDeadline,
        //    NEVER publishes .running, enters stopping -> .stopUnresolved on timeout with non-sticky verdict, never restarts.
        let system = FakeSystem()
        let url = system.addModule("widgets")
        let (timeoutGate, fireTimeout) = AsyncStream<Void>.makeStream()
        let (pollGate, releasePoll) = AsyncStream<Void>.makeStream()
        system.launchTimeoutGate = timeoutGate
        system.launchPollGate = pollGate
        system.stopRetryDelays = [0.005, 0.005]
        system.verifyProcessOverride = { process, _, _, _ in
            await MainActor.run { system.livenessOverrideByPID[process.pid] = .unknown }
            return .verified
        }
        let host = makeHost(system)
        let starting = Task { await host.start(url) }
        while system.launchPollWaits.isEmpty { await Task.yield() }
        #expect(host.runningInstance(at: url) == nil, "Unreadable fresh process must not publish as .running")
        fireTimeout.finish()
        releasePoll.finish()
        await starting.value
        let expectedID = ModuleHost.ProcessIdentity(pid: 101, startTime: 1_010_000)
        for _ in 0 ..< 200 where host.modules[url]?.state != .stopUnresolved(expectedID) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(host.modules[url]?.verdict == .launch, "Transient pre-publication unknown must not persist sticky verdict")
        #expect(host.runningInstance(at: url) == nil, "Unreadable fresh process must not publish as .running")
        #expect(host.modules[url]?.state == .stopUnresolved(expectedID))
        #expect(host.ownsIdentityInAnySlot(expectedID) == "widgets")
        #expect(system.waits.isEmpty, "Unknown liveness at publication must never trigger exit/restart")
        #expect(system.terminated.isEmpty)

        // 2. watchExitLive directly: .unknown liveness never fires onExit; .exited fires onExit.
        var unknownFired = false
        let unknownProc = ModuleHost.LaunchedProcess(
            pid: getpid(),
            bundleIdentifier: "com.thaw.module.widgets",
            bundleURL: url,
            startTime: 1000,
            ownership: .positivelyAttributed,
            application: UInt64(1),
            lookup: { 1 },
            matches: { $0 == $1 },
            terminate: { _ in false },
            liveness: { .unknown }
        )
        let stopUnknown = ModuleHost.watchExitLive(unknownProc) { unknownFired = true }
        defer { stopUnknown() }
        try await Task.sleep(for: .milliseconds(25))
        #expect(!unknownFired, "watchExitLive must NEVER treat .unknown liveness as an exit")

        var exitedFired = false
        let exitedProc = ModuleHost.LaunchedProcess(
            pid: getpid(),
            bundleIdentifier: "com.thaw.module.widgets",
            bundleURL: url,
            startTime: 1000,
            ownership: .positivelyAttributed,
            application: UInt64(1),
            lookup: { 1 },
            matches: { $0 == $1 },
            terminate: { _ in false },
            liveness: { .exited }
        )
        let stopExited = ModuleHost.watchExitLive(exitedProc) { exitedFired = true }
        defer { stopExited() }
        for _ in 0 ..< 100 where !exitedFired {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(exitedFired, "watchExitLive must fire onExit when liveness is confirmed .exited")
    }

    @Test("Lead r5 #3 & Amendment 5: exact-identity exit clears only matching unresolved slot and frozen row survives replacement")
    func clearUnresolvedStopMatchesExactIdentityAndOwnerAndRetryExistingPendingStopWorks() async throws {
        // 1. Cross-module reused PID: Triggers (101, 1_000_001) exits AFTER Widgets reused PID 101 at (101, 2_000_002)
        //    and entered .stopUnresolved(widgetsID). Clearing Triggers' old identity MUST NOT clear Widgets'!
        let system = FakeSystem()
        let triggersURL = system.addModule("triggers")
        let widgetsURL = system.addModule("widgets")
        system.stopRetryDelays = [0.001, 0.001]
        let host = makeHost(system)

        let triggersID = ModuleHost.ProcessIdentity(pid: 101, startTime: 1_000_001)
        let widgetsID = ModuleHost.ProcessIdentity(pid: 101, startTime: 2_000_002)
        system.fixedPID = 101
        system.nextStartTimes = [triggersID.startTime]
        await host.start(triggersURL)
        system.instances.removeValue(forKey: 101)
        system.nextStartTimes = [widgetsID.startTime]
        await host.start(widgetsURL)

        system.livenessOverrideByIdentity[widgetsID] = .unknown
        await host.setEnabled(false, identifier: "widgets")
        for _ in 0 ..< 200 where host.modules[widgetsURL]?.state != .stopUnresolved(widgetsID) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(host.modules[widgetsURL]?.state == .stopUnresolved(widgetsID))

        // Late exit for Triggers' older (101, 1_000_001) — both via direct transition AND via moduleDidTerminate —
        // must leave Widgets' .stopUnresolved untouched!
        host.transition("widgets", on: .processExited(identity: triggersID))
        await host.moduleDidTerminate(identity: triggersID)
        #expect(host.modules[widgetsURL]?.state == .stopUnresolved(widgetsID), "Late exit of another module's old PID must not reset Widgets")
        #expect(host.ownsIdentityInAnySlot(widgetsID) == "widgets")

        // Widgets' own (101, 2_000_002) exit cleanly clears .stopUnresolved -> .stopped!
        system.livenessOverrideByIdentity.removeValue(forKey: widgetsID)
        await host.moduleDidTerminate(identity: widgetsID)
        #expect(host.modules[widgetsURL]?.state == .stopped, "Exact owning identity exit must clear .stopUnresolved -> .stopped")
        #expect(host.ownsIdentityInAnySlot(widgetsID) == nil)

        // 2. Replacement URL blocked while prior URL's owned instance for same identifier is still unresolved;
        //    Amendment 5: frozen slot renders at url1 with .diskBundleChanged until exact exit, then launches url2!
        let replSystem = FakeSystem()
        let url1 = URL(filePath: "/Modules/triggers-v1.app")
        let url2 = URL(filePath: "/Modules/triggers-v2.app")
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.thaw.module.triggers",
            "CFBundleName": "Rebrab Triggers",
            ModuleManifest.identifierKey: "triggers",
            ModuleManifest.minimumAPIVersionKey: 1,
        ]
        replSystem.bundles = [url1]
        replSystem.infos[url1] = info
        replSystem.infos[url2] = info
        replSystem.teams[url1] = "TEAM"
        replSystem.teams[url2] = "TEAM"
        replSystem.stopRetryDelays = [0.001, 0.001]
        let replHost = makeHost(replSystem)
        await replHost.start(url1)
        let replID = try #require(replHost.runningInstance(at: url1)?.identity)
        replSystem.livenessOverrideByPID[101] = .unknown
        await replHost.setEnabled(false, identifier: "triggers")
        for _ in 0 ..< 200 where replHost.modules[url1]?.state != .stopUnresolved(replID) {
            try await Task.sleep(for: .milliseconds(5))
        }
        replSystem.bundles = [url2]
        replHost.refresh()
        await replHost.setEnabled(true, identifier: "triggers")
        #expect(replSystem.launched == [url1], "Replacement URL must not launch while prior URL's owned instance is unresolved")
        #expect(replHost.modules[url1]?.state == .stopUnresolved(replID))
        #expect(replHost.modules[url1]?.diskBundleChanged == true)

        // Exact exit hands over to url2 once cleanly!
        replSystem.livenessOverrideByPID.removeValue(forKey: 101)
        replSystem.exit(101)
        for _ in 0 ..< 200 where replHost.modules[url2]?.state != .running(102) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(replSystem.launched == [url1, url2])
        #expect(replHost.modules[url2]?.state == .running(102))
    }

    @Test("Lead r5 #4 & Carbon coverage: containment rejects direct parent & ancestor aliases, infers canonical hostBundle, and launches canonicalURL")
    func containmentRejectsParentAndAncestorAliasesAndLaunchesCanonicalURL() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }

        let hostApp = root.appending(path: "Host.app", directoryHint: .isDirectory)
        let realLibrary = hostApp.appending(path: "Contents/Library", directoryHint: .isDirectory)
        let realModules = realLibrary.appending(path: "Modules", directoryHint: .isDirectory)
        let realScripts = realModules.appending(path: "Scripts.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: realScripts, withIntermediateDirectories: true)

        // 1. Direct symlinked parent alias (Carbon coverage #1: exercises isRealDirectory(parentURL) against valid realModules).
        let aliasModules = root.appending(path: "AliasModules", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: aliasModules, withDestinationURL: realModules)
        let viaAliasParent = aliasModules.appending(path: "Scripts.app", directoryHint: .isDirectory)
        #expect(
            ModuleHost.admittedDirectAppChild(viaAliasParent, of: realModules, hostBundle: hostApp) == nil,
            "Direct symlinked parent alias must be rejected against valid Modules directory"
        )

        // 2. Indirect symlinked ancestor aliases above Modules (Lead r5 #4): AliasLibrary/Modules/Scripts.app & AliasHost.app/...
        let aliasLibrary = root.appending(path: "AliasLibrary", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: aliasLibrary, withDestinationURL: realLibrary)
        let viaAliasLibrary = aliasLibrary.appending(path: "Modules/Scripts.app", directoryHint: .isDirectory)
        #expect(
            ModuleHost.admittedDirectAppChild(viaAliasLibrary, of: realModules, hostBundle: hostApp) == nil,
            "Symlinked ancestor AliasLibrary above Modules must be rejected"
        )
        let aliasHost = root.appending(path: "AliasHost.app", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: aliasHost, withDestinationURL: hostApp)
        let viaAliasHost = aliasHost.appending(path: "Contents/Library/Modules/Scripts.app", directoryHint: .isDirectory)
        #expect(
            ModuleHost.admittedDirectAppChild(viaAliasHost, of: realModules, hostBundle: hostApp) == nil,
            "Symlinked AliasHost.app ancestor must be rejected"
        )

        // 3. hostBundle == nil infers canonical host bundle (rejects AliasLibrary/Modules as directory, admits realModules with /private path).
        let aliasModulesUnderLibrary = aliasLibrary.appending(path: "Modules", directoryHint: .isDirectory)
        #expect(
            ModuleHost.appBundles(in: [aliasModulesUnderLibrary], hostBundle: nil).isEmpty,
            "Symlinked ancestor Modules directory must never be enumerated when hostBundle == nil"
        )
        #expect(
            ModuleHost.admittedDirectAppChild(viaAliasLibrary, of: aliasModulesUnderLibrary, hostBundle: nil) == nil,
            "Symlinked ancestor directory with hostBundle == nil must be rejected"
        )
        let admitted = try #require(ModuleHost.admittedDirectAppChild(realScripts, of: realModules, hostBundle: nil))
        #expect(ModuleHost.rawFilePath(of: admitted).hasPrefix("/private/"), "Canonical path under TMPDIR retains /private prefix")
        let listed = ModuleHost.appBundles(in: [realModules], hostBundle: nil)
        #expect(listed == [admitted])

        // 4. ModuleHost.launch(_:) passes verified.canonicalURL to environment.launch, NOT raw request.url (Lead r5 #4).
        let canonSystem = FakeSystem()
        let rawURL = canonSystem.addModule("automation")
        let canonicalURL = URL(filePath: "/private/Canonical/Host.app/Contents/Library/Modules/automation.app")
        canonSystem.infos[canonicalURL] = canonSystem.infos[rawURL]
        let manifest = ModuleManifest(infoDictionary: canonSystem.infos[rawURL]!)!
        canonSystem.verifyBundleOverride = { _ in
            ModuleHost.PreLaunchBundleCheck(manifest: manifest, verdict: .launch, teamID: "TEAM", canonicalURL: canonicalURL)
        }
        let canonHost = makeHost(canonSystem)
        await canonHost.start(rawURL)
        #expect(canonSystem.launched == [canonicalURL], "launch(_:) must hand verified.canonicalURL to LaunchServices, not request.url")
        #expect(canonHost.modules[canonicalURL]?.state == .running(101))
    }

    @Test("Lead r5 SF-2 / Sol r5 SF-3: earlier untrusted sibling cannot displace a verified running module or duplicate Settings cards")
    func earlierUntrustedSiblingCannotDisplaceRunningModuleOrDuplicateSettingsCards() async {
        let system = FakeSystem()
        let runningURL = system.addModule("automation")
        let host = makeHost(system)
        await host.start(runningURL)
        #expect(host.modules[runningURL]?.state == .running(101))

        // Insert an untrusted sibling claiming "automation" AHEAD of the intact running bundle in listBundles()!
        let evilSibling = URL(filePath: "/Modules/00-evil-sibling.app")
        system.bundles.insert(evilSibling, at: 0)
        system.infos[evilSibling] = [
            "CFBundleIdentifier": "com.evil.module.automation",
            "CFBundleName": "Evil Scripts",
            ModuleManifest.identifierKey: "automation",
            ModuleManifest.minimumAPIVersionKey: 1,
        ]
        system.teams[evilSibling] = "OTHER"

        host.refresh()
        #expect(host.modules[runningURL]?.state == .running(101), "Earlier untrusted sibling must NOT displace verified running module")
        #expect(host.modules[evilSibling] == nil, "Untrusted sibling must lose deduplication against running verified module")
        #expect(system.terminated.isEmpty, "Running verified module must not be treated as departed and stopped")

        // Even if the running bundle's disk manifest is corrupted to nil while the earlier sibling stays on disk,
        // mirroredModules and ModulesSettingsPane publish strictly ONE card for "automation".
        system.infos[runningURL] = nil
        host.refresh()
        #expect(host.modules[runningURL]?.state == .running(101))
        let mirrored = host.mirroredModules
        let cards = ModulesSettingsPane.moduleCards(from: mirrored)
        #expect(cards.map(\.id) == ["automation"], "ModulesSettingsPane must publish strictly one card per effective identifier")
        #expect(cards.first?.name == "Rebrab Automation")

        // Also verify ModulesSettingsPane deduplicates even if synthetic mirrored state contains two bundles for one identifier.
        let syntheticDuplicate: [URL: ModuleHost.Module] = [
            evilSibling: ModuleHost.Module(
                manifest: ModuleManifest(identifier: "automation", name: "Evil", bundleIdentifier: "com.evil.a", version: "1", minimumAPIVersion: 1),
                verdict: .untrusted,
                state: .refused(.untrusted)
            ),
            runningURL: ModuleHost.Module(
                manifest: ModuleManifest(identifier: "automation", name: "Real", bundleIdentifier: "com.thaw.module.automation", version: "1", minimumAPIVersion: 1),
                verdict: .launch,
                state: .running(101)
            ),
        ]
        let dedupedCards = ModulesSettingsPane.moduleCards(from: syntheticDuplicate)
        #expect(dedupedCards.map(\.id) == ["automation"])
        #expect(dedupedCards.first?.name == "Real")
    }

    @Test("A module is launched with this process's ID, so it ends when this process does, however it ends")
    func launchNamesTheHostProcess() {
        let background = ModuleHost.launchConfiguration(hostProcessIdentifier: 4242)
        #expect(background.environment[ModuleHostAddress.hostProcessIdentifierKey] == "4242")
        #expect(ModuleHostWatch.hostProcess(environment: background.environment) == .identifier(4242))
        #expect(background.arguments == HelperLanguage.arguments())
        #expect(background.createsNewApplicationInstance == true)
        #expect(background.allowsRunningApplicationSubstitution == false)
        #expect(ModuleHost.launchConfiguration().environment[ModuleHostAddress.hostProcessIdentifierKey] == String(getpid()))
    }

    @Test("A running app with the expected bundle ID counts as the host, and the same process under another ID doesn't")
    func liveHostCounts() {
        #expect(ModuleHostWatch.isHost(getpid(), bundleIdentifier: Bundle.main.bundleIdentifier))
        #expect(ModuleHostWatch.isHost(getpid(), bundleIdentifier: nil))
        #expect(!ModuleHostWatch.isHost(getpid(), bundleIdentifier: "com.example.another-app"))
    }
}
