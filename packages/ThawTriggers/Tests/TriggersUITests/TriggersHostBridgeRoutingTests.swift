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

        init(switchingTo work: UUID) throws {
            let suites = ScratchSuites(prefix: "TriggersHostBridgeRouting")
            self.suites = suites
            manager = try TriggersManager(store: #require(suites.make()))
            root = URL(fileURLWithPath: "/tmp/t-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let trigger = Trigger(
                id: UUID(), condition: .batteryLevel(.init()),
                actions: [.switchProfile(profileID: work, name: "Work", restorePrevious: true)]
            )
            #expect(manager.save(trigger))
            manager.start(
                sources: sources,
                outputs: TriggerOutputs(
                    holdItem: { _ in }, releaseItem: { _ in }, holdHiddenSection: {}, releaseHiddenSection: {},
                    applyProfile: { [unowned self] in requests.append($0) }, itemIDs: { _ in [] }
                ),
                clock: clock.triggerClock,
                awaitsProfileReport: true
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

        /// Rebrab reports a committed active profile, as its socket does.
        func committed(_ id: UUID?, _ origin: ActiveProfileOrigin, from host: HostIncarnation) {
            revision += 1
            bridge.handle(
                .activeProfileChanged(
                    sequence: revision, revision: revision, activeProfileID: id, activeProfileName: nil, ownershipToken: UUID(), origin: origin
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
    private func start() throws -> (World, TriggerProfileRequest) {
        let world = try World(switchingTo: work)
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
}
