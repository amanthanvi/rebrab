//
//  TriggerEngineRoundThreeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import TriggersCore

/// PRF-019 Stage 1 (#413), the third review round: only the last request's own ID confirms it (B-1, N2), any other
/// tagged commit is exactly an untagged change (N7), and a superseded answer after a change you made keeps the trigger
/// yielded to you (B1).
@MainActor
@Suite("Trigger engine: review round three")
struct TriggerEngineRoundThreeTests {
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
    private func start() -> (TriggerEngine, Requests) {
        let requests = Requests()
        let outputs = TriggerOutputs(
            holdItem: { _ in }, releaseItem: { _ in }, holdHiddenSection: {}, releaseHiddenSection: {},
            applyProfile: { requests.sent.append($0) }, itemIDs: { _ in [] }
        )
        let engine = TriggerEngine(outputs: outputs, clock: ManualClock().triggerClock)
        engine.setTriggers([trigger])
        engine.profileDidChange(to: .test(10))
        var env = engine.environment
        env.battery = .present(level: 10, source: .battery, isCharging: false)
        engine.update(env)
        return (engine, requests)
    }

    private func reply(_ request: TriggerProfileRequest, _ outcome: ThawProfileReplies.ApplyOutcome) -> ThawProfileReplies.Applied {
        ThawProfileReplies.Applied(
            requestID: request.requestID.uuidString, profileID: request.profileID, episodeGeneration: request.episodeGeneration,
            outcome: outcome, settingsApplied: outcome == .applied, retryPending: false, problem: nil
        )
    }

    @Test("A commit of the trigger's own profile tagged with another request doesn't confirm the trigger's request")
    func ownProfileUnderAnotherRequestDoesNotConfirm() throws {
        let (engine, requests) = start()
        let work = try #require(requests.sent.last)
        #expect(work.profileID == .test(20))
        engine.profileCommitted(requestID: UUID().uuidString, activeProfileID: .test(20), attempted: .test(20))
        #expect(engine.profile == nil, "no session is taken up from another request's commit")
        #expect(engine.profileApplyFinished(reply(work, .applied)), "the trigger's own answer is still awaited")
        #expect(engine.profile?.applied == .test(20) && engine.profile?.restoreTo == .test(10))
    }

    @Test("A tagged commit of another request naming no profile goes exactly as an untagged one does")
    func otherTaggedCommitWithNoProfileIsAnUntaggedChange() throws {
        let (tagged, taggedRequests) = start()
        let (untagged, untaggedRequests) = start()
        for (engine, requests) in [(tagged, taggedRequests), (untagged, untaggedRequests)] {
            let work = try #require(requests.sent.last)
            #expect(engine.profileApplyFinished(reply(work, .applied)))
        }
        tagged.profileCommitted(requestID: UUID().uuidString, activeProfileID: nil, attempted: nil)
        untagged.profileDidChange(to: nil)
        #expect(tagged.profile == untagged.profile)
        #expect(tagged.profile?.restoreTo == .test(10), "the switch back to Home is kept, as a change of yours keeps it")
        #expect(tagged.currentProfileID == nil && tagged.status(of: trigger) == untagged.status(of: trigger))
        #expect(tagged.status(of: trigger) == .yieldedToYou)
    }

    @Test("A superseded answer after a change you made leaves the trigger yielded to you")
    func supersededAfterYourChangeStaysYielded() throws {
        let (engine, requests) = start()
        let work = try #require(requests.sent.last)
        engine.profileDidChange(to: .test(30))
        #expect(engine.status(of: trigger) == .yieldedToYou)
        #expect(engine.profileApplyFinished(reply(work, .superseded)))
        #expect(engine.status(of: trigger) == .yieldedToYou && engine.currentProfileID == .test(30))
        #expect(engine.profile == nil)
    }
}
