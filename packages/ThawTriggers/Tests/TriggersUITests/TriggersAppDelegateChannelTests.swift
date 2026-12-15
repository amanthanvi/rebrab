//
//  TriggersAppDelegateChannelTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import os
import Testing
import ThawModuleKit
import ThawModuleTestSupport
@testable import ThawTriggers
@testable import TriggersCore

@MainActor
@Suite("Triggers authenticated event channel")
struct TriggersAppDelegateChannelTests {
    private final class StubSources: TriggerSources {
        var report: (@MainActor ((inout TriggerEnvironment) -> Void) -> Void)?
        func configure(_: SourceNeeds) {}
        func refreshPermissions() {}
        func requestPermission(_: TriggerPermission) {}
        func currentPlace() async -> (latitude: Double, longitude: Double)? { nil }
    }

    private func makeShortTempRoot() throws -> URL {
        let root = URL(fileURLWithPath: "/tmp/t-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test("M8, Carbon R4 & Opus S-C: TriggersAppDelegate ignores public notifications behaviourally and wires activeProfileCleared")
    func removedPublicActiveAndHostQuittingNotificationsIgnoredByTriggersDelegate() async throws {
        // 1. Source check: no public .active / .hostQuitting distributed observers or 5 s giveUpWaitingForProfile timeout.
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: packageRoot.appending(path: "Sources/ThawTriggers/TriggersAppDelegate.swift"),
            encoding: .utf8
        )
        #expect(!source.contains("activeNotificationName"))
        #expect(!source.contains("hostQuittingNotificationName"))
        #expect(!source.contains("module.profile.active"))
        #expect(!source.contains("module.hostQuitting"))
        #expect(!source.contains("giveUpWaitingForProfile"))
        #expect(!source.contains("profileSource.onActiveProfile"))
        #expect(!source.contains("profileSource.onAnswer"))
        #expect(source.contains("rearmAwaitingProfileReport()"))
        #expect(source.contains("activeProfileCleared()"))

        // 2. Behavioural M8 check through the REAL TriggersAppDelegate wiring under an isolated random-UUID host ID.
        let root = try makeShortTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let suites = ScratchSuites(prefix: "TriggersAppDelegateChannelTests")
        let suite = try #require(suites.make())
        let manager = TriggersManager(store: suite)
        let profileA = UUID()
        let profileB = UUID()
        let sources = StubSources()
        var appliedProfiles: [UUID] = []

        let trigger = Trigger(
            id: UUID(),
            condition: .batteryLevel(.init()),
            actions: [.switchProfile(profileID: profileB, name: "Work", restorePrevious: true)]
        )
        #expect(manager.save(trigger))
        manager.start(
            sources: sources,
            outputs: TriggerOutputs(
                holdItem: { _ in },
                releaseItem: { _ in },
                holdHiddenSection: {},
                releaseHiddenSection: {},
                applyProfile: { appliedProfiles.append($0.profileID) },
                itemIDs: { _ in [] }
            ),
            clock: TriggerClock(now: { Date() }, after: { _, action in action(); return {} }),
            awaitsProfileReport: true
        )
        defer { manager.stop(restoringProfile: false) }

        let randomHost = "com.example.test.\(UUID().uuidString)"
        let delegate = TriggersAppDelegate()
        var hostQuitCount = 0
        delegate.terminateForHostQuit = { hostQuitCount += 1 }
        delegate.observeImportedDrafts(hostBundleIdentifier: randomHost)
        let bridge = delegate.wireHostIntegration(
            manager: manager,
            hostBundleIdentifier: randomHost,
            clientConfiguration: ModuleEventClient.Configuration(
                role: .triggers,
                hostBundleIdentifier: randomHost,
                hostProcessIdentifier: nil,
                socketPathHint: nil,
                moduleBundleURL: nil,
                applicationSupport: root,
                temporaryDirectory: root,
                watchRunningApps: false,
                runningHosts: { [] }
            )
        )
        defer { delegate.tearDownForTesting() }

        let forgedProfileID = UUID()
        let center = DistributedNotificationCenter.default()
        center.postNotificationName(
            Notification.Name("\(randomHost).module.profile.active"),
            object: nil,
            userInfo: ["profileID": forgedProfileID.uuidString, "profileName": "Forged"],
            deliverImmediately: true
        )
        center.postNotificationName(
            Notification.Name("\(randomHost).module.hostQuitting"),
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        try await Task.sleep(for: .milliseconds(50))

        #expect(manager.isAwaitingProfileReport)
        #expect(manager.currentProfileID == nil)
        #expect(!bridge.isHostQuitting)
        #expect(hostQuitCount == 0)
        #expect(appliedProfiles.isEmpty)

        // 3. Behavioural Opus S-C check through the REAL TriggersAppDelegate bridge:
        //    authenticated A -> disconnect -> authenticated nil -> trigger B activates & clears -> MUST NOT restore stale A!
        //    Reverting TriggersAppDelegate.swift:activeProfileCleared() to stopWaitingForProfile() fails this assertion.
        let host1 = HostIncarnation(pid: 100, startTime: 1000, pidVersion: 1)
        let host2 = HostIncarnation(pid: 200, startTime: 2000, pidVersion: 1)
        bridge.handle(
            .activeProfileChanged(
                sequence: 1,
                revision: 1,
                activeProfileID: profileA,
                activeProfileName: "Home",
                ownershipToken: UUID(),
                origin: .snapshot
            ),
            from: host1
        )
        #expect(!manager.isAwaitingProfileReport)
        #expect(manager.currentProfileID == profileA)

        bridge.handleDisconnected(incarnation: host1, didHearHostQuitting: false)
        #expect(manager.isAwaitingProfileReport)

        bridge.handle(
            .activeProfileChanged(
                sequence: 1,
                revision: 0,
                activeProfileID: nil,
                activeProfileName: nil,
                ownershipToken: UUID(),
                origin: .snapshot
            ),
            from: host2
        )
        #expect(!manager.isAwaitingProfileReport)
        #expect(manager.currentProfileID == nil, "TriggersAppDelegate nil-snapshot handler must call activeProfileCleared()")

        sources.report?({ $0.battery = .present(level: 10, source: .battery, isCharging: false) })
        #expect(appliedProfiles == [profileB])
        sources.report?({ $0.battery = .present(level: 80, source: .adapter, isCharging: true) })
        #expect(appliedProfiles == [profileB], "TriggersAppDelegate nil snapshot must drop stale A so clearing B does not restore A")

        // Authenticated hostQuitting calls delegate.hostIsGoing() and terminates; new host resets bridge state.
        bridge.handle(.hostQuitting(sequence: 2), from: host2)
        #expect(bridge.isHostQuitting)
        #expect(hostQuitCount == 1)

        bridge.handleConnected(incarnation: HostIncarnation(pid: 300, startTime: 3000, pidVersion: 1))
        #expect(!bridge.isHostQuitting)
    }

    @Test("Opus B1, N-2 & Sol B1: disabling Triggers restores confirmed session while hold blocks new switches, and unconfirmed switch does not restore")
    func disablingTriggersRestoresConfirmedProfileEvenAfterSocketEOFReArmsHold() throws {
        let suites = ScratchSuites(prefix: "TriggersDisableRestore")
        let suite = try #require(suites.make())
        let manager = TriggersManager(store: suite)
        let profileA = UUID()
        let profileB = UUID()
        let profileC = UUID()
        let sources = StubSources()
        var applied: [UUID] = []
        var requests: [TriggerProfileRequest] = []

        let trigger = Trigger(
            id: UUID(),
            condition: .batteryLevel(.init()),
            actions: [.switchProfile(profileID: profileB, name: "Work", restorePrevious: true)]
        )
        let secondary = Trigger(
            id: UUID(),
            condition: .power(.init(kind: .onPower)),
            actions: [.switchProfile(profileID: profileC, name: "AC", restorePrevious: true)]
        )
        #expect(manager.save(trigger))
        #expect(manager.save(secondary))

        manager.start(
            sources: sources,
            outputs: TriggerOutputs(
                holdItem: { _ in },
                releaseItem: { _ in },
                holdHiddenSection: {},
                releaseHiddenSection: {},
                applyProfile: { applied.append($0.profileID); requests.append($0) },
                itemIDs: { _ in [] }
            ),
            clock: TriggerClock(now: { Date() }, after: { _, action in action(); return {} }),
            awaitsProfileReport: true
        )

        // Routed as TriggersAppDelegate.wireHostIntegration routes it (the real bridge is TriggersHostBridgeRoutingTests'):
        // a trigger's own tagged commit confirms its request.
        let bridge = TriggersHostEventBridge(
            onActiveProfileChanged: { id, origin in
                switch origin {
                case let .profileApply(requestID: requestID?):
                    manager.profileCommitted(requestID: requestID, activeProfileID: id, attempted: id)
                case let .clearedMixed(requestID: requestID?, attemptedProfileID: attempted):
                    manager.profileCommitted(requestID: requestID, activeProfileID: nil, attempted: attempted)
                case let .clearedMixed(requestID: nil, attemptedProfileID: attempted):
                    manager.profileDidChange(to: nil, attempted: attempted)
                default:
                    if let id {
                        manager.profileDidChange(to: id)
                    } else {
                        manager.activeProfileCleared()
                    }
                }
            },
            onHostQuitting: { _ in manager.stop(restoringProfile: false) },
            onDisconnectedWithoutQuit: { manager.rearmAwaitingProfileReport() }
        )

        let host = HostIncarnation(pid: 100, startTime: 1000, pidVersion: 1)
        // 1. Authenticated snapshot reports profile A.
        bridge.handle(
            .activeProfileChanged(sequence: 1, revision: 1, activeProfileID: profileA, activeProfileName: "Home", ownershipToken: UUID(), origin: .snapshot),
            from: host
        )
        #expect(!manager.isAwaitingProfileReport)

        // 2. Trigger switches A -> B. Rebrab confirms B through the trigger's correlated reply (PRF-019), then publishes
        //    the committed event tagged with that request.
        sources.report?({ $0.battery = .present(level: 10, source: .battery, isCharging: false) })
        #expect(applied == [profileB])
        let request = try #require(requests.last)
        #expect(manager.profileApplyFinished(ThawProfileReplies.Applied(
            requestID: request.requestID.uuidString, profileID: profileB, episodeGeneration: request.episodeGeneration,
            outcome: .applied, settingsApplied: true, problem: nil
        )))
        bridge.handle(
            .activeProfileChanged(
                sequence: 2, revision: 2, activeProfileID: profileB, activeProfileName: "Work", ownershipToken: UUID(),
                origin: .profileApply(requestID: request.requestID.uuidString)
            ),
            from: host
        )

        // 3. User disables Triggers: host closes socket (EOF without hostQuitting) -> hold re-arms!
        bridge.handleDisconnected(incarnation: host, didHearHostQuitting: false)
        #expect(manager.isAwaitingProfileReport)

        // 4. Opus N-2: raise battery above threshold so trigger B ends and secondary trigger C WOULD win if hold were absent!
        sources.report?({ $0.battery = .present(level: 80, source: .adapter, isCharging: true) })
        #expect(applied == [profileB], "Re-armed hold must block secondary trigger C while disconnected")

        // 5. Triggers exits on disable: stop(restoringProfile: true) MUST restore profile A despite awaitingProfileReport!
        manager.stop(restoringProfile: true)
        #expect(applied == [profileB, profileA])
    }

    @Test("Sol B1: authenticated A plus unconfirmed B does NOT restore A on disconnected exit")
    func disconnectedExitDoesNotRestoreUnconfirmedTriggerSwitch() throws {
        let suites = ScratchSuites(prefix: "TriggersUnconfirmedExit")
        let suite = try #require(suites.make())
        let manager = TriggersManager(store: suite)
        let profileA = UUID()
        let profileB = UUID()
        let sources = StubSources()
        var applied: [UUID] = []

        let trigger = Trigger(
            id: UUID(),
            condition: .batteryLevel(.init()),
            actions: [.switchProfile(profileID: profileB, name: "Work", restorePrevious: true)]
        )
        #expect(manager.save(trigger))

        manager.start(
            sources: sources,
            outputs: TriggerOutputs(
                holdItem: { _ in },
                releaseItem: { _ in },
                holdHiddenSection: {},
                releaseHiddenSection: {},
                applyProfile: { applied.append($0.profileID) },
                itemIDs: { _ in [] }
            ),
            clock: TriggerClock(now: { Date() }, after: { _, action in action(); return {} }),
            awaitsProfileReport: true
        )

        let bridge = TriggersHostEventBridge(
            onActiveProfileChanged: { id, _ in
                if let id {
                    manager.profileDidChange(to: id)
                } else {
                    manager.activeProfileCleared()
                }
            },
            onHostQuitting: { _ in manager.stop(restoringProfile: false) },
            onDisconnectedWithoutQuit: { manager.rearmAwaitingProfileReport() }
        )

        let host = HostIncarnation(pid: 100, startTime: 1000, pidVersion: 1)
        // Authenticated baseline A, then trigger requests B, but host NEVER confirms B before EOF!
        bridge.handle(
            .activeProfileChanged(sequence: 1, revision: 1, activeProfileID: profileA, activeProfileName: "Home", ownershipToken: UUID(), origin: .snapshot),
            from: host
        )
        sources.report?({ $0.battery = .present(level: 10, source: .battery, isCharging: false) })
        #expect(applied == [profileB])

        bridge.handleDisconnected(incarnation: host, didHearHostQuitting: false)
        #expect(manager.isAwaitingProfileReport)

        manager.stop(restoringProfile: true)
        #expect(applied == [profileB], "Unconfirmed switch B must NOT send restore A after socket disconnect")
    }

    @Test("Sol 4: authenticated nil snapshot clears pending expected queue AND stale savedSession")
    func authenticatedNilSnapshotClearsPendingExpectedQueueAndSavedSession() throws {
        // Part A: A -> B requested (unconfirmed in expected) -> disconnect -> reconnect to nil -> C wins & ends -> NO restore to B!
        let profileA = UUID()
        let profileB = UUID()
        let profileC = UUID()
        var appliedA: [UUID] = []
        var scheduledClocks: [@MainActor () -> Void] = []
        let engineA = TriggerEngine(
            outputs: TriggerOutputs(
                holdItem: { _ in },
                releaseItem: { _ in },
                holdHiddenSection: {},
                releaseHiddenSection: {},
                applyProfile: { appliedA.append($0.profileID) },
                itemIDs: { _ in [] }
            ),
            // Keep confirmation timers pending (not fired) so expected still holds B on reconnect!
            clock: TriggerClock(now: { Date() }, after: { _, action in
                scheduledClocks.append(action)
                return {}
            }),
            debounce: 0,
            awaitingProfileReport: true
        )
        let triggerB = Trigger(
            id: UUID(),
            condition: .batteryLevel(.init()),
            actions: [.switchProfile(profileID: profileB, name: "B", restorePrevious: true)]
        )
        let triggerC = Trigger(
            id: UUID(),
            condition: .power(.init(kind: .onPower)),
            actions: [.switchProfile(profileID: profileC, name: "C", restorePrevious: true)]
        )
        engineA.setTriggers([triggerB, triggerC])

        // Host reports A -> trigger B requests B (unconfirmed; B stays in expected queue!).
        engineA.profileDidChange(to: profileA)
        var lowBattery = TriggerEnvironment()
        lowBattery.battery = .present(level: 10, source: .battery, isCharging: false)
        engineA.update(lowBattery)
        #expect(appliedA == [profileB])

        // Disconnect re-arms hold; reconnect delivers authenticated nil snapshot BEFORE B's confirmation timer fires!
        engineA.rearmAwaitingProfileReport()
        engineA.activeProfileCleared()
        #expect(engineA.currentProfileID == nil)

        // Trigger B stops and Trigger C wins -> C is confirmed -> C ends -> MUST NOT restore stale unconfirmed B!
        var onAdapter = TriggerEnvironment()
        onAdapter.battery = .present(level: 80, source: .adapter, isCharging: true)
        engineA.update(onAdapter)
        #expect(appliedA == [profileB, profileC])
        engineA.profileDidChange(to: profileC)
        var unplugged = TriggerEnvironment()
        unplugged.battery = .present(level: 80, source: .battery, isCharging: false)
        engineA.update(unplugged)
        #expect(appliedA == [profileB, profileC], "Nil snapshot must clear expected queue so C never captures B as restoreTo")

        // Part B: stale savedSession from before restart is dropped on authenticated nil snapshot and never adopted later.
        let profileX = UUID()
        var appliedB: [UUID] = []
        var persistedSessionUpdates: [TriggerProfileSession?] = []
        let saved = TriggerProfileSession(owner: UUID(), applied: profileA, restoreTo: profileX, restores: true)
        let engineB = TriggerEngine(
            outputs: TriggerOutputs(
                holdItem: { _ in },
                releaseItem: { _ in },
                holdHiddenSection: {},
                releaseHiddenSection: {},
                applyProfile: { appliedB.append($0.profileID) },
                itemIDs: { _ in [] }
            ),
            clock: TriggerClock(now: { Date() }, after: { _, action in action(); return {} }),
            debounce: 0,
            awaitingProfileReport: true,
            savedSession: saved
        )
        engineB.onSessionChange = { persistedSessionUpdates.append($0) }

        engineB.activeProfileCleared()
        #expect(persistedSessionUpdates.last == .some(nil), "Clearing savedSession on nil snapshot must notify persistence")

        // Later named report for profileA must NOT resurrect the cleared savedSession or restore profileX on stop.
        engineB.profileDidChange(to: profileA)
        engineB.stop(restoreProfile: true)
        #expect(appliedB.isEmpty, "Cleared savedSession must never be adopted by a later named report")
    }

    @Test("Opus S2 & Sol 3: hand-launched Triggers without THAW_HOST_PID receives hostQuitting across drain race and terminates")
    func handLaunchedTriggersTerminatesOnAuthenticatedHostQuittingAcrossDrainRace() async throws {
        #expect(ModuleHostAddress.hostProcessIdentifier() == nil, "Test process simulates hand-launched module without THAW_HOST_PID")
        let root = try makeShortTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let hostID = "t.\(UUID().uuidString.prefix(8))"
        let gen1 = ModuleEnrollmentGeneration(roleGeneration: 1)
        let statusLock = OSAllocatedUnfairLock<RoleEnrollmentStatus>(initialState: .active(gen1))
        var serverReady = false

        let server = ModuleEventServer(
            configuration: ModuleEventServer.Configuration(
                hostBundleIdentifier: hostID,
                hostPID: getpid(),
                applicationSupport: root,
                temporaryDirectory: root,
                currentEnrollmentStatus: { _ in statusLock.withLock { $0 } },
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                    return .allow(.init(role: .triggers, identity: peer, startTime: nil, enrollmentGeneration: gen1))
                }
            ),
            onPeerReady: { role, _, _ in
                if role == .triggers { serverReady = true }
            }
        )
        try #require(server.start())
        defer { server.stop() }
        let path = try #require(server.socketPath)

        let suites = ScratchSuites(prefix: "TriggersHandLaunchedQuit")
        let suite = try #require(suites.make())
        let manager = TriggersManager(store: suite)
        manager.start(
            sources: StubSources(),
            outputs: TriggerOutputs(
                holdItem: { _ in },
                releaseItem: { _ in },
                holdHiddenSection: {},
                releaseHiddenSection: {},
                applyProfile: { _ in },
                itemIDs: { _ in [] }
            ),
            awaitsProfileReport: true
        )
        defer { manager.stop(restoringProfile: false) }

        let delegate = TriggersAppDelegate()
        var terminated = 0
        delegate.terminateForHostQuit = { terminated += 1 }
        _ = delegate.wireHostIntegration(
            manager: manager,
            hostBundleIdentifier: hostID,
            clientConfiguration: ModuleEventClient.Configuration(
                role: .triggers,
                hostBundleIdentifier: hostID,
                hostProcessIdentifier: nil,
                socketPathHint: path,
                moduleBundleURL: nil,
                applicationSupport: root,
                temporaryDirectory: root,
                watchRunningApps: false,
                runningHosts: { [.init(processIdentifier: getpid(), bundleIdentifier: hostID, bundleURL: nil)] },
                authenticator: { tokenData in
                    guard let peer = AnchoredTeam.ofAuditToken(tokenData) else { return .deny("bad") }
                    return .allow(HostIncarnation(pid: peer.pid, startTime: 1000, pidVersion: peer.pidVersion))
                }
            )
        )
        defer { delegate.tearDownForTesting() }

        for _ in 0 ..< 100 where !serverReady {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(serverReady)

        // Transition to .quittingDrain, queue an ordinary delivery ahead of broadcastHostQuitting,
        // and publish .unavailable only after broadcastHostQuitting is queued (Sol 3).
        let suppressedProfile = UUID()
        statusLock.withLock { $0 = .quittingDrain(gen1) }
        server.send(to: .triggers) { seq in
            .activeProfileChanged(
                sequence: seq,
                revision: 5,
                activeProfileID: suppressedProfile,
                activeProfileName: "Suppressed",
                ownershipToken: UUID(),
                origin: .profileApply(requestID: nil)
            )
        }
        server.broadcastHostQuitting(onBroadcastQueued: {
            statusLock.withLock { $0 = .unavailable }
        })

        for _ in 0 ..< 100 where terminated == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(terminated == 1, "Hand-launched Triggers must receive hostQuitting and terminate even with an ordinary send queued during drain")
        #expect(manager.currentProfileID != suppressedProfile)
    }
}
