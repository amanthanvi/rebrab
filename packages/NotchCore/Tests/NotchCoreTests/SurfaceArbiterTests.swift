//
//  SurfaceArbiterTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCore
import Testing

@Suite("Surface arbiter")
struct SurfaceArbiterTests {
    private static let notch = SurfaceSlots.notch(id: "notch", leadingEarAvailable: false)

    // MARK: Ported from the legacy AttentionCore tests

    @Test("Quiet the notch permits only critical activities")
    func quietPermitsOnlyCritical() {
        let surface = SurfaceSlots(id: "notch", kind: .notchIsland, capacities: [.center: 1])
        let passive = Fixture.activity("passive", priority: 20, interruption: .passive, lanes: [.center])
        let critical = Fixture.activity("critical", priority: 10, interruption: .critical, lanes: [.center])

        let result = SurfaceArbiter.arbitrate([passive, critical], on: [surface], inputs: Fixture.inputs(isQuiet: true))

        #expect(result.placements.map(\.activity) == [critical.id])
        #expect(result.unplaced == [passive.id: .quieted])
    }

    @Test("An exclusive activity blocks lower-priority work on the same surface")
    func exclusiveBlocksLowerPriority() {
        let surface = SurfaceSlots(id: "notch", kind: .notchIsland, capacities: [.center: 2])
        let exclusive = Fixture.activity("exclusive", priority: 20, lanes: [.center], coexistence: .exclusiveSurface)
        let regular = Fixture.activity("regular", priority: 10, lanes: [.center])

        let result = SurfaceArbiter.arbitrate([regular, exclusive], on: [surface], inputs: Fixture.inputs())

        #expect(result.placements.map(\.activity) == [exclusive.id])
        #expect(result.unplaced == [regular.id: .excluded])
    }

    // MARK: Quiet

    @Test("Quiet off places every interruption level", arguments: InterruptionLevel.allCases)
    func quietOffPlacesEveryLevel(level: InterruptionLevel) {
        let item = Fixture.activity("m", interruption: level)
        let result = SurfaceArbiter.arbitrate([item], on: [Self.notch], inputs: Fixture.inputs())
        #expect(result.placements == [Placement(activity: item.id, surface: "notch", lane: .trailing)])
        #expect(result.unplaced.isEmpty)
    }

    @Test("A quieted activity leaves its lane free for a critical one ranked after it")
    func quietedActivityTakesNoCapacity() {
        let active = Fixture.activity("a", priority: 50, interruption: .active)
        let critical = Fixture.activity("b", priority: 1, interruption: .critical)
        let result = SurfaceArbiter.arbitrate([active, critical], on: [Self.notch], inputs: Fixture.inputs(isQuiet: true))
        #expect(result.activities(in: .trailing, on: "notch") == [critical.id])
        #expect(result.unplaced == [active.id: .quieted])
    }

    // MARK: Ranking

    @Test("The user's module order beats priority, and unlisted modules rank last")
    func moduleOrderFirst() {
        let listedLow = Fixture.activity("calendar", priority: 0)
        let listedHigh = Fixture.activity("music", priority: 100)
        let unlisted = Fixture.activity("weather", priority: 1000)
        let ranked = SurfaceArbiter.rank(
            [unlisted, listedHigh, listedLow],
            inputs: Fixture.inputs(moduleOrder: ["calendar", "music"])
        )
        #expect(ranked.map(\.id) == [listedLow.id, listedHigh.id, unlisted.id])
    }

    @Test("A module listed twice keeps its first position")
    func duplicateModuleOrderKeepsFirst() {
        let first = Fixture.activity("a")
        let second = Fixture.activity("b")
        let ranked = SurfaceArbiter.rank([first, second], inputs: Fixture.inputs(moduleOrder: ["b", "a", "b"]))
        #expect(ranked.map(\.id) == [second.id, first.id])
    }

    @Test("Within a module, higher priority ranks first")
    func priorityOrder() {
        let low = Fixture.activity("m", "low", priority: 1, interruption: .critical, createdAt: Fixture.now.addingTimeInterval(-60))
        let high = Fixture.activity("m", "high", priority: 2, interruption: .passive)
        let ranked = SurfaceArbiter.rank([low, high], inputs: Fixture.inputs())
        #expect(ranked.map(\.id) == [high.id, low.id])
    }

    @Test("At equal priority, the higher interruption level ranks first")
    func interruptionOrder() {
        let passive = Fixture.activity("m", "a", interruption: .passive, createdAt: Fixture.now.addingTimeInterval(-60))
        let active = Fixture.activity("m", "b", interruption: .active, createdAt: Fixture.now.addingTimeInterval(-30))
        let critical = Fixture.activity("m", "c", interruption: .critical)
        let ranked = SurfaceArbiter.rank([passive, active, critical], inputs: Fixture.inputs())
        #expect(ranked.map(\.id) == [critical.id, active.id, passive.id])
    }

    @Test("At equal priority and interruption, the older activity ranks first")
    func ageOrder() {
        let newer = Fixture.activity("m", "a", createdAt: Fixture.now)
        let older = Fixture.activity("m", "z", createdAt: Fixture.now.addingTimeInterval(-1))
        let ranked = SurfaceArbiter.rank([newer, older], inputs: Fixture.inputs())
        #expect(ranked.map(\.id) == [older.id, newer.id])
    }

    @Test("Ties fall to the activity ID: module, then key")
    func idOrder() {
        let byKeyB = Fixture.activity("aa", "b")
        let byKeyA = Fixture.activity("aa", "a")
        let otherModule = Fixture.activity("ab", "a")
        let ranked = SurfaceArbiter.rank([otherModule, byKeyB, byKeyA], inputs: Fixture.inputs())
        #expect(ranked.map(\.id) == [byKeyA.id, byKeyB.id, otherModule.id])
    }

    @Test("The full ranking chain applies each rule in order")
    func fullRankingChain() {
        let expected = [
            Fixture.activity("music", "p5", priority: 5),
            Fixture.activity("music", "p1crit", priority: 1, interruption: .critical),
            Fixture.activity("music", "p1old", priority: 1, createdAt: Fixture.now.addingTimeInterval(-10)),
            Fixture.activity("music", "p1new", priority: 1),
            Fixture.activity("music", "p1newB", priority: 1),
            Fixture.activity("calendar", "x", priority: 100),
            Fixture.activity("zz", "u", priority: 1000),
            Fixture.activity("aa", "u", priority: 0),
            Fixture.activity("ab", "u", priority: 0),
        ]
        let inputs = Fixture.inputs(moduleOrder: ["music", "calendar"])
        var generator = SplitMix64(seed: 7)
        for _ in 0 ..< 20 {
            let ranked = SurfaceArbiter.rank(expected.shuffled(using: &generator), inputs: inputs)
            #expect(ranked.map(\.id) == expected.map(\.id))
        }
    }

    @Test("The answer doesn't depend on the order activities or surfaces arrive in")
    func orderIndependence() {
        let activities = [
            Fixture.activity("music", "track", priority: 3, lanes: [.leading, .trailing]),
            Fixture.activity("music", "volume", priority: 3, interruption: .critical, lanes: [.overlay]),
            Fixture.activity("calendar", "next", priority: 2, lanes: [.trailing, .center]),
            Fixture.activity("calendar", "banner", priority: 9, lanes: [.overlay], coexistence: .exclusiveLane),
            Fixture.activity("timer", "run", priority: 3, lanes: [.center], coexistence: .exclusiveSurface),
            Fixture.activity("timer", "old", lanes: [], createdAt: Fixture.now.addingTimeInterval(-100)),
            Fixture.activity("weather", "rain", priority: 3, lanes: [.trailing]),
            Fixture.activity("weather", "gone", expiresAt: Fixture.now),
            Fixture.activity("agents", "done", interruption: .passive, lanes: [.leading]),
            Fixture.activity("agents", "ask", priority: 3, interruption: .critical, lanes: [.center, .overlay]),
        ]
        let surfaces = [
            SurfaceSlots.notch(id: "notch-b", leadingEarAvailable: true),
            SurfaceSlots.capsule(id: "capsule"),
            SurfaceSlots.notch(id: "notch-a", leadingEarAvailable: false),
        ]
        for isQuiet in [false, true] {
            let inputs = Fixture.inputs(isQuiet: isQuiet, moduleOrder: ["calendar", "music"])
            let baseline = SurfaceArbiter.arbitrate(activities, on: surfaces, inputs: inputs)
            #expect(baseline.placements.count + baseline.unplaced.count == activities.count)
            var generator = SplitMix64(seed: isQuiet ? 99 : 42)
            for _ in 0 ..< 50 {
                let result = SurfaceArbiter.arbitrate(
                    activities.shuffled(using: &generator),
                    on: surfaces.shuffled(using: &generator),
                    inputs: inputs
                )
                #expect(result == baseline)
            }
        }
    }

    // MARK: Expiry

    @Test("An expiry exactly at now counts as expired")
    func expiryAtNow() {
        let atNow = Fixture.activity("m", "now", expiresAt: Fixture.now)
        let past = Fixture.activity("m", "past", expiresAt: Fixture.now.addingTimeInterval(-1))
        let later = Fixture.activity("m", "later", expiresAt: Fixture.now.addingTimeInterval(0.001))
        let surface = SurfaceSlots(id: "s", kind: .notchIsland, capacities: [.trailing: 3])
        let result = SurfaceArbiter.arbitrate([atNow, past, later], on: [surface], inputs: Fixture.inputs())
        #expect(result.placements.map(\.activity) == [later.id])
        #expect(result.unplaced == [atNow.id: .expired, past.id: .expired])
    }

    @Test("Expired is reported before quieted, and takes no capacity")
    func expiredBeforeQuieted() {
        let expired = Fixture.activity("m", "x", priority: 9, interruption: .critical, expiresAt: Fixture.now)
        let quiet = Fixture.activity("m", "y", priority: 5, interruption: .passive, expiresAt: Fixture.now)
        let live = Fixture.activity("m", "z", priority: 1, interruption: .critical)
        let result = SurfaceArbiter.arbitrate([expired, quiet, live], on: [Self.notch], inputs: Fixture.inputs(isQuiet: true))
        #expect(result.placements.map(\.activity) == [live.id])
        #expect(result.unplaced == [expired.id: .expired, quiet.id: .expired])
    }
}
