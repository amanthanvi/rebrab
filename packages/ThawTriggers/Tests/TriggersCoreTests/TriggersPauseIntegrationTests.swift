//
//  TriggersPauseIntegrationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleKit
import ThawModuleTestSupport
@testable import TriggersCore

@MainActor
@Suite("Triggers manager on the verified pause channel")
struct TriggersPauseIntegrationTests {
    let clock = ManualClock()
    let sources = FakeSources()
    let out = RecordedOutputs()
    let connection = UUID()
    let incarnation = UUID()
    let host = HostIncarnation(pid: 42, startTime: 19, pidVersion: 3)

    func wire(on connection: UUID) throws -> TriggerPauseWire {
        try #require(TriggerPauseWire(role: .triggers, incarnation: incarnation, host: host, connectionID: connection, epoch: UUID()))
    }

    @Test("No script sampling before acknowledgment, during Zen, or across an EOF")
    func pauseAndResume() throws {
        let suite = ScratchSuites.name("TriggersPauseIntegrationTests")
        let store = try #require(UserDefaults(suiteName: suite))
        defer { ScratchSuites.remove(suite) }
        let script = ScriptCondition(path: "/test/script")
        let rule = Trigger(condition: .script(script), actions: [.showHiddenSection])
        try TriggerStore(store: store).save([rule])
        let running = TriggersManager(store: store)
        var replies: [Data] = []
        running.start(sources: sources, outputs: out.outputs, clock: clock.triggerClock, synchronize: { wire, first, second in
            guard let pending = wire.decodeSync(from: first, after: 0), let pair = pending.complete(with: second),
                  let empty = try? TriggerHoldSnapshot([]),
                  let reply = wire.encodeSyncAck(sequence: 5, revision: pending.revision, desired: pair.desired, retained: empty)
            else {
                Issue.record("Invalid snapshot")
                return
            }
            replies.append(reply)
        })
        defer { running.stop() }
        #expect(sources.configured.isEmpty)
        let open = try wire(on: connection)
        running.receivePause(open, zen: false)
        running.activeProfileCleared()
        #expect(sources.configured.isEmpty)
        let first = try #require(replies.last)
        running.receiveAck(first, after: 0)
        #expect(sources.configured.last?.scripts == [script])
        let stale = try #require(sources.report)
        sources.change { $0.scripts[script.readingKey] = .yes }
        let staleAck = try #require(replies.last)
        #expect(staleAck != first)
        running.receivePause(try wire(on: connection), zen: true)
        #expect(sources.configured.last == SourceNeeds())
        #expect(running.isPausedForZen)
        running.receiveAck(staleAck, after: 0)
        #expect(out.events.isEmpty)
        running.receivePause(try wire(on: connection), zen: false)
        running.receiveAck(try #require(replies.last), after: 0)
        stale { $0.scripts[script.readingKey] = .yes }
        #expect(running.environment.scripts.isEmpty)
        #expect(sources.configured.last?.scripts == [script])
        sources.change { $0.scripts[script.readingKey] = .yes }
        running.receiveAck(try #require(replies.last), after: 0)
        #expect(out.events == ["+section"])
        running.rearmAwaitingProfileReport()
        #expect(sources.configured.last == SourceNeeds())
        #expect(running.actionURL(ThawCommands.holdHiddenSection()) == nil)
        running.receivePause(try wire(on: UUID()), zen: false)
        running.receiveAck(staleAck, after: 0)
        #expect(sources.configured.last == SourceNeeds())
        running.receiveAck(try #require(replies.last), after: 0)
        #expect(sources.configured.last?.scripts == [script])
        #expect(running.environment.scripts.isEmpty)
    }
}
