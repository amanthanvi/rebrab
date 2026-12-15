//
//  TriggerEnginePauseProfileTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import TriggersCore

extension TriggerEnginePauseTests {
    private var work: Trigger {
        Trigger(
            id: .test(1),
            condition: .vpn(.init()),
            actions: [.switchProfile(profileID: .test(20), name: "Work", restorePrevious: true)]
        )
    }

    private func reply(_ request: TriggerProfileRequest, retry: Bool = false) -> ThawProfileReplies.Applied {
        .init(
            requestID: request.requestID.uuidString, profileID: request.profileID, episodeGeneration: request.episodeGeneration,
            outcome: retry ? .unverified : .applied, settingsApplied: true, retryPending: retry, problem: nil
        )
    }

    private var travel: Trigger {
        Trigger(
            condition: .focus(.init()),
            actions: [.switchProfile(profileID: .test(30), name: "Travel", restorePrevious: true)]
        )
    }

    private func superseded(_ request: TriggerProfileRequest) -> ThawProfileReplies.Applied {
        .init(
            requestID: request.requestID.uuidString, profileID: request.profileID, episodeGeneration: request.episodeGeneration,
            outcome: .superseded, settingsApplied: false, problem: nil
        )
    }

    private func editWorkInZen() throws -> (TriggerEngine, TriggerPause, UUID, TriggerProfileRequest) {
        let travelRule = travel
        let (engine, pause, session) = try start([work, travelRule])
        engine.sample(true, enabled: false)
        let request = try #require(engine.expected?.request)
        engine.setZen(true, session: session)
        var edited = work
        edited.name = "Edited"
        engine.setTriggers([edited, travelRule])
        return (engine, pause, session, request)
    }

    private func startTravel(_ engine: TriggerEngine, _ pause: TriggerPause, _ session: UUID) throws {
        engine.setZen(false, session: session)
        try #require(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(true, focus: .on, enabled: false)
        clock.advance(by: 2)
    }

    @Test("An admitted switch outlives its edited rule as an observation only", arguments: [true, false], [true, false])
    func retiredObservation(taggedCommit: Bool, travelFirst: Bool) throws {
        let (engine, pause, session, request) = try editWorkInZen()
        if travelFirst {
            try startTravel(engine, pause, session)
            #expect(out.events == ["profile 1400"])
        }
        if taggedCommit {
            engine.profileCommitted(requestID: request.requestID.uuidString, activeProfileID: .test(20), attempted: nil, session: session)
        } else {
            #expect(engine.profileApplyFinished(reply(request), session: session))
        }
        #expect(engine.currentProfileID == .test(20))
        #expect(engine.profile == nil)
        if !travelFirst {
            #expect(out.events == ["profile 1400"])
            try startTravel(engine, pause, session)
        }
        let next = try #require(engine.expected?.request)
        #expect(next.profileID == .test(30))
        engine.profileCommitted(requestID: request.requestID.uuidString, activeProfileID: .test(20), attempted: nil, session: session)
        #expect(engine.expected?.request == next)
        #expect(engine.profileApplyFinished(reply(next, retry: true), session: session))
        #expect(engine.profileApplyFinished(reply(next), session: session))
        engine.profileCommitted(requestID: request.requestID.uuidString, activeProfileID: .test(20), attempted: nil, session: session)
        #expect(engine.currentProfileID == next.profileID)
        #expect(engine.profileOverrideOwner == engine.triggers.last?.id)
        #expect(!engine.profileApplyFinished(reply(request), session: session))
        engine.sample(true, enabled: false)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400", "profile 1E00", "profile 1400"])
    }

    @Test("A preflight retirement unblocks only a still-current rule", arguments: [true, false])
    func observationSuperseded(stillTrue: Bool) throws {
        let (engine, pause, session, request) = try editWorkInZen()
        try startTravel(engine, pause, session)
        if !stillTrue { engine.sample(true, enabled: false) }
        #expect(engine.profileApplyFinished(superseded(request), session: session))
        if stillTrue {
            let next = try #require(engine.expected?.request)
            #expect(engine.profileApplyFinished(reply(next), session: session))
            engine.sample(true, enabled: false)
        }
        clock.advance(by: 2)
        #expect(out.events == (stillTrue ? ["profile 1400", "profile 1E00", "profile 0A00"] : ["profile 1400"]))
    }

    @Test("An unanswered retired switch cannot block forever or supply a guessed restore target")
    func observationTimeout() throws {
        let (engine, pause, session, request) = try editWorkInZen()
        try startTravel(engine, pause, session)
        clock.advance(by: TriggerEngine.confirmationWindow + 1)
        let next = try #require(engine.expected?.request)
        engine.profileCommitted(requestID: request.requestID.uuidString, activeProfileID: .test(20), attempted: nil, session: session)
        #expect(engine.profileApplyFinished(reply(next), session: session))
        #expect(engine.currentProfileID == .test(30))
        engine.sample(true, enabled: false)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400", "profile 1E00"])
    }

    @Test("A manual pick during the observation wait wins over Travel and the late commit")
    func manualDuringObservation() throws {
        let (engine, pause, session, request) = try editWorkInZen()
        try startTravel(engine, pause, session)
        engine.profileDidChange(to: .test(40), session: session)
        #expect(engine.profileApplyFinished(reply(request), session: session))
        clock.advance(by: TriggerEngine.confirmationWindow + 1)
        #expect(engine.currentProfileID == .test(40))
        #expect(out.events == ["profile 1400"])
    }

    @Test("Ending the wait in Zen still permits a genuine observation until another request is sent")
    func observationDuringLongZen() throws {
        let (engine, pause, session, request) = try editWorkInZen()
        clock.advance(by: TriggerEngine.confirmationWindow + 1)
        #expect(engine.profileApplyFinished(reply(request), session: session))
        #expect(engine.currentProfileID == .test(20))
        #expect(engine.profile == nil && out.events == ["profile 1400"])
        try startTravel(engine, pause, session)
        #expect(engine.expected?.candidate?.restoreTo == .test(20))
    }

    @Test("A replacement invalidates a retired switch and its already-enqueued timeout")
    func replacementDuringObservation() throws {
        let (engine, pause, session, request) = try editWorkInZen()
        let timeout = try #require(clock.nextAction)
        let replacement = engine.beginHostSession(zen: false)
        engine.profileDidChange(to: .test(40), session: replacement)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(true, focus: .on, enabled: false)
        clock.advance(by: 2)
        timeout()
        #expect(!engine.profileApplyFinished(reply(request), session: session))
        #expect(engine.currentProfileID == .test(40))
        #expect(engine.expected?.candidate?.restoreTo == .test(40))
    }

    @Test("A manual choice before or after a rule edit takes precedence over a late commit", arguments: [true, false])
    func retiredAfterManualChoice(editFirst: Bool) throws {
        let (engine, _, session) = try start([work])
        engine.sample(true)
        let request = try #require(engine.expected?.request)
        engine.setZen(true, session: session)
        if editFirst { engine.setTriggers([]) }
        engine.profileDidChange(to: .test(30), session: session)
        if !editFirst { engine.setTriggers([]) }
        engine.profileCommitted(requestID: request.requestID.uuidString, activeProfileID: .test(20), attempted: nil, session: session)
        #expect(engine.currentProfileID == .test(30))
        #expect(engine.profile == nil)
    }

    private func pendingMeeting(workRetry: Bool) throws -> (TriggerEngine, TriggerPause, UUID, TriggerProfileRequest, TriggerProfileRequest) {
        let meeting = Trigger(
            condition: .focus(.init()),
            actions: [.switchProfile(profileID: .test(30), name: "Meeting", restorePrevious: true)]
        )
        let (engine, pause, session) = try start([meeting, work])
        engine.sample(true, enabled: false)
        let initial = try #require(engine.expected?.request)
        #expect(engine.profileApplyFinished(reply(initial, retry: workRetry), session: session))
        engine.sample(true, focus: .on, enabled: false)
        clock.advance(by: 2)
        let challenger = try #require(engine.expected?.request)
        #expect(challenger.profileID == .test(30))
        return (engine, pause, session, initial, challenger)
    }

    @Test("Superseding Meeting before admission leaves the confirmed Work restore intact")
    func supersededChallenger() throws {
        let (engine, _, session, initial, challenger) = try pendingMeeting(workRetry: false)
        engine.profileCommitted(requestID: initial.requestID.uuidString, activeProfileID: .test(20), attempted: nil, session: session)
        #expect(engine.expected?.request == challenger)
        #expect(engine.profileApplyFinished(superseded(challenger), session: session))
        #expect(engine.profileOverrideOwner == work.id)
        engine.sample(true, enabled: false)
        clock.advance(by: 2)
        engine.sample(false, enabled: false)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400", "profile 1E00", "profile 0A00"])
    }

    @Test("Ending confirmed Work while Meeting is undecided retires ownership without a deferred restore")
    func endWithPendingChallenger() throws {
        let (engine, _, session, _, challenger) = try pendingMeeting(workRetry: false)
        #expect(engine.endProfileOverride(of: work.id))
        #expect(engine.profileOverrideOwner == nil)
        #expect(engine.profileApplyFinished(superseded(challenger), session: session))
        engine.sample(false, enabled: false)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400", "profile 1E00"])
    }

    private func provisionalWorkAndChallenger() throws -> (TriggerEngine, TriggerPause, UUID, TriggerProfileRequest, TriggerProfileRequest) {
        let (engine, pause, session, initial, challenger) = try pendingMeeting(workRetry: true)
        engine.setZen(true, session: session)
        return (engine, pause, session, initial, challenger)
    }

    private func resumeBothFalse(_ engine: TriggerEngine, _ pause: TriggerPause, _ session: UUID) throws {
        engine.setZen(false, session: session)
        try #require(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(false, enabled: false)
        clock.advance(by: 2)
    }

    @Test("Zen retires both the pending challenger and the provisional Work retry in either order", arguments: [true, false])
    func supersededProvisionalAndChallenger(workFirst: Bool) throws {
        let (engine, pause, session, initial, challenger) = try provisionalWorkAndChallenger()
        let order = workFirst ? [initial, challenger] : [challenger, initial]
        for request in order {
            #expect(engine.profileApplyFinished(superseded(request), session: session))
        }
        #expect(!engine.profileApplyFinished(reply(initial), session: session))
        engine.profileCommitted(requestID: initial.requestID.uuidString, activeProfileID: .test(20), attempted: nil, session: session)
        #expect(engine.currentProfileID == nil)
        #expect(engine.profile == nil)
        #expect(out.events == ["profile 1400", "profile 1E00"])
        try resumeBothFalse(engine, pause, session)
        #expect(out.events == ["profile 1400", "profile 1E00"])
    }

    @Test("Resume cannot restore provisional Work before its own final answer", arguments: [true, false], [true, false])
    func delayedRetryAnswer(applied: Bool, workFirst: Bool) throws {
        let (engine, pause, session, initial, challenger) = try provisionalWorkAndChallenger()
        if !workFirst {
            #expect(engine.profileApplyFinished(superseded(challenger), session: session))
        }
        try resumeBothFalse(engine, pause, session)
        #expect(out.events == ["profile 1400", "profile 1E00"])
        #expect(engine.profileApplyFinished(applied ? reply(initial) : superseded(initial), session: session))
        if workFirst {
            #expect(out.events == ["profile 1400", "profile 1E00"])
            #expect(engine.profileApplyFinished(superseded(challenger), session: session))
        }
        let expected = applied ? ["profile 1400", "profile 1E00", "profile 0A00"] : ["profile 1400", "profile 1E00"]
        #expect(out.events == expected)
        #expect(!engine.profileApplyFinished(reply(initial), session: session))
        engine.sample(false, enabled: false)
        #expect(out.events == expected)
    }

    @Test("A late tagged commit can settle the older retry and restore exactly once")
    func delayedRetryCommit() throws {
        let (engine, pause, session, initial, challenger) = try provisionalWorkAndChallenger()
        #expect(engine.profileApplyFinished(superseded(challenger), session: session))
        try resumeBothFalse(engine, pause, session)
        #expect(out.events == ["profile 1400", "profile 1E00"])
        engine.profileCommitted(requestID: initial.requestID.uuidString, activeProfileID: .test(20), attempted: nil, session: session)
        #expect(!engine.profileApplyFinished(reply(initial), session: session))
        #expect(out.events == ["profile 1400", "profile 1E00", "profile 0A00"])
    }

    @Test("Explicit retirement or stop cannot restore a provisional switch or let its final answer restore later", arguments: [true, false])
    func provisionalExplicitAction(stop: Bool) throws {
        let (engine, pause, session, initial, challenger) = try provisionalWorkAndChallenger()
        #expect(engine.profileApplyFinished(superseded(challenger), session: session))
        engine.setZen(false, session: session)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(true, enabled: false)
        clock.advance(by: 2)
        #expect(!engine.isCurrentSessionConfirmed)
        #expect(!engine.endProfileOverride(of: work.id))
        if stop {
            #expect(!engine.stop(restoreProfile: true))
        } else {
            engine.suspend(applying: nil)
        }
        #expect(!engine.profileApplyFinished(reply(initial), session: session))
        #expect(out.events == ["profile 1400", "profile 1E00"])
    }

    @Test("An attempted settings commit alone is provisional until its terminal answer")
    func delayedSettingsCommit() throws {
        let (engine, _, session) = try start([work])
        engine.sample(true)
        let initial = try #require(engine.expected?.request)
        engine.profileCommitted(requestID: initial.requestID.uuidString, activeProfileID: nil, attempted: .test(20), session: session)
        engine.sample(false)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400"])
        #expect(engine.profileApplyFinished(reply(initial), session: session))
        #expect(out.events == ["profile 1400", "profile 0A00"])
    }

    @Test("A manual choice while a challenger is pending displaces the older retry too")
    func manualDuringRetry() throws {
        let (engine, _, session) = try start([travel, work])
        engine.sample(true, enabled: false)
        let initial = try #require(engine.expected?.request)
        #expect(engine.profileApplyFinished(reply(initial, retry: true), session: session))
        engine.sample(true, focus: .on, enabled: false)
        clock.advance(by: 2)
        let challenger = try #require(engine.expected?.request)
        engine.profileDidChange(to: .test(40), session: session)
        engine.profileCommitted(requestID: initial.requestID.uuidString, activeProfileID: .test(20), attempted: nil, session: session)
        #expect(engine.profileApplyFinished(superseded(challenger), session: session))
        #expect(engine.currentProfileID == .test(40))
        #expect(engine.profile == nil)
    }

    @Test("The host's origin distinguishes stale self tags from an independent tagged choice")
    func independentTaggedChoice() throws {
        let (engine, _, session) = try start([work])
        engine.sample(true)
        let request = try #require(engine.expected?.request)
        #expect(engine.profileApplyFinished(reply(request), session: session))
        let unrelated = UUID().uuidString
        engine.profileCommitted(requestID: unrelated, activeProfileID: .test(40), attempted: nil, session: session)
        #expect(engine.profileOverrideOwner == work.id)
        #expect(engine.currentProfileID == .test(20))
        engine.profileCommitted(requestID: unrelated, activeProfileID: .test(40), attempted: nil, session: session, origin: .independent)
        #expect(engine.profileOverrideOwner == nil)
        #expect(engine.currentProfileID == .test(40))
        engine.sample(false)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400"])
    }

    @Test("A manual choice after both rules end wins over a delayed positive answer")
    func manualAfterResume() throws {
        let (engine, pause, session, initial, challenger) = try provisionalWorkAndChallenger()
        #expect(engine.profileApplyFinished(superseded(challenger), session: session))
        try resumeBothFalse(engine, pause, session)
        engine.profileDidChange(to: .test(40), session: session)
        #expect(!engine.profileApplyFinished(reply(initial), session: session))
        engine.profileCommitted(requestID: initial.requestID.uuidString, activeProfileID: .test(20), attempted: nil, session: session)
        #expect(engine.currentProfileID == .test(40))
        #expect(out.events == ["profile 1400", "profile 1E00"])
    }

    @Test("A genuine late terminal observation is kept while paused, and only fresh false can restore")
    func lateReply() throws {
        let (engine, pause, session) = try start([work])
        engine.sample(true)
        let request = try #require(engine.expected?.request)
        engine.sample(false)
        clock.advance(by: 1)
        engine.setZen(true, session: session)
        #expect(engine.profileApplyFinished(reply(request, retry: true), session: session))
        #expect(engine.profileOverrideOwner == nil)
        clock.advance(by: TriggerEngine.confirmationWindow + 1)
        #expect(engine.profileApplyFinished(reply(request), session: session))
        #expect(engine.currentProfileID == .test(20))
        #expect(!engine.profileApplyFinished(reply(request), session: session))
        engine.setZen(false, session: session)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(nil)
        clock.advance(by: 100)
        #expect(out.events == ["profile 1400"])
        engine.sample(false)
        #expect(out.events == ["profile 1400", "profile 0A00"])
    }

    @Test("Only a new activation can replace the provisional Work request across Zen", arguments: [true, false], [true, false])
    func provisionalReactivation(cleared: Bool, competing: Bool) throws {
        let (engine, pause, session) = try start(competing ? [work, travel] : [work])
        engine.sample(true)
        let first = try #require(engine.expected?.request)
        #expect(engine.profileApplyFinished(reply(first, retry: true), session: session))
        engine.setZen(true, session: session)
        engine.setZen(false, session: session)
        try #require(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        let focus: FocusReading = competing ? .on : .off
        engine.sample(true, focus: focus, enabled: false)
        clock.advance(by: 2)
        if cleared {
            engine.sample(false, focus: focus, enabled: false)
            clock.advance(by: 2)
            #expect(!engine.isActive(work.id))
        }
        engine.sample(true, focus: focus, enabled: false)
        clock.advance(by: 2)
        #expect(engine.profileApplyFinished(superseded(first), session: session))
        engine.sample(true, focus: focus, enabled: false)
        clock.advance(by: 2)
        guard cleared else {
            #expect(out.events == ["profile 1400"])
            return
        }
        let expected = competing ? ["profile 1400", "profile 1E00", "profile 1400"] : ["profile 1400", "profile 1400"]
        #expect(out.events == expected)
        let next = try #require(engine.expected?.request)
        #expect(next.requestID != first.requestID)
        #expect(next.episodeGeneration != first.episodeGeneration)
        #expect(!engine.profileApplyFinished(reply(first), session: session))
        #expect(engine.profileOverrideOwner == nil)
        #expect(engine.profileApplyFinished(reply(next), session: session))
        #expect(engine.profileOverrideOwner == work.id)
    }

    @Test("A superseded retry cannot restore from its provisional settings after a pause")
    func supersededRetry() throws {
        let (engine, pause, session) = try start([work])
        engine.sample(true)
        let request = try #require(engine.expected?.request)
        #expect(engine.profileApplyFinished(reply(request, retry: true), session: session))
        engine.setZen(true, session: session)
        #expect(engine.profileApplyFinished(superseded(request), session: session))
        engine.setZen(false, session: session)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(false)
        clock.advance(by: 3)
        #expect(out.events == ["profile 1400"])
    }

    @Test("A manual choice, including a refused pick, wins over the pending apply and survives reconnect", arguments: [10, 30])
    func manualWins(_ choice: UInt8) throws {
        let (engine, pause, session) = try start([work])
        engine.sample(true)
        let request = try #require(engine.expected?.request)
        engine.sample(true, focus: .on)
        engine.profileDidChange(to: .test(choice), session: session)
        #expect(engine.profileApplyFinished(reply(request), session: session))
        #expect(engine.currentProfileID == .test(choice))
        #expect(engine.profileOverrideOwner == nil)
        engine.rearmAwaitingProfileReport(session: session)
        let next = engine.beginHostSession(zen: false)
        engine.profileDidChange(to: .test(choice), session: next)
        engine.sample(false, focus: .on)
        engine.sample(true)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(true)
        #expect(engine.status(of: work) == .yieldedToYou)
        engine.sample(false)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400"])
        engine.sample(true)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400", "profile 1400"])
    }

    @Test("A replacement rejects old observations, acknowledgments and EOF even without prior loss")
    func replacement() throws {
        let (engine, pause, session) = try start([work])
        engine.sample(true)
        let request = try #require(engine.expected?.request)
        engine.setZen(true, session: session)
        let old = pause.snapshot
        let next = engine.beginHostSession(zen: false)
        #expect(!engine.acknowledgeHolds(old.id, retained: [:]))
        #expect(!engine.profileApplyFinished(reply(request), session: session))
        engine.profileDidChange(to: .test(20), session: next)
        engine.profileCommitted(requestID: request.requestID.uuidString, activeProfileID: .test(30), attempted: nil, session: session)
        engine.activeProfileCleared(session: session)
        engine.rearmAwaitingProfileReport(session: session)
        engine.setZen(true, session: session)
        #expect(engine.currentProfileID == .test(20))
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(true)
        #expect(engine.profileOverrideOwner == nil)
        engine.sample(false)
        clock.advance(by: 2)
        #expect(!engine.isActive(work.id))
        #expect(out.events == ["profile 1400"])
    }

    @Test("End Override retires ownership while paused without scheduling a later restore")
    func endWhilePaused() throws {
        let (engine, pause, session) = try start([work])
        engine.sample(true)
        let request = try #require(engine.expected?.request)
        engine.setZen(true, session: session)
        engine.profileCommitted(requestID: request.requestID.uuidString, activeProfileID: .test(20), attempted: nil, session: session)
        #expect(engine.profileOverrideOwner == work.id)
        #expect(engine.endProfileOverride(of: work.id))
        #expect(engine.profileOverrideOwner == nil)
        engine.setZen(false, session: session)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(true)
        engine.sample(false)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400"])
    }

    @Test("Edits, disable and deletion retire pending ownership and cannot be undone by a late commit", arguments: [0, 1, 2])
    func retirement(_ edit: Int) throws {
        var rule = work
        rule.actions.append(.showHiddenSection)
        let (engine, pause, session) = try start([rule])
        engine.sample(true)
        let request = try #require(engine.expected?.request)
        engine.setZen(true, session: session)
        rule.name = "Edited"
        rule.isEnabled = edit == 0
        engine.setTriggers(edit == 2 ? [] : [rule])
        #expect(pause.snapshot.desired.isEmpty)
        engine.profileCommitted(requestID: request.requestID.uuidString, activeProfileID: .test(20), attempted: nil, session: session)
        #expect(engine.profileOverrideOwner == nil)
        engine.setZen(false, session: session)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(true)
        clock.advance(by: 3)
        #expect(pause.snapshot.desired.isEmpty)
        engine.sample(false)
        clock.advance(by: 3)
        #expect(out.events == ["profile 1400"])
    }

    @Test("All Off, an off profile, dry run and stop cannot dispatch while paused, syncing or disconnected")
    func explicitActions() throws {
        let (engine, pause, session) = try start([work, section])
        engine.sample(true)
        let request = try #require(engine.expected?.request)
        #expect(engine.profileApplyFinished(reply(request), session: session))
        engine.sample(true, focus: .on)
        _ = engine.testRun(of: work)
        engine.suspend(applying: .test(30))
        #expect(engine.profileOverrideOwner == nil && pause.snapshot.desired.isEmpty)
        engine.applyOffProfile(.test(40))
        engine.sample(true)
        engine.applyOffProfile(.test(40))
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.applyOffProfile(.test(40))
        engine.sample(true)
        #expect(out.events == ["profile 1400"])
        engine.applyOffProfile(.test(50))
        #expect(out.events.last == "profile 3200")
        engine.rearmAwaitingProfileReport(session: session)
        engine.applyOffProfile(.test(60))
        engine.stopWaitingForProfile()
        #expect(!engine.stop())
        #expect(out.events == ["profile 1400", "profile 3200"])
    }

    @Test("A saved session or matching profile ID alone never grants ownership")
    func noSavedAdoption() throws {
        let saved = TriggerProfileSession(owner: work.id, applied: .test(20), restoreTo: .test(10), restores: true)
        let engine = make([work], saved: saved)
        let pause = try #require(engine.pause)
        var stored = false
        engine.onSessionChange = { _ in stored = true }
        let session = engine.beginHostSession(zen: false)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(true)
        engine.stopWaitingForProfile()
        engine.profileDidChange(to: .test(20))
        #expect(engine.awaitingProfileReport)
        engine.profileDidChange(to: .test(20), session: session)
        #expect(engine.profileOverrideOwner == nil)
        engine.sample(false)
        clock.advance(by: 100)
        #expect(!engine.stop())
        #expect(out.events.isEmpty && !stored)
    }
}
