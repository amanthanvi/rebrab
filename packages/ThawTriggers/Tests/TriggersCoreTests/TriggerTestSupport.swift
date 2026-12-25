//
//  TriggerTestSupport.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleTestSupport
@testable import TriggersCore

/// A clock the test moves by hand, so debounce and delays need no waiting.
@MainActor
final class ManualClock {
    private struct Job {
        var id: Int
        var due: TimeInterval
        var action: @MainActor () -> Void
    }

    private var jobs: [Job] = []
    private var nextID = 0
    private(set) var time: TimeInterval = 0
    var wallOffset: TimeInterval = 0
    var advanceAfterNextRead: TimeInterval = 0

    var triggerClock: TriggerClock {
        TriggerClock(
            now: { [self] in Date(timeIntervalSince1970: 1_800_000_000 + time + wallOffset) },
            continuousNanoseconds: { [self] in
                let value = UInt64((time * 1e9).rounded())
                time += advanceAfterNextRead
                advanceAfterNextRead = 0
                return value
            }
        ) { [self] seconds, action in
            nextID += 1
            let id = nextID
            jobs.append(Job(id: id, due: time + seconds, action: action))
            return { [self] in jobs.removeAll { $0.id == id } }
        }
    }

    var pendingCount: Int {
        jobs.count
    }

    /// Simulates a callback already enqueued when its timer is cancelled.
    var nextAction: (@MainActor () -> Void)? {
        jobs.min { $0.due < $1.due }?.action
    }

    /// Time passes without delivering any callbacks while the module is suspended.
    func elapseWithoutRunning(by seconds: TimeInterval) {
        time += seconds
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

/// Records what the engine asks Rebrab to do.
@MainActor
final class RecordedOutputs {
    var events: [String] = []
    var items: [String: [String]] = [:]

    var outputs: TriggerOutputs {
        TriggerOutputs(
            holdItem: { [self] in events.append("+\($0)") },
            releaseItem: { [self] in events.append("-\($0)") },
            holdHiddenSection: { [self] in events.append("+section") },
            releaseHiddenSection: { [self] in events.append("-section") },
            applyProfile: { [self] in events.append("profile \($0.profileID.uuidString.prefix(4))") },
            itemIDs: { [self] in items[$0] ?? [] }
        )
    }
}

/// Stands in for the system: tests change the environment and see what was configured and requested.
@MainActor
final class FakeSources: TriggerSources {
    var report: (@MainActor (_ change: (inout TriggerEnvironment) -> Void) -> Void)?
    var configured: [SourceNeeds] = []
    var requested: [TriggerPermission] = []
    var place: (latitude: Double, longitude: Double)?

    func configure(_ needs: SourceNeeds) {
        configured.append(needs)
    }

    func requestPermission(_ permission: TriggerPermission) {
        requested.append(permission)
    }

    func refreshPermissions() {}

    func currentPlace() async -> (latitude: Double, longitude: Double)? {
        place
    }

    func change(_ change: (inout TriggerEnvironment) -> Void) {
        report?(change)
    }
}

extension UUID {
    static func test(_ n: UInt8) -> UUID {
        UUID(uuid: (n, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    }
}

@MainActor
extension TriggerEngine {
    /// Simulates the correlated callback for an expected apply, or an independent profile change.
    func observedProfile(_ id: UUID) {
        if let request = expected?.request, id == request.profileID {
            _ = profileApplyFinished(.init(
                requestID: request.requestID.uuidString, profileID: id, episodeGeneration: request.episodeGeneration,
                outcome: .applied, settingsApplied: true, problem: nil
            ))
        } else {
            profileDidChange(to: id)
        }
    }
}

@MainActor
extension TriggersManager {
    func observedProfile(_ id: UUID) {
        engine?.observedProfile(id)
    }
}

/// A manager over a scratch store at a fixed time, stopped when the body ends. The body starts it.
@MainActor
func withManager(_ body: (TriggersManager, UserDefaults, FakeSources, RecordedOutputs, ManualClock) throws -> Void) throws {
    let suite = ScratchSuites.name("TriggersManager")
    let store = try #require(UserDefaults(suiteName: suite))
    defer { ScratchSuites.remove(suite) }
    let manager = TriggersManager(store: store, now: { Date(timeIntervalSince1970: 1_800_000_000) })
    let sources = FakeSources()
    let outputs = RecordedOutputs()
    let clock = ManualClock()
    defer { manager.stop() }
    try body(manager, store, sources, outputs, clock)
}

@MainActor
func start(_ manager: TriggersManager, _ sources: FakeSources, _ outputs: RecordedOutputs, _ clock: ManualClock) {
    manager.start(sources: sources, outputs: outputs.outputs, clock: clock.triggerClock)
}

/// Rebrab's answer to `request`.
func reply(
    _ request: TriggerProfileRequest, _ outcome: ThawProfileReplies.ApplyOutcome = .applied, settings: Bool = true, retry: Bool = false,
    episode: UUID?? = .none
) -> ThawProfileReplies.Applied {
    ThawProfileReplies.Applied(
        requestID: request.requestID.uuidString, profileID: request.profileID,
        episodeGeneration: episode ?? request.episodeGeneration, outcome: outcome, settingsApplied: settings,
        retryPending: retry, problem: nil
    )
}
