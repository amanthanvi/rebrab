//
//  TriggersHostBridgeRoutingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleKit
import ThawModuleTestSupport
@testable import ThawTriggers
@testable import TriggersCore

/// Rebrab's committed active-profile events through the real TriggersAppDelegate.wireHostIntegration routing (PRF-019):
/// a trigger's tagged commit confirms its request even after the wait for its reply ran out (B-1), and an untagged
/// settings-only commit names the profile it tried, so Rebrab's own reapply isn't yours (B-2).
@MainActor
@Suite("Triggers: the host bridge's routing")
struct TriggersHostBridgeRoutingTests {
    private let home = UUID(), work = UUID(), desk = UUID()
    private let host = HostIncarnation(pid: 100, startTime: 1000, pidVersion: 1)

    @MainActor
    private final class Clock {
        private var jobs: [(id: Int, due: TimeInterval, action: @MainActor () -> Void)] = []
        private var nextID = 0
        private var time: TimeInterval = 0

        var triggerClock: TriggerClock {
            TriggerClock(now: { [self] in Date(timeIntervalSince1970: 1_800_000_000 + time) }) { [self] seconds, action in
                nextID += 1
                let id = nextID
                jobs.append((id, time + seconds, action))
                return { [self] in jobs.removeAll { $0.id == id } }
            }
        }

        func advance(by seconds: TimeInterval) {
            let end = time + seconds
            while let job = jobs.filter({ $0.due <= end }).min(by: { $0.due < $1.due }) {
                jobs.removeAll { $0.id == job.id }
                time = max(time, job.due)
                job.action()
            }
            time = end
        }
    }

    private final class StubSources: TriggerSources {
        var report: (@MainActor ((inout TriggerEnvironment) -> Void) -> Void)?
        func configure(_: SourceNeeds) {}
        func refreshPermissions() {}
        func requestPermission(_: TriggerPermission) {}
        func currentPlace() async -> (latitude: Double, longitude: Double)? { nil }
    }

    @MainActor
    private final class World {
        let manager: TriggersManager
        let sources = StubSources()
        let clock = Clock()
        let delegate = TriggersAppDelegate()
        var bridge: TriggersHostEventBridge!
        var requests: [TriggerProfileRequest] = []
        private let suites: ScratchSuites
        private let root: URL
        private var revision: UInt64 = 0
        private var ack: Data?
        private(set) var token = UUID()

        init(switchingTo work: UUID, synchronized: Bool = false, restore: Bool = true) throws {
            let suites = ScratchSuites(prefix: "TriggersHostBridgeRouting")
            self.suites = suites
            manager = try TriggersManager(store: #require(suites.make()))
            root = URL(fileURLWithPath: "/tmp/t-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let trigger = Trigger(
                id: UUID(), condition: .batteryLevel(.init()),
                actions: [.switchProfile(profileID: work, name: "Work", restorePrevious: restore)]
            )
            #expect(manager.save(trigger))
            var sync: TriggersManager.SyncSender?
            if synchronized {
                sync = { [weak self] wire, first, second in
                    guard let pending = wire.decodeSync(from: first, after: 0), let pair = pending.complete(with: second),
                          let empty = try? TriggerHoldSnapshot([]) else { return }
                    self?.ack = wire.encodeSyncAck(sequence: 5, revision: pending.revision, desired: pair.desired, retained: empty)
                }
            }
            manager.start(
                sources: sources,
                outputs: TriggerOutputs(
                    holdItem: { _ in }, releaseItem: { _ in }, holdHiddenSection: {}, releaseHiddenSection: {},
                    applyProfile: { [unowned self] in requests.append($0) }, itemIDs: { _ in [] }
                ),
                clock: clock.triggerClock,
                awaitsProfileReport: true,
                synchronize: sync
            )
            let randomHost = "com.example.test.\(UUID().uuidString)"
            bridge = delegate.wireHostIntegration(
                manager: manager,
                hostBundleIdentifier: randomHost,
                clientConfiguration: ModuleEventClient.Configuration(
                    role: .triggers, hostBundleIdentifier: randomHost, hostProcessIdentifier: nil, socketPathHint: nil,
                    moduleBundleURL: nil, applicationSupport: root, temporaryDirectory: root, watchRunningApps: false,
                    runningHosts: { [] }
                )
            )
        }

        func synchronize(_ host: HostIncarnation) throws {
            let wire = try #require(TriggerPauseWire(role: .triggers, incarnation: UUID(), host: host, connectionID: UUID(), epoch: UUID()))
            bridge.onPause?(.state(wire, zen: false))
            bridge.onPause?(.acknowledgment(try #require(ack), after: 0))
        }

        /// Rebrab reports a committed active profile, as its socket does.
        func committed(_ id: UUID?, _ origin: ActiveProfileOrigin, from host: HostIncarnation) {
            revision += 1
            token = UUID()
            bridge.handle(
                .activeProfileChanged(
                    sequence: revision, revision: revision, activeProfileID: id, activeProfileName: nil, ownershipToken: token, origin: origin
                ),
                from: host
            )
        }

        func battery(_ level: Int) {
            sources.report?({ $0.battery = .present(level: level, source: level < 20 ? .battery : .adapter, isCharging: level >= 20) })
        }

        func tearDown() {
            manager.stop(restoringProfile: false)
            delegate.tearDownForTesting()
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// Home is in place, then the battery runs low and the trigger asks for Work.
    private func start(synchronized: Bool = false, restore: Bool = true) throws -> (World, TriggerProfileRequest) {
        let world = try World(switchingTo: work, synchronized: synchronized, restore: restore)
        if synchronized { try world.synchronize(host) }
        world.committed(home, .snapshot, from: host)
        world.battery(10)
        let request = try #require(world.requests.last)
        #expect(request.profileID == work)
        return (world, request)
    }

    @Test("A retry that lands after the wait ran out is confirmed by its tagged commit, and Home comes back after")
    func lateTaggedCommitConfirms() throws {
        let (world, request) = try start()
        defer { world.tearDown() }
        #expect(world.manager.profileApplyFinished(ThawProfileReplies.Applied(
            requestID: request.requestID.uuidString, profileID: work, episodeGeneration: request.episodeGeneration,
            outcome: .refused, settingsApplied: false, retryPending: true, problem: nil
        )))
        world.clock.advance(by: TriggerEngine.confirmationWindow + 1)
        world.committed(work, .profileApply(requestID: request.requestID.uuidString), from: host)
        #expect(world.manager.currentProfileID == work)

        world.battery(80)
        world.clock.advance(by: 2)
        #expect(world.requests.last?.profileID == home)
    }

    @Test("A change committed while the trigger's request waits doesn't lose the trigger's own commit after it")
    func untaggedCommitThenTaggedCommit() throws {
        let (world, request) = try start()
        defer { world.tearDown() }
        world.committed(desk, .profileApply(requestID: nil), from: host)
        #expect(world.manager.currentProfileID == desk)
        world.committed(work, .profileApply(requestID: request.requestID.uuidString), from: host)
        #expect(world.manager.currentProfileID == work)
    }

    @Test("Rebrab's own reapply that leaves only settings clears the active profile but keeps the trigger's restore")
    func untaggedSettingsOnlyCommitKeepsTheRestore() throws {
        let (world, request) = try start()
        defer { world.tearDown() }
        world.committed(work, .profileApply(requestID: request.requestID.uuidString), from: host)
        world.committed(nil, .clearedMixed(requestID: nil, attemptedProfileID: work), from: host)
        #expect(world.manager.currentProfileID == nil)
        world.battery(80)
        world.clock.advance(by: 2)
        #expect(world.requests.last?.profileID == home, "Home comes back: nobody chose another profile")
    }

    @Test("Confirmed switches survive maintenance, including a settings-only reapply", arguments: [true, false])
    func maintenance(complete: Bool) throws {
        let (world, request) = try start(synchronized: true)
        defer { world.tearDown() }
        world.committed(work, .profileApply(requestID: request.requestID.uuidString), from: host)
        let owner = try #require(world.manager.profileOverrideOwner)
        world.committed(complete ? work : nil, .maintenance(attemptedProfileID: work), from: host)
        #expect(world.manager.profileOverrideOwner == (complete ? owner : nil))
        #expect(world.manager.currentProfileID == (complete ? work : nil))
        world.battery(80)
        world.clock.advance(by: 2)
        #expect(world.requests.map(\.profileID) == [work, home])
        #expect(request.restoringRequest == nil)
        #expect(world.requests.last?.restoringRequest == request.requestID)
    }

    @Test("End Override carries the original request, even when the URL reply beats the socket event")
    func endOverrideProof() throws {
        let (world, request) = try start(synchronized: true)
        defer { world.tearDown() }
        try #require(world.manager.profileApplyFinished(.init(
            requestID: request.requestID.uuidString, profileID: work,
            episodeGeneration: request.episodeGeneration, outcome: .applied, settingsApplied: true, problem: nil
        )))
        let owner = try #require(world.manager.profileOverrideOwner)
        world.manager.endProfileOverride(of: owner)
        let restore = try #require(world.requests.last)
        #expect(restore.profileID == home)
        #expect(restore.restoringRequest == request.requestID)
        let command = ThawCommands.applyProfile(
            profileID: home, callbackScheme: "test", requestID: restore.requestID.uuidString,
            episodeGeneration: restore.episodeGeneration, restoringRequest: restore.restoringRequest
        )
        let query = try #require(URLComponents(url: command, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query.filter { $0.name == "trigger-restore-request" }.map(\.value) == [request.requestID.uuidString])
    }

    @Test("An independent pick of the same profile, unlike maintenance, always wins")
    func userReapply() throws {
        let (world, request) = try start(synchronized: true)
        defer { world.tearDown() }
        world.committed(work, .profileApply(requestID: request.requestID.uuidString), from: host)
        world.committed(work, .profileApply(requestID: nil), from: host)
        world.committed(work, .maintenance(attemptedProfileID: work), from: host)
        #expect(world.manager.profileOverrideOwner == nil)
        world.battery(80)
        world.clock.advance(by: 2)
        #expect(world.requests.map(\.profileID) == [work])
    }

    @Test("A standalone quit identifies its original switch and no callback that could reopen the module")
    func confirmedQuit() throws {
        let (world, request) = try start(synchronized: true)
        defer { world.tearDown() }
        world.committed(work, .profileApply(requestID: request.requestID.uuidString), from: host)
        let old = world.token
        world.committed(work, .maintenance(attemptedProfileID: work), from: host)
        let wire = try #require(world.manager.currentWire)
        let restore = try #require(world.manager.stopForQuit(on: world.bridge))
        #expect(restore.wire == wire)
        let items = try #require(URLComponents(url: restore.url, resolvingAgainstBaseURL: false)?.queryItems)
        func value(_ key: String) -> String? { items.first { $0.name == key }?.value }
        #expect(value("trigger-epoch") == wire.epoch.uuidString)
        #expect(value("trigger-restore-request") == request.requestID.uuidString)
        #expect(world.bridge.profileOwner?.token == world.token)
        #expect(world.token != old)
        #expect(value("profile-id") == home.uuidString)
        #expect(value("requestId") != request.requestID.uuidString)
        #expect(value("profile-episode") != nil)
        #expect(value("callback") == nil)
        #expect(world.sources.report == nil)
        #expect(world.manager.currentWire == nil)
        #expect(world.manager.stopForQuit(on: world.bridge) == nil)
    }

    enum Ineligible: CaseIterable {
        case noRestore, noCommit, noReading, zen, disconnected, replacement, manual, independent, mixed, staleRequest, hostQuit
    }

    @Test("A departing module may not restore a profile it no longer owns", arguments: Ineligible.allCases)
    func blockedQuit(_ reason: Ineligible) throws {
        let (world, request) = try start(synchronized: true, restore: reason != .noRestore)
        defer { world.tearDown() }
        if reason != .noCommit {
            world.committed(work, .profileApply(requestID: request.requestID.uuidString), from: host)
        }
        switch reason {
        case .noRestore, .noCommit: break
        case .noReading: world.sources.report? { $0.battery = .unknown }
        case .zen:
            let wire = try #require(world.manager.currentWire)
            world.bridge.onPause?(.state(wire, zen: true))
        case .disconnected: world.bridge.handleDisconnected(incarnation: host, didHearHostQuitting: false)
        case .replacement:
            try world.synchronize(host)
            world.committed(work, .snapshot, from: host)
        case .manual: world.committed(work, .profileApply(requestID: nil), from: host)
        case .independent: world.committed(desk, .maintenance(attemptedProfileID: desk), from: host)
        case .mixed: world.committed(nil, .maintenance(attemptedProfileID: work), from: host)
        case .staleRequest: world.committed(work, .profileApply(requestID: UUID().uuidString), from: host)
        case .hostQuit:
            world.delegate.terminateForHostQuit = {}
            world.bridge.handle(.hostQuitting(sequence: 9), from: host)
        }
        #expect(world.manager.stopForQuit(on: world.bridge) == nil)
        #expect(world.requests.map(\.profileID) == [work])
    }

    enum End: CaseIterable { case hostQuits, epochLost, response, timeout }

    @Test("A quit is bounded and answers exactly once, including during host shutdown", arguments: End.allCases)
    func quitWait(_ end: End) throws {
        let (world, request) = try start(synchronized: true)
        defer { world.tearDown() }
        world.committed(work, .profileApply(requestID: request.requestID.uuidString), from: host)
        let restore = try #require(world.manager.stopForQuit(on: world.bridge))
        let quit = TriggerQuit(clock: world.clock.triggerClock)
        var sent: [URL] = []
        var replies = 0
        quit.begin(restore, isCurrent: { $0 == restore.wire && end != .epochLost }, send: { sent.append($0) }, reply: { replies += 1 })
        if end == .hostQuits { quit.finish() }
        world.clock.advance(by: 0.5)
        let waiting = end == .response || end == .timeout
        #expect(sent == (waiting ? [restore.url] : []))
        #expect(quit.isPending == waiting)
        if end == .response { quit.finish() }
        world.clock.advance(by: 3)
        #expect(!quit.isPending)
        quit.finish()
        #expect(replies == 1)
    }
}
