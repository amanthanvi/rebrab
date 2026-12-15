//
//  TriggerEnginePauseCapacityTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleKit
@testable import TriggersCore

extension TriggerEnginePauseTests {
    // Either key fits, even with the section and a few small items. Together they exceed the
    // canonical budget after escaping, though the two original strings fit comfortably.
    private var first: String { "a:" + String(repeating: "\n", count: 3_100) }
    private var last: String { "z:" + String(repeating: "\"", count: 3_100) }

    private func items(_ ids: [String], duration: RevealDuration = .untilClears) -> Trigger {
        Trigger(
            condition: .vpn(.init()),
            actions: [.showItems(ids.map { ItemTarget(id: $0, name: "Item") })],
            revealDuration: duration
        )
    }

    @Test("Only selected live IDs can be acknowledged and offered, including empty and whitespace titles")
    func boundedAppItems() throws {
        let rule = Trigger(condition: .vpn(.init()), actions: [.showApp(bundleID: "app", name: "App"), .showHiddenSection])
        let (engine, pause, _) = try start([rule])
        let titles = ["Helper App:", "Helper App:Status", "Helper App:Status ", "Helper App:\nNow Playing", "Helper App:e\u{301}"]
        out.items["app"] = [last, "hidden", first] + titles
        engine.itemsDidChange(generation: pause.generation)
        engine.sample(true)
        let snapshot = pause.snapshot
        let wire = try #require(snapshot.wire)
        #expect(try JSONEncoder().encode(wire).count <= TriggerHoldSnapshot.maximumBytes)
        #expect(wire.holds.map(\.key) == [.hiddenSection] + (titles + [first]).sorted().map(TriggerHoldDescriptor.Key.item))
        #expect(pause.omitted == [.item("hidden"), .item(last)])
        #expect(snapshot.desired.count == titles.count + 2)
        #expect(snapshot.desired[.section] == .indefinite)
        #expect(snapshot.desired[.item(first)] == .indefinite)
        #expect(snapshot.eligible == snapshot.desired)
        #expect(!engine.acknowledgeHolds(snapshot.id, retained: [.item(last): .indefinite]))
        #expect(!engine.acknowledgeHolds(snapshot.id, retained: [.item("hidden"): .indefinite]))
        #expect(out.events.isEmpty)
        #expect(engine.acknowledgeHolds(snapshot.id, retained: [:]))
        #expect(out.events == (titles + [first]).sorted().map { "+" + $0 } + ["+section"])
        #expect(out.events.contains { $0.utf8.elementsEqual("+Helper App:é".utf8) })
        engine.confirmHold(.item(last), snapshot: snapshot.id)
        #expect(engine.heldItems.isEmpty)
        out.items["app"]?.reverse()
        engine.itemsDidChange(generation: pause.generation)
        #expect(pause.snapshot.id == snapshot.id)
        #expect(out.events.count == titles.count + 2)
    }

    @Test("A full live registration takes priority over the section, and omitted-only changes leave the revision alone")
    func exactBudget() throws {
        let prefix = "app:"
        let base = try TriggerHoldSnapshot([TriggerHoldDescriptor(key: .item(prefix))])
        let available = try TriggerHoldSnapshot.maximumBytes - JSONEncoder().encode(base).count
        let full = prefix + String(repeating: "x", count: available)
        let incumbent = items([full])
        let oversized = items([full + "x"])
        let (engine, pause, _) = try start([incumbent])
        engine.sample(true)
        let initial = pause.snapshot
        let wire = try #require(initial.wire)
        #expect(try JSONEncoder().encode(wire).count == 12_288)
        #expect(engine.acknowledgeHolds(initial.id, retained: [:]))
        engine.confirmHold(.item(full), snapshot: initial.id)

        engine.setTriggers([section, oversized, incumbent])
        #expect(pause.snapshot.id == initial.id)
        #expect(pause.omitted == [.section, .item(full + "x")])
        #expect(out.events == ["+" + full])
        engine.setTriggers([section, oversized])
        #expect(pause.snapshot.desired == [.section: .indefinite])
        #expect(pause.omitted == [.item(full + "x")])
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        #expect(out.events == ["+" + full, "+section"])
    }

    enum ExpiryOrder: CaseIterable { case timerFirst, suspended, duringAcknowledgment }

    @Test("An expired registration loses priority even when an untimed rule replaces its timer", arguments: ExpiryOrder.allCases)
    func expiredPriority(order: ExpiryOrder) throws {
        let (engine, pause, _) = try start([items([last], duration: .forTime(seconds: 4))])
        engine.sample(true)
        let original = pause.snapshot
        try #require(engine.acknowledgeHolds(original.id, retained: [:]))
        engine.confirmHold(.item(last), snapshot: original.id)
        clock.advance(by: 3)
        engine.setTriggers([items([first, last])])
        let selected = pause.snapshot
        try #require(selected.desired[.item(last)] == .indefinite)
        #expect(pause.omitted == [.item(first)])

        switch order {
        case .duringAcknowledgment:
            clock.advanceAfterNextRead = 1
        case .suspended:
            clock.elapseWithoutRunning(by: 2)
        case .timerFirst:
            clock.advance(by: 1)
            #expect(pause.snapshot.id != selected.id)
        }
        #expect(!engine.acknowledgeHolds(selected.id, retained: [:]))
        let replacement = pause.snapshot
        #expect(replacement.id != selected.id)
        #expect(replacement.desired[.item(first)] == .indefinite)
        #expect(pause.omitted == [.item(last)])
        #expect(out.events.count == 1)
        try #require(engine.acknowledgeHolds(replacement.id, retained: [:]))
        engine.sample(true)
        #expect(out.events == ["+" + last, "+" + first])
    }

    @Test("Losing a priority registration in the acknowledgment cannot reshuffle unchanged candidates or repeat offers")
    func partialAcknowledgment() throws {
        let incumbent = items([last])
        let newcomers = items([first, "m:small"])
        let (engine, pause, _) = try start([incumbent, section])
        engine.sample(true)
        let original = pause.snapshot
        #expect(engine.acknowledgeHolds(original.id, retained: [:]))
        engine.confirmHold(.item(last), snapshot: original.id)
        engine.confirmHold(.section, snapshot: original.id)

        engine.setTriggers([newcomers, incumbent, section])
        let selected = pause.snapshot
        #expect(pause.omitted == [.item(first)])
        #expect(selected.desired[.item(last)] == .indefinite)
        #expect(engine.acknowledgeHolds(selected.id, retained: [.section: .indefinite]))
        engine.sample(true)
        #expect(pause.snapshot.id == selected.id)
        #expect(pause.omitted == [.item(first)])
        #expect(!engine.acknowledgeHolds(selected.id, retained: [:]))
        #expect(out.events == ["+" + last, "+section", "+m:small", "+" + last])

        engine.setTriggers([newcomers, section])
        let freed = pause.snapshot
        #expect(freed.id != selected.id)
        #expect(freed.desired[.item(first)] == .indefinite)
        #expect(pause.omitted.isEmpty)
        engine.confirmHold(.item(last), snapshot: selected.id)
        #expect(engine.heldItems.isEmpty)
        #expect(!engine.acknowledgeHolds(selected.id, retained: original.desired))
        #expect(!engine.acknowledgeHolds(freed.id, retained: original.desired))
        #expect(engine.acknowledgeHolds(freed.id, retained: [.section: .indefinite]))
        #expect(out.events.suffix(2) == ["+" + first, "+m:small"])
    }

    @Test("A pending offer has no priority and its late result cannot confirm the same key after readmission")
    func staleResultAfterOmission() throws {
        let waiting = items([last])
        let (engine, pause, _) = try start([waiting])
        engine.sample(true)
        let initial = pause.snapshot
        #expect(engine.acknowledgeHolds(initial.id, retained: [:]))
        engine.setTriggers([waiting, items([first])])
        let displaced = pause.snapshot
        #expect(pause.omitted == [.item(last)])
        engine.confirmHold(.item(last), snapshot: initial.id)
        #expect(engine.heldItems.isEmpty)
        #expect(!engine.acknowledgeHolds(displaced.id, retained: initial.desired))
        #expect(engine.acknowledgeHolds(displaced.id, retained: [:]))

        engine.setTriggers([waiting])
        let current = pause.snapshot
        #expect(current.id != initial.id && current.desired == initial.desired)
        #expect(!engine.acknowledgeHolds(initial.id, retained: [:]))
        #expect(engine.acknowledgeHolds(current.id, retained: [:]))
        engine.confirmHold(.item(last), snapshot: initial.id)
        engine.confirmHold(.item(first), snapshot: displaced.id)
        #expect(engine.heldItems.isEmpty)
        engine.confirmHold(.item(last), snapshot: current.id)
        #expect(engine.heldItems == [last])
        #expect(out.events == ["+" + last, "+" + first, "+" + last])
    }

    @Test("A mirror that cannot be encoded blocks acknowledgment and offers until a clean resync")
    func invalidMirror() throws {
        let rule = items(["app:item"])
        let (engine, pause, _) = try start([rule])
        engine.sample(true)
        let before = pause.snapshot
        #expect(engine.acknowledgeHolds(before.id, retained: [:]))
        // Normal acknowledgments reject invalid IDs. Inject a broken local mirror at replacement.
        engine.replaceRetained([.item("invalid"): .indefinite])
        engine.setTriggers([rule, section])
        let failed = pause.snapshot
        #expect(failed.wire == nil)
        #expect(failed.eligible.isEmpty && failed.desired.isEmpty)
        #expect(Set(pause.omitted) == [.item("app:item"), .section])
        #expect(!engine.acknowledgeHolds(failed.id, retained: [:]))
        engine.confirmHold(.item("app:item"), snapshot: before.id)
        #expect(!engine.heldItems.contains("app:item"))
        #expect(out.events == ["+app:item"])

        engine.beginHostSession(zen: false)
        #expect(engine.heldItems.isEmpty)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        #expect(pause.omitted.isEmpty && out.events.count == 1)
        engine.sample(true)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        #expect(out.events == ["+app:item", "+app:item", "+section"])
    }

    @Test("Expiry while suspended admits an omitted rule for only its original remaining time after a fresh sample")
    func expiryAndResync() throws {
        let short = items([first], duration: .forTime(seconds: 4))
        let waiting = items([last], duration: .forTime(seconds: 10))
        let (engine, pause, _) = try start([waiting, short])
        engine.sample(true)
        let initial = pause.snapshot
        #expect(pause.omitted == [.item(last)])
        #expect(engine.acknowledgeHolds(initial.id, retained: [:]))
        clock.advance(by: 2)
        engine.sample(true, focus: .on)
        let delayed = pause.snapshot
        clock.wallOffset = -86_400
        clock.elapseWithoutRunning(by: 3)
        #expect(!engine.acknowledgeHolds(delayed.id, retained: delayed.desired))
        let admitted = pause.snapshot
        #expect(pause.omitted.isEmpty)
        #expect(admitted.wire?.holds == [TriggerHoldDescriptor(key: .item(last), expiresAtNanoseconds: 10_000_000_000)])
        #expect(admitted.eligible.isEmpty)
        #expect(engine.acknowledgeHolds(admitted.id, retained: [:]))
        engine.sample(true)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        engine.sample(nil)
        #expect(pause.snapshot.desired.isEmpty)
        #expect(engine.acknowledgeHolds(pause.snapshot.id, retained: [:]))
        #expect(out.events == ["+" + first])

        engine.sample(true)
        let fresh = pause.snapshot
        #expect(fresh.eligible == [.item(last): .until(10_000_000_000)])
        #expect(engine.acknowledgeHolds(fresh.id, retained: [:]))
        engine.confirmHold(.item(first), snapshot: initial.id)
        #expect(engine.heldItems.isEmpty)
        #expect(out.events == ["+" + first, "+" + last])
        clock.advance(by: 5)
        engine.confirmHold(.item(last), snapshot: fresh.id)
        engine.sample(true)
        #expect(engine.heldItems.isEmpty && pause.snapshot.desired.isEmpty)
        #expect(pause.omitted.isEmpty)
        #expect(out.events.count == 2)
    }

    @Test("Selection preserves each fresh lifetime even when a retained owner outlasts the fresh condition")
    func sharedEligibility() throws {
        var original = items([last], duration: .forTime(seconds: 20))
        original.condition = .focus(.init())
        let fresh = items([first, last, "m:small"], duration: .forTime(seconds: 10))
        let (engine, pause, _) = try start([original])
        engine.sample(true, focus: .on, enabled: false)
        let retained = pause.snapshot
        #expect(engine.acknowledgeHolds(retained.id, retained: [:]))
        engine.confirmHold(.item(last), snapshot: retained.id)
        engine.setTriggers([fresh, original])
        engine.sample(true, enabled: false)
        clock.advance(by: 1)
        let mixed = pause.snapshot
        #expect(pause.omitted == [.item(first)])
        #expect(mixed.desired == [.item(last): .until(20_000_000_000), .item("m:small"): .until(10_000_000_000)])
        #expect(mixed.eligible == [.item(last): .until(10_000_000_000), .item("m:small"): .until(10_000_000_000)])
        #expect(engine.acknowledgeHolds(mixed.id, retained: retained.desired))
        #expect(out.events == ["+" + last, "+m:small"])
        clock.advance(by: 9)
        #expect(pause.snapshot.eligible.isEmpty && pause.omitted.isEmpty)
        #expect(pause.snapshot.desired == retained.desired)
        clock.advance(by: 10)
        #expect(pause.snapshot.desired.isEmpty)
    }
}
