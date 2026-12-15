//
//  HUDTierTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCore
import Testing

/// The HUD tier (S10 plan §5): HUDs from the HUDs module only, pinned to one Surface, above
/// module order and Quiet the notch, and the banners they push out paused.
@Suite("HUD tier")
struct HUDTierTests {
    private static let notchA = SurfaceSlots.notch(id: "notch-a", leadingEarAvailable: false)
    private static let notchB = SurfaceSlots.notch(id: "notch-b", leadingEarAvailable: false)

    private static func hud(_ key: String = "volume", on surface: String = "notch-b", module: ModuleID = "huds", createdAt: Date = Fixture.now, expiresAt: Date? = nil) -> Activity {
        Activity(id: ActivityID(module: module, key: key), interruption: .active, lanes: [.overlay], createdAt: createdAt, expiresAt: expiresAt, hudSurface: surface)
    }

    private static func banner(_ module: ModuleID = "calendar", priority: Int = 100, expiresAt: Date? = Fixture.now.addingTimeInterval(10)) -> Activity {
        Fixture.activity(module, "banner", priority: priority, interruption: .critical, lanes: [.overlay], expiresAt: expiresAt)
    }

    @Test("A HUD goes only to its own Surface, even when another Surface's ID sorts first")
    func pinnedToItsSurface() {
        let result = SurfaceArbiter.arbitrate([Self.hud()], on: [Self.notchA, Self.notchB], inputs: Fixture.inputs())
        #expect(result.placements == [Placement(activity: Self.hud().id, surface: "notch-b", lane: .overlay)])
    }

    @Test("A HUD whose Surface is gone, or has no overlay lane, is left unplaced, never moved")
    func missingSurfaceUnplaced() {
        let gone = SurfaceArbiter.arbitrate([Self.hud(on: "notch-z")], on: [Self.notchA], inputs: Fixture.inputs())
        #expect(gone.placements.isEmpty)
        #expect(gone.unplaced == [Self.hud().id: .noSurface])
        let earOnly = SurfaceSlots(id: "notch-b", kind: .notchIsland, capacities: [.trailing: 1])
        let noOverlay = SurfaceArbiter.arbitrate([Self.hud()], on: [earOnly], inputs: Fixture.inputs())
        #expect(noOverlay.unplaced == [Self.hud().id: .noSurface])
    }

    @Test("Only the HUDs module may publish a HUD")
    func onlyTheHUDsModule() {
        let impostor = Self.hud(module: "weather")
        let result = SurfaceArbiter.arbitrate([impostor], on: [Self.notchB], inputs: Fixture.inputs())
        #expect(result.placements.isEmpty)
        #expect(result.unplaced == [impostor.id: .notPermitted])
    }

    @Test("A HUD wins the overlay slot over a banner ranked first by module order and priority, and over Quiet")
    func aboveModuleOrderAndQuiet() {
        let banner = Fixture.activity("calendar", "warn", priority: 100, interruption: .critical, lanes: [.overlay])
        let hud = Self.hud()
        for isQuiet in [false, true] {
            let inputs = Fixture.inputs(isQuiet: isQuiet, moduleOrder: ["calendar", "huds"])
            let result = SurfaceArbiter.arbitrate([banner, hud], on: [Self.notchB], inputs: inputs)
            #expect(result.activities(in: .overlay, on: "notch-b") == [hud.id], "quiet: \(isQuiet)")
            #expect(result.unplaced == [banner.id: .laneFull])
        }
    }

    @Test("A newer HUD replaces an older one on the same Surface; each Surface keeps its own")
    func newestHUDWins() {
        let volume = Self.hud("volume", createdAt: Fixture.now)
        let brightness = Self.hud("brightness", createdAt: Fixture.now.addingTimeInterval(1))
        let other = Self.hud("other", on: "notch-a", createdAt: Fixture.now)
        let result = SurfaceArbiter.arbitrate([volume, brightness, other], on: [Self.notchA, Self.notchB], inputs: Fixture.inputs())
        #expect(result.activities(in: .overlay, on: "notch-b") == [brightness.id])
        #expect(result.activities(in: .overlay, on: "notch-a") == [other.id])
        #expect(result.unplaced == [volume.id: .laneFull])
    }

    @Test("An expired HUD isn't placed")
    func expiredHUD() {
        let hud = Self.hud(expiresAt: Fixture.now)
        let result = SurfaceArbiter.arbitrate([hud], on: [Self.notchB], inputs: Fixture.inputs())
        #expect(result.unplaced == [hud.id: .expired])
    }

    @Test("Ears are untouched by a HUD")
    func earsUntouched() {
        let music = Fixture.activity("music")
        let result = SurfaceArbiter.arbitrate([music, Self.hud()], on: [Self.notchB], inputs: Fixture.inputs())
        #expect(result.activities(in: .trailing, on: "notch-b") == [music.id])
        #expect(result.activities(in: .overlay, on: "notch-b") == [Self.hud().id])
    }

    // MARK: Banner pause

    @Test("A banner a HUD pushes out keeps its remaining time: it doesn't expire meanwhile, and comes back with what it had left")
    func bannerPausesUnderHUD() {
        var store = ActivityStore(surfaces: [Self.notchB])
        let banner = Self.banner(expiresAt: Fixture.now.addingTimeInterval(10))
        store.upsert(banner, inputs: Fixture.inputs())
        // 4 s in, a long volume hold starts and lasts 20 s, past the banner's own end.
        let holdStart = Fixture.now.addingTimeInterval(4)
        store.upsert(Self.hud(createdAt: holdStart), inputs: Fixture.inputs(at: holdStart))
        #expect(store.arbitration.activities(in: .overlay, on: "notch-b") == [Self.hud().id])
        #expect(store.displaced[banner.id]?.since == holdStart)
        #expect(store.nextExpiry == nil, "Paused: no timer for the displaced banner")
        let later = Fixture.now.addingTimeInterval(24)
        store.expire(inputs: Fixture.inputs(at: later))
        #expect(store.activities[banner.id] != nil, "It didn't expire under the HUD")
        store.end(Self.hud().id, inputs: Fixture.inputs(at: later))
        #expect(store.arbitration.activities(in: .overlay, on: "notch-b") == [banner.id])
        #expect(store.displaced.isEmpty)
        #expect(store.activities[banner.id]?.expiresAt == Fixture.now.addingTimeInterval(30), "6 s left, from 24 s")
        #expect(store.nextExpiry == Fixture.now.addingTimeInterval(30))
    }

    @Test("A banner with no expiry isn't paused; a HUD on another Surface pauses nothing")
    func pauseOnlyWhatItDisplaced() {
        var store = ActivityStore(surfaces: [Self.notchA, Self.notchB])
        let lasting = Self.banner("weather", expiresAt: nil)
        store.upsert(lasting, inputs: Fixture.inputs())
        let placedOn = store.arbitration.placements.first { $0.activity == lasting.id }?.surface
        #expect(placedOn == "notch-a")
        store.upsert(Self.hud(on: "notch-a"), inputs: Fixture.inputs())
        #expect(store.displaced.isEmpty, "No time to pause")
        var other = ActivityStore(surfaces: [Self.notchA, Self.notchB])
        let timed = Self.banner()
        other.upsert(timed, inputs: Fixture.inputs())
        other.upsert(Self.hud(on: "notch-b"), inputs: Fixture.inputs())
        #expect(other.displaced.isEmpty)
        #expect(other.arbitration.activities(in: .overlay, on: "notch-a") == [timed.id])
    }

    @Test("A newer HUD keeps the banner paused; ending the banner, or its module, drops the pause")
    func pauseLifecycle() {
        var store = ActivityStore(surfaces: [Self.notchB])
        let banner = Self.banner()
        store.upsert(banner, inputs: Fixture.inputs())
        store.upsert(Self.hud("volume"), inputs: Fixture.inputs())
        store.upsert(Self.hud("brightness", createdAt: Fixture.now.addingTimeInterval(1)), inputs: Fixture.inputs())
        #expect(store.displaced[banner.id] != nil)
        store.end(Self.hud("volume").id, inputs: Fixture.inputs())
        #expect(store.displaced[banner.id] != nil, "Brightness still holds the slot")
        store.endAll(of: "calendar", inputs: Fixture.inputs())
        #expect(store.displaced.isEmpty)
    }
}
