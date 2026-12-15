//
//  TriggerEngineLateConfirmationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import TriggersCore

/// The last profile switch the engine asked for is confirmed by its reply or by Rebrab's tagged commit, even after its
/// wait ran out or a change you made cleared it (PRF-019, B-1); replies match by the request ID the engine made (B-6);
/// and Rebrab's own reapply that leaves only settings isn't yours (B-2).
@MainActor
@Suite("Trigger engine: late confirmations")
struct TriggerEngineLateConfirmationTests {
    @MainActor
    private final class Requests {
        var sent: [TriggerProfileRequest] = []
    }

    private let trigger = Trigger(
        id: .test(1),
        condition: .batteryLevel(.init(threshold: .below, percent: 20)),
        actions: [.switchProfile(profileID: .test(20), name: "P20", restorePrevious: true)]
    )

    /// An engine with Home (10) in place, and the trigger asking for Work (20) on a low battery.
    private func start() -> (TriggerEngine, Requests, ManualClock) {
        let requests = Requests()
        let clock = ManualClock()
        let outputs = TriggerOutputs(
            holdItem: { _ in }, releaseItem: { _ in }, holdHiddenSection: {}, releaseHiddenSection: {},
            applyProfile: { requests.sent.append($0) }, itemIDs: { _ in [] }
        )
        let engine = TriggerEngine(outputs: outputs, clock: clock.triggerClock)
        engine.setTriggers([trigger])
        engine.profileDidChange(to: .test(10))
        battery(10, engine)
        return (engine, requests, clock)
    }

    private func battery(_ level: Int, _ engine: TriggerEngine) {
        var env = engine.environment
        env.battery = .present(level: level, source: level < 20 ? .battery : .adapter, isCharging: level >= 20)
        engine.update(env)
    }

    private func reply(
        _ request: TriggerProfileRequest, _ outcome: ThawProfileReplies.ApplyOutcome, settings: Bool = true, retry: Bool = false,
        episode: UUID?? = .none
    ) -> ThawProfileReplies.Applied {
        ThawProfileReplies.Applied(
            requestID: request.requestID.uuidString, profileID: request.profileID,
            episodeGeneration: episode ?? request.episodeGeneration, outcome: outcome, settingsApplied: settings,
            retryPending: retry, problem: nil
        )
    }

    @Test("A retry that lands after the wait ran out is still the trigger's: its tagged commit confirms it, and it restores")
    func lateCommitAfterTheWindowIsAdopted() throws {
        let (engine, requests, clock) = start()
        let work = try #require(requests.sent.last)
        #expect(work.profileID == .test(20))
        #expect(engine.profileApplyFinished(reply(work, .refused, settings: false, retry: true)), "the retry is still to come")
        #expect(engine.effectiveProfileID == .test(20), "still waiting on it")
        clock.advance(by: TriggerEngine.confirmationWindow + 1)
        #expect(engine.effectiveProfileID == .test(10), "the wait ran out")

        engine.profileCommitted(requestID: work.requestID.uuidString, activeProfileID: .test(20), attempted: .test(20))
        #expect(engine.currentProfileID == .test(20))
        #expect(engine.status(of: trigger) == .active)
        #expect(!engine.profileApplyFinished(reply(work, .applied)), "its reply after the commit is stale")

        battery(80, engine)
        clock.advance(by: 2)
        #expect(requests.sent.last?.profileID == .test(10), "Home comes back when the battery recovers")
    }

    @Test("A change of yours that commits before the trigger's own doesn't lose the trigger's switch")
    func untaggedChangeThenTaggedCommitAdopts() throws {
        let (engine, requests, clock) = start()
        let work = try #require(requests.sent.last)
        engine.profileDidChange(to: .test(30))
        #expect(engine.currentProfileID == .test(30))
        engine.profileCommitted(requestID: work.requestID.uuidString, activeProfileID: .test(20), attempted: .test(20))
        #expect(engine.currentProfileID == .test(20) && engine.status(of: trigger) == .active)
        battery(80, engine)
        clock.advance(by: 2)
        #expect(requests.sent.last?.profileID == .test(10))
    }

    @Test("A tagged commit for another request is a change like an untagged one")
    func otherTaggedCommitIsAChange() throws {
        let (engine, requests, _) = start()
        _ = try #require(requests.sent.last)
        engine.profileCommitted(requestID: UUID().uuidString, activeProfileID: .test(30), attempted: .test(30))
        #expect(engine.currentProfileID == .test(30))
        #expect(engine.status(of: trigger) == .yieldedToYou)
    }

    @Test("A reply that a retry is pending keeps the request open; the retry's answer settles it")
    func retryPendingKeepsWaiting() throws {
        let (engine, requests, _) = start()
        let work = try #require(requests.sent.last)
        #expect(engine.profileApplyFinished(reply(work, .refused, settings: false, retry: true)))
        #expect(engine.profile == nil && engine.effectiveProfileID == .test(20))
        #expect(engine.profileApplyFinished(reply(work, .applied)))
        #expect(engine.currentProfileID == .test(20) && engine.profile?.applied == .test(20))
    }

    @Test("A reply is matched by the request ID the engine made; an episode, when echoed, must match too")
    func replyCorrelatesByRequestID() throws {
        let (engine, requests, _) = start()
        let work = try #require(requests.sent.last)
        #expect(!engine.profileApplyFinished(reply(work, .applied, episode: .some(UUID()))), "another episode isn't this one")
        #expect(engine.profileApplyFinished(reply(work, .applied, episode: .some(nil))), "a host that dropped the episode still answers")
        #expect(engine.currentProfileID == .test(20) && engine.profile?.restoreTo == .test(10))
    }

    @Test("Rebrab's own reapply of the trigger's profile that leaves only its settings isn't yours, so Home still comes back")
    func ownMixedReapplyIsNotAnOverride() throws {
        let (engine, requests, clock) = start()
        let work = try #require(requests.sent.last)
        #expect(engine.profileApplyFinished(reply(work, .applied)))
        engine.profileDidChange(to: nil, attempted: .test(20))
        #expect(engine.status(of: trigger) == .active)
        battery(80, engine)
        clock.advance(by: 2)
        #expect(requests.sent.last?.profileID == .test(10))
    }
}
