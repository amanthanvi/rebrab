//
//  ActivityStoreTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCore
import Testing

@Suite("Activity store")
struct ActivityStoreTests {
    private static let notch = SurfaceSlots.notch(id: "notch", leadingEarAvailable: false)
    private static let notchWithEar = SurfaceSlots.notch(id: "notch", leadingEarAvailable: true)

    private func store(_ surfaces: [SurfaceSlots] = [Self.notch]) -> ActivityStore {
        ActivityStore(surfaces: surfaces)
    }

    @Test("A new store holds nothing and places nothing")
    func emptyStore() {
        let store = store()
        #expect(store.activities.isEmpty)
        #expect(store.suspendedModules.isEmpty)
        #expect(store.arbitration == .empty)
        #expect(store.surfaces == [Self.notch])
        #expect(store.nextExpiry == nil)
        #expect(!store.hasCompactActivity)
        #expect(!store.hasBanner)
    }

    @Test("Upsert adds an activity and places it")
    func upsertAdds() {
        var store = store()
        let item = Fixture.activity("music")
        store.upsert(item, inputs: Fixture.inputs())
        #expect(store.activities == [item.id: item])
        #expect(store.arbitration.placements == [Placement(activity: item.id, surface: "notch", lane: .trailing)])
    }

    @Test("Upsert with the same ID replaces the activity and reruns the arbiter")
    func upsertReplaces() {
        var store = store()
        store.upsert(Fixture.activity("music", lanes: [.trailing]), inputs: Fixture.inputs())
        let moved = Fixture.activity("music", priority: 4, lanes: [.overlay])
        store.upsert(moved, inputs: Fixture.inputs())
        #expect(store.activities.count == 1)
        #expect(store.activities[moved.id] == moved)
        #expect(store.arbitration.placements == [Placement(activity: moved.id, surface: "notch", lane: .overlay)])
        #expect(store.hasBanner)
        #expect(!store.hasCompactActivity)
    }

    @Test("Ending an activity frees its lane for the next one")
    func endFreesLane() {
        var store = store()
        let first = Fixture.activity("m", "1", priority: 2)
        let second = Fixture.activity("m", "2", priority: 1)
        store.upsert(first, inputs: Fixture.inputs())
        store.upsert(second, inputs: Fixture.inputs())
        #expect(store.arbitration.unplaced == [second.id: .laneFull])

        store.end(first.id, inputs: Fixture.inputs())
        #expect(store.activities.keys.sorted() == [second.id])
        #expect(store.arbitration.placements.map(\.activity) == [second.id])
        #expect(store.arbitration.unplaced.isEmpty)
    }

    @Test("Ending an activity that isn't live changes nothing")
    func endAbsentIsNoOp() {
        var store = store()
        let item = Fixture.activity("m")
        store.upsert(item, inputs: Fixture.inputs())
        let before = store
        // Quiet inputs would unplace the activity if the store reran the arbiter.
        store.end(Fixture.id("m", "missing"), inputs: Fixture.inputs(isQuiet: true))
        #expect(store.activities == before.activities)
        #expect(store.arbitration == before.arbitration)
    }

    @Test("endAll(of:) ends only that module's activities and forgets its suspension")
    func endAllOfModule() {
        var store = store([Self.notchWithEar])
        let music = Fixture.activity("music", "a", priority: 5, lanes: [.trailing])
        let musicBanner = Fixture.activity("music", "b", lanes: [.overlay])
        let weather = Fixture.activity("weather", "a", lanes: [.trailing, .leading])
        for item in [music, musicBanner, weather] {
            store.upsert(item, inputs: Fixture.inputs())
        }
        #expect(store.arbitration.placements.first { $0.activity == weather.id }?.lane == .leading)
        store.suspend("music", inputs: Fixture.inputs())

        store.endAll(of: "music", inputs: Fixture.inputs())
        #expect(store.activities.keys.sorted() == [weather.id])
        #expect(store.suspendedModules.isEmpty)
        #expect(store.arbitration.placements == [Placement(activity: weather.id, surface: "notch", lane: .trailing)])
        #expect(!store.hasBanner)
    }

    @Test("endAll(of:) a module with nothing live changes nothing")
    func endAllAbsentIsNoOp() {
        var store = store()
        let item = Fixture.activity("weather")
        store.upsert(item, inputs: Fixture.inputs())
        let before = store.arbitration
        store.endAll(of: "music", inputs: Fixture.inputs(isQuiet: true))
        #expect(store.arbitration == before)
        #expect(store.activities == [item.id: item])
    }

    @Test("Expire removes activities whose expiry has passed or is now, and keeps the rest")
    func expireRemovesPast() {
        var store = store()
        let past = Fixture.activity("m", "past", priority: 9, expiresAt: Fixture.now.addingTimeInterval(-5))
        let atNow = Fixture.activity("m", "now", priority: 8, expiresAt: Fixture.now)
        let later = Fixture.activity("m", "later", priority: 7, expiresAt: Fixture.now.addingTimeInterval(5))
        let forever = Fixture.activity("m", "forever", priority: 6)
        let early = Fixture.inputs(at: Fixture.now.addingTimeInterval(-10))
        for item in [past, atNow, later, forever] {
            store.upsert(item, inputs: early)
        }
        #expect(store.arbitration.placements.map(\.activity) == [past.id])
        #expect(store.nextExpiry == past.expiresAt)

        store.expire(inputs: Fixture.inputs())
        #expect(store.activities.keys.sorted() == [forever.id, later.id].sorted())
        #expect(store.arbitration.placements.map(\.activity) == [later.id])
        #expect(store.arbitration.unplaced == [forever.id: .laneFull])
        #expect(store.nextExpiry == later.expiresAt)

        store.expire(inputs: Fixture.inputs(at: Fixture.now.addingTimeInterval(5)))
        #expect(store.activities.keys.sorted() == [forever.id])
        #expect(store.nextExpiry == nil)
    }

    @Test("A suspended module's activities are kept but not placed, and resume places them")
    func suspendAndResume() {
        var store = store()
        let music = Fixture.activity("music", priority: 9)
        let weather = Fixture.activity("weather", priority: 1)
        store.upsert(music, inputs: Fixture.inputs())
        store.upsert(weather, inputs: Fixture.inputs())
        #expect(store.arbitration.placements.map(\.activity) == [music.id])

        store.suspend("music", inputs: Fixture.inputs())
        #expect(store.suspendedModules == ["music"])
        #expect(store.activities[music.id] == music)
        #expect(store.arbitration.placements.map(\.activity) == [weather.id])
        #expect(store.arbitration.unplaced[music.id] == nil)

        // An activity published while suspended is kept too.
        let musicBanner = Fixture.activity("music", "banner", lanes: [.overlay])
        store.upsert(musicBanner, inputs: Fixture.inputs())
        #expect(store.activities[musicBanner.id] == musicBanner)
        #expect(!store.hasBanner)

        store.resume("music", inputs: Fixture.inputs())
        #expect(store.suspendedModules.isEmpty)
        #expect(store.arbitration.placements.map(\.activity) == [music.id, musicBanner.id])
        #expect(store.arbitration.unplaced == [weather.id: .laneFull])
    }

    @Test("Suspending twice or resuming a module that isn't suspended changes nothing")
    func suspendResumeIdempotent() {
        var store = store()
        let item = Fixture.activity("music")
        store.upsert(item, inputs: Fixture.inputs())
        store.resume("music", inputs: Fixture.inputs(isQuiet: true))
        #expect(store.arbitration.placements.map(\.activity) == [item.id])

        store.suspend("music", inputs: Fixture.inputs())
        let suspended = store.arbitration
        store.suspend("music", inputs: Fixture.inputs(isQuiet: true))
        #expect(store.arbitration == suspended)
        #expect(store.suspendedModules == ["music"])
    }

    @Test("setSurfaces reruns the arbiter when the Surfaces change, and only then")
    func setSurfaces() {
        var store = store()
        let ear = Fixture.activity("m", lanes: [.leading])
        store.upsert(ear, inputs: Fixture.inputs())
        #expect(store.arbitration.unplaced == [ear.id: .noSurface])

        store.setSurfaces([Self.notchWithEar], inputs: Fixture.inputs())
        #expect(store.surfaces == [Self.notchWithEar])
        #expect(store.arbitration.placements == [Placement(activity: ear.id, surface: "notch", lane: .leading)])
        #expect(store.hasCompactActivity)

        // The same Surfaces are a no-op, even with inputs that would change the answer.
        store.setSurfaces([Self.notchWithEar], inputs: Fixture.inputs(isQuiet: true))
        #expect(store.arbitration.placements.map(\.activity) == [ear.id])

        store.setSurfaces([Self.notch], inputs: Fixture.inputs())
        #expect(store.arbitration.unplaced == [ear.id: .noSurface])
        #expect(!store.hasCompactActivity)
    }

    @Test("rearbitrate applies new inputs such as Quiet and module order")
    func rearbitrateAppliesInputs() {
        var store = store()
        let music = Fixture.activity("music", priority: 9)
        let weather = Fixture.activity("weather", priority: 1, interruption: .critical)
        store.upsert(music, inputs: Fixture.inputs())
        store.upsert(weather, inputs: Fixture.inputs())
        #expect(store.arbitration.placements.map(\.activity) == [music.id])

        store.rearbitrate(inputs: Fixture.inputs(moduleOrder: ["weather"]))
        #expect(store.arbitration.placements.map(\.activity) == [weather.id])

        store.rearbitrate(inputs: Fixture.inputs(isQuiet: true))
        #expect(store.arbitration.placements.map(\.activity) == [weather.id])
        #expect(store.arbitration.unplaced == [music.id: .quieted])
    }

    @Test("nextExpiry is the earliest expiry, including suspended modules' activities")
    func nextExpiry() {
        var store = store()
        store.upsert(Fixture.activity("a", expiresAt: Fixture.now.addingTimeInterval(30)), inputs: Fixture.inputs())
        store.upsert(Fixture.activity("b"), inputs: Fixture.inputs())
        #expect(store.nextExpiry == Fixture.now.addingTimeInterval(30))
        store.upsert(Fixture.activity("c", expiresAt: Fixture.now.addingTimeInterval(10)), inputs: Fixture.inputs())
        store.suspend("c", inputs: Fixture.inputs())
        #expect(store.nextExpiry == Fixture.now.addingTimeInterval(10))
    }

    @Test("hasCompactActivity counts ears and the pill; hasBanner counts the overlay")
    func compactAndBanner() {
        var store = store([Self.notchWithEar, .capsule(id: "capsule")])
        store.upsert(Fixture.activity("a", lanes: [.overlay]), inputs: Fixture.inputs())
        #expect(store.hasBanner)
        #expect(!store.hasCompactActivity)

        for lane in [ActivityLane.leading, .trailing, .center] {
            var each = store
            each.upsert(Fixture.activity("b", lanes: [lane]), inputs: Fixture.inputs())
            #expect(each.hasCompactActivity, "lane \(lane)")
            #expect(each.hasBanner)
        }

        store.end(Fixture.id("a"), inputs: Fixture.inputs())
        #expect(!store.hasBanner)
        #expect(!store.hasCompactActivity)
    }
}
