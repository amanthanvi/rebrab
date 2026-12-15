//
//  TriggerEnginePauseHoldTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import TriggersCore

extension TriggerEnginePauseTests {
    private func timed(_ seconds: TimeInterval) -> Trigger {
        Trigger(
            condition: .vpn(.init()),
            actions: [.showHiddenSection, .showItems([ItemTarget(id: "app:A", name: "A")])],
            revealDuration: .forTime(seconds: seconds)
        )
    }

    @Test("A false condition cannot keep an unconfirmed renewal beyond each retained deadline")
    func unconfirmedRenewal() throws {
        var short = timed(10)
        short.actions = [.showHiddenSection]
        var longer = timed(20)
        longer.actions.removeFirst()
        var renewal = timed(30)
        renewal.condition = .focus(.init())
        renewal.revealDuration = .forever
        let (engine, pause, _) = try start([short, longer, renewal])
        engine.sample(true, enabled: false)
        let original = pause.snapshot
        #expect(engine.acknowledgeHolds(original.id, retained: [:]))
        engine.confirmHold(.section, snapshot: original.id)
        engine.confirmHold(.item("app:A"), snapshot: original.id)
        engine.sample(true, focus: .on, enabled: false)
        clock.advance(by: 1)
        let pending = pause.snapshot
        #expect(pending.desired == [.section: .indefinite, .item("app:A"): .indefinite])
        #expect(engine.acknowledgeHolds(pending.id, retained: original.desired))
        #expect(out.events == ["+app:A", "+section", "+app:A", "+section"])
        engine.sample(true, enabled: false)
        #expect(pause.snapshot.id != pending.id)
        #expect(pause.snapshot.eligible == original.desired)
        engine.confirmHold(.section, snapshot: pending.id)
        engine.confirmHold(.item("app:A"), snapshot: pending.id)
        #expect(pause.retained == original.desired)
        clock.advance(by: 1)
        engine.setTriggers([renewal])
        #expect(pause.snapshot.desired == original.desired)
        #expect(pause.snapshot.eligible.isEmpty)
        #expect(!engine.acknowledgeHolds(pause.snapshot.id, retained: pending.desired))
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: original.desired))
        clock.advance(by: 8)
        #expect(pause.snapshot.desired == [.item("app:A"): .until(20_000_000_000)])
        clock.advance(by: 10)
        #expect(pause.snapshot.desired.isEmpty)
        #expect(engine.status(of: renewal) == .notMet)
    }

    @Test("Focus resume distinguishes fresh eligibility from retention even when the lifetime stays the same", arguments: [true, false])
    func retainedEligibility(changeBeforeAck: Bool) throws {
        var rule = section
        rule.revealDuration = .forever
        let (engine, pause, _) = try start([rule])
        engine.sample(true)
        let original = pause.snapshot
        #expect(engine.acknowledgeHolds(original.id, retained: [:]))
        engine.confirmHold(.section, snapshot: original.id)
        engine.sample(true, focus: .on)
        #expect(pause.snapshot.eligible.isEmpty)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: original.desired))
        engine.sample(true)
        let clearing = pause.snapshot
        #expect(clearing.eligible.isEmpty)
        #expect(engine.acknowledgeHolds(clearing.id, retained: original.desired))
        engine.sample(true)
        let fresh = pause.snapshot
        #expect(fresh.id != clearing.id)
        #expect(fresh.desired == original.desired)
        #expect(fresh.eligible == original.desired)
        if !changeBeforeAck {
            #expect(engine.acknowledgeHolds(fresh.id, retained: original.desired))
            engine.sample(true)
            #expect(pause.snapshot.id == fresh.id)
        }
        engine.sample(false)
        let changed = pause.snapshot
        #expect(changed.id != fresh.id)
        #expect(changed.desired == original.desired)
        #expect(changed.eligible.isEmpty)
        #expect(!engine.acknowledgeHolds(fresh.id, retained: original.desired))
        #expect(engine.acknowledgeHolds(changed.id, retained: original.desired))
        #expect(out.events == ["+section"])
    }

    @Test("Focus keeps a confirmed hold only through its original continuous deadline")
    func expiresWhilePaused() throws {
        let rule = timed(10)
        let (engine, pause, _) = try start([rule])
        engine.sample(true)
        let initial = pause.snapshot
        #expect(initial.desired == [.item("app:A"): .until(10_000_000_000), .section: .until(10_000_000_000)])
        #expect(engine.acknowledgeHolds(initial.id, retained: [:]))
        #expect(out.events.sorted() == ["+app:A", "+section"])
        #expect(engine.heldItems.isEmpty && !engine.heldSection)
        engine.confirmHold(.item("app:A"), snapshot: initial.id)
        engine.confirmHold(.section, snapshot: initial.id)
        clock.advance(by: 3)
        engine.sample(true, focus: .on)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: initial.desired))
        #expect(engine.heldItems == ["app:A"] && engine.heldSection)
        clock.wallOffset = -86_400
        clock.advance(by: 6)
        #expect(pause.snapshot.desired == initial.desired)
        clock.advance(by: 1)
        #expect(pause.snapshot.desired.isEmpty)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        #expect(engine.heldItems.isEmpty && !engine.heldSection)
        engine.sample(false, focus: .on)
        engine.sample(true)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(true)
        engine.setTriggers([rule])
        var edited = rule
        edited.name = "Edited"
        engine.setTriggers([edited])
        clock.advance(by: 2)
        #expect(pause.snapshot.desired.isEmpty)
        #expect(out.events.count == 2)
        engine.sample(false)
        clock.advance(by: 1)
        engine.sample(true)
        clock.advance(by: 1)
        #expect(pause.snapshot.desired[.section] == .until(24_000_000_000))
    }

    @Test("Zen drops the mirror, and a fresh true reading can reissue only the remaining lifetime")
    func remainingLifetime() throws {
        let (engine, pause, session) = try start([timed(10)])
        engine.sample(true)
        let snapshot = pause.snapshot
        #expect(engine.acknowledgeHolds(snapshot.id, retained: [:]))
        clock.wallOffset = 86_400
        clock.advance(by: 3)
        engine.setZen(true, session: session)
        engine.confirmHold(.section, snapshot: snapshot.id)
        #expect(!engine.heldSection)
        #expect(!engine.acknowledgeHolds(pause.snapshot.id, retained: snapshot.desired))
        engine.setZen(false, session: session)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(nil)
        #expect(pause.snapshot.desired.isEmpty)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        #expect(out.events.count == 2)
        engine.sample(true)
        #expect(pause.snapshot.desired == snapshot.desired)
        let resumed = pause.snapshot.id
        #expect(engine.acknowledgeHolds(resumed, retained: [:]))
        engine.sample(true)
        #expect(!engine.acknowledgeHolds(resumed, retained: [:]))
        #expect(out.events.count == 4)
        clock.advance(by: 7)
        #expect(pause.snapshot.desired.isEmpty)
    }

    @Test("After suspension an overdue timer is pruned before accepting a delayed acknowledgment")
    func stalledModule() throws {
        let (engine, pause, session) = try start([timed(5)])
        engine.sample(true)
        engine.setZen(true, session: session)
        engine.setZen(false, session: session)
        let delayed = pause.snapshot.id
        clock.elapseWithoutRunning(by: 7)
        #expect(!engine.acknowledgeHolds(delayed, retained: [:]))
        #expect(pause.snapshot.desired.isEmpty)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(true)
        clock.advance(by: 10)
        #expect(pause.snapshot.desired.isEmpty && out.events.isEmpty)
        #expect(engine.log.events.map(\.kind) == [.holdEnded, .started])
    }

    @Test("Shared item and section deadlines shrink on retirement, and an edit cannot renew a paused hold")
    func overlappingDeadlines() throws {
        var short = timed(5)
        let long = timed(20)
        var forever = timed(30)
        forever.revealDuration = .forever
        let (engine, pause, _) = try start([short, long, forever])
        engine.sample(true)
        let old = pause.snapshot
        #expect(old.desired == [.item("app:A"): .indefinite, .section: .indefinite])
        engine.sample(true, focus: .on)
        engine.setTriggers([short, long])
        #expect(pause.snapshot.desired == [.item("app:A"): .until(20_000_000_000), .section: .until(20_000_000_000)])
        let during = pause.snapshot
        engine.setTriggers([short])
        #expect(pause.snapshot.desired[.section] == .until(5_000_000_000))
        #expect(!engine.acknowledgeHolds(during.id, retained: during.desired))
        short.revealDuration = .forTime(seconds: 100)
        engine.setTriggers([short])
        #expect(pause.snapshot.desired.isEmpty)
        engine.sample(true)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(true)
        clock.advance(by: 30)
        #expect(pause.snapshot.desired.isEmpty && out.events.isEmpty)
    }

    @Test("A post-condition presentation survives Focus only while retained",
          arguments: [RevealDuration.forever, .forTime(seconds: 30)], [false, true])
    func postCondition(_ duration: RevealDuration, unknownOnReturn: Bool) throws {
        var rule = section
        rule.revealDuration = duration
        let (engine, pause, session) = try start([rule])
        engine.sample(true)
        let original = pause.snapshot
        #expect(engine.acknowledgeHolds(original.id, retained: [:]))
        engine.confirmHold(.section, snapshot: original.id)
        engine.sample(false)
        clock.advance(by: 2)
        #expect(!engine.isActive(rule.id))
        engine.sample(false, focus: .on)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: original.desired))
        engine.sample(false)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: original.desired))
        engine.sample(false)
        #expect(pause.snapshot.desired == original.desired)
        #expect(pause.snapshot.eligible.isEmpty)
        engine.setZen(true, session: session)
        engine.setZen(false, session: session)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(unknownOnReturn ? nil : false)
        #expect(pause.snapshot.desired.isEmpty)
        #expect(engine.status(of: rule) == (unknownOnReturn ? .unknown : .notMet))
        #expect(out.events == ["+section"])
    }

    @Test("An edit invalidates the old acknowledgment even when another owner wants the same keys")
    func sharedRetirement() throws {
        let first = timed(20)
        let second = timed(20)
        let (engine, pause, _) = try start([first, second])
        engine.sample(true)
        let old = pause.snapshot
        engine.setTriggers([second])
        #expect(old.desired == pause.snapshot.desired)
        #expect(!engine.acknowledgeHolds(old.id, retained: [:]))
        #expect(out.events.isEmpty)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        #expect(out.events.sorted() == ["+app:A", "+section"])
    }

    @Test("A retained subset cannot add, extend or revive a key, and a shorter lifetime needs renewal")
    func invalidRetention() throws {
        let (engine, pause, _) = try start([timed(5)])
        engine.sample(true)
        let snapshot = pause.snapshot
        #expect(!engine.acknowledgeHolds(snapshot.id, retained: [.item("app:X"): .until(10)]))
        #expect(!engine.acknowledgeHolds(snapshot.id, retained: [.section: .indefinite]))
        #expect(!engine.acknowledgeHolds(snapshot.id, retained: [.section: .until(0)]))
        #expect(out.events.isEmpty)
        #expect(engine.acknowledgeHolds(snapshot.id, retained: [.section: .until(1_000_000_000)]))
        #expect(out.events == ["+app:A", "+section"])
        clock.elapseWithoutRunning(by: 6)
        engine.confirmHold(.item("app:A"), snapshot: snapshot.id)
        #expect(engine.heldItems.isEmpty && pause.snapshot.desired.isEmpty)
    }

    @Test("Only a current item list can add, and an older result cannot overwrite a newer retained subset")
    func appItems() throws {
        let rule = Trigger(condition: .vpn(.init()), actions: [.showApp(bundleID: "app", name: "App"), .showHiddenSection])
        let (engine, pause, _) = try start([rule])
        let old = pause.generation
        out.items["app"] = ["app:A"]
        engine.itemsDidChange(generation: old)
        engine.sample(true)
        let initial = pause.snapshot
        #expect(engine.acknowledgeHolds(initial.id, retained: [:]))
        engine.sample(true, focus: .on)
        out.items["app"] = ["app:B"]
        engine.itemsDidChange(generation: pause.generation)
        #expect(pause.snapshot.desired == initial.desired)
        engine.sample(true)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [.section: .indefinite]))
        engine.sample(true)
        #expect(pause.snapshot.desired == [.section: .indefinite])
        engine.itemsDidChange(generation: pause.generation)
        engine.confirmHold(.item("app:A"), snapshot: initial.id)
        #expect(engine.heldItems.isEmpty && engine.heldSection)
        #expect(out.events.count == 2)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [.section: .indefinite]))
        #expect(out.events.last == "+app:B" && out.events.count == 3)
        out.items["app"] = ["app:C"]
        engine.itemsDidChange(generation: old)
        #expect(pause.snapshot.desired[.item("app:C")] == nil)
        engine.itemsDidChange(generation: pause.generation)
        #expect(pause.snapshot.desired[.item("app:C")] == .indefinite)
    }
}
