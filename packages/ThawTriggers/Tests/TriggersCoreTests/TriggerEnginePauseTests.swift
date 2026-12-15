//
//  TriggerEnginePauseTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import TriggersCore

@MainActor
@Suite("Trigger engine with synchronized pause")
struct TriggerEnginePauseTests {
    let clock = ManualClock()
    let out = RecordedOutputs()
    let section = Trigger(condition: .vpn(.init()), actions: [.showHiddenSection])

    func make(_ rules: [Trigger], saved: TriggerProfileSession? = nil) -> TriggerEngine {
        let engine = TriggerEngine(outputs: out.outputs, clock: clock.triggerClock, savedSession: saved, requiresPauseSync: true)
        engine.setTriggers(rules)
        return engine
    }

    func start(_ rules: [Trigger]) throws -> (TriggerEngine, TriggerPause, UUID) {
        let engine = make(rules)
        let pause = try #require(engine.pause)
        let session = engine.beginHostSession(zen: false)
        engine.profileDidChange(to: .test(10), session: session)
        try #require(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        return (engine, pause, session)
    }

    @Test("Both causes must clear, then the latest sync and a new reading are required", arguments: [true, false])
    func overlap(zenFirst: Bool) throws {
        let engine = make([section])
        let pause = try #require(engine.pause)
        let session = engine.beginHostSession(zen: zenFirst)
        let first = pause.snapshot.id
        engine.sample(true, focus: .on)
        if !zenFirst { engine.setZen(true, session: session) }
        #expect(pause.focus && pause.zen)
        #expect(!engine.acknowledgeHolds(first, retained: [:]))
        if zenFirst {
            engine.setZen(false, session: session)
        } else {
            engine.sample(true, focus: .off)
        }
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(true, focus: zenFirst ? .on : .off)
        #expect(!engine.isActive(section.id))
        if zenFirst {
            engine.sample(true, focus: .off)
        } else {
            engine.setZen(false, session: session)
        }
        let stale = pause.generation
        engine.sample(true)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(true, generation: stale)
        engine.itemsDidChange()
        engine.setTriggers([section])
        #expect(!engine.isActive(section.id))
        #expect(out.events.isEmpty)
        engine.sample(true)
        #expect(engine.isActive(section.id))
        #expect(out.events.isEmpty)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        #expect(out.events == ["+section"])
    }

    @Test("Authorized unknown inhibits on cold start, latches across loss and respects revocation and opt-out")
    func focusLatch() throws {
        let engine = make([section])
        let pause = try #require(engine.pause)
        engine.sample(true, focus: .unknown)
        #expect(pause.focus)
        let session = engine.beginHostSession(zen: false)
        engine.sample(true, focus: .off)
        engine.sample(true, focus: .unknown)
        #expect(!pause.focus)
        engine.sample(true, focus: .on)
        engine.rearmAwaitingProfileReport(session: session)
        engine.sample(true, focus: .unknown)
        #expect(pause.focus)
        engine.sample(true, focus: .on, permission: .denied)
        #expect(!pause.focus)
        engine.sample(true, focus: .unknown)
        #expect(pause.focus)
        engine.sample(true, focus: .on, enabled: false)
        #expect(!pause.focus)
        #expect(out.events.isEmpty && engine.log.events.isEmpty)
    }

    @Test("An old timer cannot settle a fresh delay, and missed transitions are not replayed")
    func pending() throws {
        var rule = section
        rule.delaySeconds = 8
        let (engine, pause, session) = try start([rule])
        engine.sample(true)
        let oldStart = try #require(clock.nextAction)
        clock.advance(by: 7)
        engine.setZen(true, session: session)
        #expect(clock.pendingCount == 0)
        engine.sample(false)
        engine.sample(true)
        clock.advance(by: 100)
        engine.setZen(false, session: session)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(true)
        oldStart()
        clock.advance(by: 7)
        #expect(!engine.isActive(rule.id))
        clock.advance(by: 1)
        #expect(engine.isActive(rule.id))
        engine.sample(false)
        let oldStop = try #require(clock.nextAction)
        engine.sample(true, focus: .on)
        engine.sample(false, focus: .off)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(false)
        oldStop()
        engine.sample(nil)
        clock.advance(by: 100)
        #expect(engine.isActive(rule.id))
        #expect(out.events.isEmpty)
        #expect(engine.log.events.map(\.kind) == [.started])
    }

    @Test("Neither stale script results nor untagged source callbacks can act in a new generation")
    func staleReadings() throws {
        let script = ScriptCondition(path: "/test/script")
        let rule = Trigger(condition: .script(script), actions: [.showHiddenSection])
        let (engine, pause, session) = try start([rule])
        let stale = pause.generation
        var result = TriggerEnvironment()
        result.scripts[script.readingKey] = .yes
        engine.setZen(true, session: session)
        engine.setZen(false, session: session)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.update(result)
        engine.update(result, generation: stale, pauseDuringFocus: false)
        engine.sample(true)
        #expect(engine.environment.scripts.isEmpty)
        #expect(!engine.isActive(rule.id))
        engine.update(result, generation: pause.generation, pauseDuringFocus: false)
        #expect(engine.isActive(rule.id))
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        #expect(out.events == ["+section"])
    }

    @Test("Unknown Focus is neither a start nor an end when the setting is off")
    func focusRule() throws {
        let rule = Trigger(condition: .focus(.init()), actions: [.showHiddenSection])
        let (engine, pause, _) = try start([rule])
        engine.sample(nil, focus: .unknown, enabled: false)
        #expect(!engine.isActive(rule.id))
        engine.sample(nil, focus: .on, enabled: false)
        #expect(engine.isActive(rule.id))
        engine.sample(nil, focus: .unknown, permission: .denied, enabled: false)
        clock.advance(by: 100)
        #expect(engine.isActive(rule.id))
        #expect(pause.snapshot.desired.isEmpty && out.events.isEmpty)
    }

    @Test("A pause on one engine does not affect an ordinary engine using the same clock")
    func independent() throws {
        let paused = make([section])
        paused.beginHostSession(zen: true)
        let engine = TriggerEngine(outputs: out.outputs, clock: clock.triggerClock)
        engine.setTriggers([section])
        var reading = TriggerEnvironment()
        reading.isVPNConnected = true
        engine.update(reading)
        engine.stop()
        #expect(out.events == ["+section", "-section"])
    }
}

@MainActor
extension TriggerEngine {
    func sample(
        _ vpn: Bool?,
        focus: FocusReading = .off,
        permission: PermissionState = .granted,
        enabled: Bool = true,
        generation: UUID? = nil
    ) {
        var reading = TriggerEnvironment()
        reading.isVPNConnected = vpn
        reading.focus = focus
        reading.permissions[.focus] = permission
        update(reading, generation: generation ?? pause?.generation, pauseDuringFocus: enabled)
    }
}
