//
//  TriggerImageTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleKit
import ThawModuleTestSupport
@testable import TriggersCore

struct TriggerImageTests {
    let target = ItemTarget(id: "org.example:one", name: "One")
    let first = Data(repeating: 1, count: 32)
    let second = Data(repeating: 2, count: 32)

    @Test("Only a change in the same item gives a pulse, with no stale reading on reacquisition")
    func prior() throws {
        var env = TriggerEnvironment()
        let condition = Condition.itemImage(.init(item: target))
        #expect(condition.evaluate(in: env) == .unknown)
        env.readImage(first, for: target.id)
        #expect(condition.evaluate(in: env) == .no)
        env.readImage(second, for: target.id)
        #expect(condition.evaluate(in: env) == .yes)
        env.now.addTimeInterval(11)
        env.readImage(second, for: target.id)
        #expect(condition.evaluate(in: env) == .no)
        env.readImage(nil, for: target.id)
        #expect(condition.evaluate(in: env) == .unknown)
        env.readImage(first, for: target.id)
        #expect(condition.evaluate(in: env) == .no)
        let trigger = Trigger(condition: condition, actions: [.showHiddenSection])
        #expect(TriggerDraft(trigger).trigger == trigger)
        #expect(try JSONDecoder().decode(Trigger.self, from: JSONEncoder().encode(trigger)) == trigger)
    }

    @Test("A reference is explicit, strictly sized and matches the requested item only")
    func reference() {
        var env = TriggerEnvironment()
        let matches = Condition.itemImage(.init(item: target, mode: .matches, reference: first))
        let differs = Condition.itemImage(.init(item: target, mode: .differs, reference: first))
        #expect(!Condition.itemImage(.init()).isValid)
        #expect(!Condition.itemImage(.init(item: target, mode: .matches, reference: Data())).isValid)
        #expect(!Condition.itemImage(.init(item: target, mode: .differs)).isValid)
        #expect(matches.isValid && differs.isValid)
        env.readImage(first, for: "org.example:two")
        #expect(matches.evaluate(in: env) == .unknown)
        env.readImage(first, for: target.id)
        #expect(matches.evaluate(in: env) == .yes)
        #expect(differs.evaluate(in: env) == .no)
        env.readImage(second, for: target.id)
        #expect(matches.evaluate(in: env) == .no)
        #expect(differs.evaluate(in: env) == .yes)
    }
}

extension TriggersPauseIntegrationTests {
    @Test("A fresh identical sample cannot extend an existing pulse and stale timer callbacks cannot clear the sample")
    func imagePulse() throws {
        let item = ItemTarget(id: "test:x", name: "One")
        let rule = Trigger(condition: .itemImage(.init(item: item)), actions: [.showHiddenSection])
        try withImageRule(rule) { running, sample in
            sample(1)
            let stale = try #require(clock.nextAction)
            sample(2)
            clock.advance(by: 5)
            #expect(running.statuses[rule.id] == .active)
            sample(2)
            stale()
            #expect(running.liveRun(rule).overall == .yes)
            clock.advance(by: 5)
            #expect(running.liveRun(rule).overall == .no)
            clock.advance(by: 1)
            #expect(running.statuses[rule.id] == .notMet)
            #expect(running.environment.itemImages[item.id] != nil)
            clock.advance(by: 9)
            #expect(running.environment.itemImages.isEmpty)
        }
    }

    @Test("A delayed settle checks the pulse itself before any source or expiry callback")
    func imageSettle() {
        let item = ItemTarget(id: "test:x", name: "One")
        let rule = Trigger(condition: .all([.itemImage(.init(item: item))]), actions: [.showHiddenSection], delaySeconds: 10)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        var reading = TriggerEnvironment(now: date)
        reading.readImage(Data(repeating: 1, count: 32), for: item.id)
        reading.readImage(Data(repeating: 2, count: 32), for: item.id)
        let engine = TriggerEngine(outputs: out.outputs, clock: clock.triggerClock, environment: reading)
        engine.setTriggers([rule])
        #expect(engine.status(of: rule) == .starting)
        clock.advance(by: 5)
        reading.now.addTimeInterval(5)
        reading.readImage(Data(repeating: 2, count: 32), for: item.id)
        engine.update(reading)
        clock.wallOffset = -86_400
        clock.advance(by: 5)
        #expect(engine.status(of: rule) == .notMet)
        #expect(engine.environment.now == reading.now)
        #expect(out.events.isEmpty)
    }

    @Test("A 10-second delay cannot start a reveal or profile switch when the icon pulse ends", arguments: [true, false])
    func imageDeadline(editWatch: Bool) throws {
        let item = ItemTarget(id: "test:x", name: "One")
        let rule = Trigger(
            condition: .itemImage(.init(item: item)),
            actions: [.showHiddenSection, .switchProfile(profileID: .test(3), name: "Work", restorePrevious: true)],
            delaySeconds: 10
        )
        try withImageRule(rule) { running, sample in
            sample(1)
            sample(2)
            #expect(running.statuses[rule.id] == .starting)
            clock.advance(by: 5)
            sample(2)
            #expect(running.liveRun(rule).overall == .yes)
            if editWatch {
                running.previewImage(.init(id: "test:y", name: "Two"))
                #expect(running.controls.watch.count == 2)
                running.previewSources(for: nil)
                #expect(running.controls.watch == [item.id])
            }
            clock.advance(by: 5)
            #expect(running.statuses[rule.id] == .notMet)
            #expect(running.liveRun(rule).overall == .no)
            #expect(running.engine?.pause?.snapshot.desired.isEmpty == true)
            #expect(out.events.isEmpty)
            clock.advance(by: 10)
            #expect(running.environment.itemImages.isEmpty)
            #expect(running.liveRun(rule).overall == .unknown)
        }
    }

    @Test("An icon sample expires before a delayed match can start, even if its watch changes")
    func referenceExpiry() throws {
        let item = ItemTarget(id: "test:x", name: "One")
        let rule = Trigger(
            condition: .itemImage(.init(item: item, mode: .matches, reference: Data(repeating: 1, count: 32))),
            actions: [.showHiddenSection], delaySeconds: 15
        )
        try withImageRule(rule) { running, sample in
            sample(1)
            clock.advance(by: 4)
            running.previewImage(.init(id: "test:y", name: "Two"))
            #expect(running.imageReference(for: item.id) != nil)
            clock.elapseWithoutRunning(by: 11)
            #expect(running.imageReference(for: item.id) == nil)
            #expect(running.liveRun(rule).overall == .unknown)
            clock.advance(by: 0)
            #expect(running.statuses[rule.id] == .unknown)
            #expect(running.environment.itemImages.isEmpty)
            #expect(running.engine?.pause?.snapshot.desired.isEmpty == true)
        }
    }

    private func withImageRule(_ rule: Trigger, test: (TriggersManager, (UInt8) -> Void) throws -> Void) throws {
        let suite = ScratchSuites.name("TriggerImageDeadline")
        let store = try #require(UserDefaults(suiteName: suite))
        defer { ScratchSuites.remove(suite) }
        try TriggerStore(store: store).save([rule])
        // The calendar source and the engine's elapsed time are independently injectable.
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let running = TriggersManager(store: store, now: { date })
        let open = try wire(on: connection)
        var firstReply: Data?
        running.start(sources: sources, outputs: out.outputs, clock: clock.triggerClock, synchronize: { wire, first, second in
            guard let pending = wire.decodeSync(from: first, after: 0), let pair = pending.complete(with: second),
                  let empty = try? TriggerHoldSnapshot([]), firstReply == nil else { return }
            firstReply = wire.encodeSyncAck(sequence: 5, revision: pending.revision, desired: pair.desired, retained: empty)
        })
        defer { running.stop() }
        running.receivePause(open, zen: false)
        running.activeProfileCleared()
        running.receiveAck(try #require(firstReply), after: 0)
        try test(running) { value in
            let command = TriggerControlCommand.samples(token: running.controls.token, fingerprints: [Data(repeating: value, count: 32)])
            running.receiveControl(command, on: open, issued: date)
        }
    }
}

extension TriggerImageTests {
    @Test("An old width rule includes its threshold, while the precise comparisons exclude it")
    func width() throws {
        let stored = Data(#"{"minimumWidth":1728}"#.utf8)
        let legacy = try JSONDecoder().decode(ScreenWidthCondition.self, from: stored)
        #expect(legacy.comparison == .atLeast)
        let wide = Condition.screenWidth(.init(minimumWidth: 1728, comparison: .wider))
        let narrow = Condition.screenWidth(.init(minimumWidth: 1728, comparison: .narrower))
        var env = TriggerEnvironment()
        env.activeScreenWidth = 1728
        #expect(Condition.screenWidth(legacy).evaluate(in: env) == .yes)
        #expect(wide.evaluate(in: env) == .no && narrow.evaluate(in: env) == .no)
        env.activeScreenWidth = 1729
        #expect(wide.evaluate(in: env) == .yes)
        env.activeScreenWidth = 1727
        #expect(narrow.evaluate(in: env) == .yes)
        env.activeScreenWidth = .nan
        #expect(narrow.evaluate(in: env) == .unknown)
        #expect(Condition.screenWidth(.init(minimumWidth: 6016)).isValid)
        #expect(try JSONDecoder().decode(Condition.self, from: JSONEncoder().encode(wide)) == wide)
    }
}
