//
//  SurfacePlacementTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCore
import Testing

/// The arbiter's placement rules: capacity, coexistence, lanes and Surfaces.
@Suite("Surface arbiter placement")
struct SurfacePlacementTests {
    private static let capsule = SurfaceSlots.capsule(id: "capsule")
    private static let notch = SurfaceSlots.notch(id: "notch", leadingEarAvailable: false)
    private static let notchWithEar = SurfaceSlots.notch(id: "notch", leadingEarAvailable: true)

    // MARK: Capacity and coexistence

    @Test("A lane holds up to its capacity, in rank order, and the rest are laneFull")
    func laneCapacity() {
        let surface = SurfaceSlots(id: "s", kind: .notchIsland, capacities: [.trailing: 2])
        let first = Fixture.activity("m", "1", priority: 3)
        let second = Fixture.activity("m", "2", priority: 2)
        let third = Fixture.activity("m", "3", priority: 1)
        let result = SurfaceArbiter.arbitrate([third, first, second], on: [surface], inputs: Fixture.inputs())
        #expect(result.activities(in: .trailing, on: "s") == [first.id, second.id])
        #expect(result.placements.map(\.activity) == [first.id, second.id])
        #expect(result.unplaced == [third.id: .laneFull])
    }

    @Test("The notch holds one per ear and one banner; the capsule one pill and one banner")
    func builtInSurfaceCapacities() {
        #expect(Self.notchWithEar.capacity(for: .leading) == 1)
        #expect(Self.notch.capacity(for: .leading) == 0)
        #expect(Self.notch.capacity(for: .trailing) == 1)
        #expect(Self.notch.capacity(for: .overlay) == 1)
        #expect(Self.notch.capacity(for: .center) == 0)
        #expect(Self.notch.kind == .notchIsland)
        #expect(Self.capsule.capacity(for: .center) == 1)
        #expect(Self.capsule.capacity(for: .overlay) == 1)
        #expect(Self.capsule.capacity(for: .trailing) == 0)
        #expect(Self.capsule.kind == .floatingCapsule)
        let negative = SurfaceSlots(id: "n", kind: .notchIsland, capacities: [.trailing: -3])
        #expect(negative.capacity(for: .trailing) == 0)
    }

    @Test("A placed exclusiveLane activity keeps its lane to itself")
    func exclusiveLaneClosesLane() {
        let surface = SurfaceSlots(id: "s", kind: .notchIsland, capacities: [.trailing: 3])
        let exclusive = Fixture.activity("m", "x", priority: 9, coexistence: .exclusiveLane)
        let other = Fixture.activity("m", "y", priority: 1)
        let result = SurfaceArbiter.arbitrate([other, exclusive], on: [surface], inputs: Fixture.inputs())
        #expect(result.placements.map(\.activity) == [exclusive.id])
        #expect(result.unplaced == [other.id: .excluded])
    }

    @Test("An exclusiveLane activity needs its lane empty")
    func exclusiveLaneNeedsEmptyLane() {
        let surface = SurfaceSlots(id: "s", kind: .notchIsland, capacities: [.trailing: 3])
        let other = Fixture.activity("m", "y", priority: 9)
        let exclusive = Fixture.activity("m", "x", priority: 1, coexistence: .exclusiveLane)
        let result = SurfaceArbiter.arbitrate([other, exclusive], on: [surface], inputs: Fixture.inputs())
        #expect(result.placements.map(\.activity) == [other.id])
        #expect(result.unplaced == [exclusive.id: .excluded])
    }

    @Test("exclusiveLane leaves the Surface's other lanes and other Surfaces open")
    func exclusiveLaneIsOnlyItsLane() {
        let exclusive = Fixture.activity("m", "x", priority: 9, coexistence: .exclusiveLane)
        let fallsToOverlay = Fixture.activity("m", "y", priority: 5, lanes: [.trailing, .overlay])
        let result = SurfaceArbiter.arbitrate([fallsToOverlay, exclusive], on: [Self.notch], inputs: Fixture.inputs())
        #expect(result.placements == [
            Placement(activity: exclusive.id, surface: "notch", lane: .trailing),
            Placement(activity: fallsToOverlay.id, surface: "notch", lane: .overlay),
        ])

        let wide = { (id: String) in SurfaceSlots(id: id, kind: .floatingCapsule, capacities: [.center: 2]) }
        let pill = Fixture.activity("p", "x", priority: 9, lanes: [.center], coexistence: .exclusiveLane)
        let next = Fixture.activity("p", "y", priority: 1, lanes: [.center])
        let twoSurfaces = SurfaceArbiter.arbitrate([next, pill], on: [wide("b"), wide("a")], inputs: Fixture.inputs())
        #expect(twoSurfaces.placements == [
            Placement(activity: pill.id, surface: "a", lane: .center),
            Placement(activity: next.id, surface: "b", lane: .center),
        ])
    }

    @Test("An exclusiveSurface activity needs the whole Surface empty")
    func exclusiveSurfaceNeedsEmptySurface() {
        let banner = Fixture.activity("m", "banner", priority: 9, lanes: [.overlay])
        let exclusive = Fixture.activity("m", "x", priority: 1, coexistence: .exclusiveSurface)
        let result = SurfaceArbiter.arbitrate([banner, exclusive], on: [Self.notch], inputs: Fixture.inputs())
        #expect(result.placements.map(\.activity) == [banner.id])
        #expect(result.unplaced == [exclusive.id: .excluded])
    }

    @Test("An exclusiveSurface activity moves on to an empty Surface")
    func exclusiveSurfaceFallsToNextSurface() {
        let first = Fixture.activity("m", "1", priority: 9, lanes: [.overlay])
        let exclusive = Fixture.activity("m", "2", priority: 1, lanes: [.trailing], coexistence: .exclusiveSurface)
        let surfaces = [
            SurfaceSlots.notch(id: "b", leadingEarAvailable: false),
            SurfaceSlots.notch(id: "a", leadingEarAvailable: false),
        ]
        let result = SurfaceArbiter.arbitrate([exclusive, first], on: surfaces, inputs: Fixture.inputs())
        #expect(result.placements == [
            Placement(activity: first.id, surface: "a", lane: .overlay),
            Placement(activity: exclusive.id, surface: "b", lane: .trailing),
        ])
    }

    // MARK: Lanes and Surfaces

    @Test("An activity with no lanes goes to the trailing ear")
    func emptyLanesMeanTrailing() {
        let item = Fixture.activity("m", lanes: [])
        let result = SurfaceArbiter.arbitrate([item], on: [Self.notchWithEar], inputs: Fixture.inputs())
        #expect(result.placements == [Placement(activity: item.id, surface: "notch", lane: .trailing)])

        let capsuleOnly = SurfaceArbiter.arbitrate([item], on: [Self.capsule], inputs: Fixture.inputs())
        #expect(capsuleOnly.unplaced == [item.id: .noSurface])
    }

    @Test("A leading-only activity has noSurface while the left ear is unavailable")
    func leadingOnlyWithoutEar() {
        let item = Fixture.activity("m", lanes: [.leading])
        let result = SurfaceArbiter.arbitrate([item], on: [Self.notch, Self.capsule], inputs: Fixture.inputs())
        #expect(result.placements.isEmpty)
        #expect(result.unplaced == [item.id: .noSurface])

        let noSurfaces = SurfaceArbiter.arbitrate([item], on: [], inputs: Fixture.inputs())
        #expect(noSurfaces.unplaced == [item.id: .noSurface])
    }

    @Test("A lane that exists but is taken reports laneFull, not noSurface")
    func takenLaneIsLaneFull() {
        let first = Fixture.activity("m", "1", priority: 2, lanes: [.leading])
        let second = Fixture.activity("m", "2", priority: 1, lanes: [.leading])
        let result = SurfaceArbiter.arbitrate([first, second], on: [Self.notchWithEar], inputs: Fixture.inputs())
        #expect(result.activities(in: .leading, on: "notch") == [first.id])
        #expect(result.unplaced == [second.id: .laneFull])
    }

    @Test("An activity falls back to the next lane in its list")
    func fallsBackToNextLane() {
        let item = Fixture.activity("m", "x", lanes: [.leading, .trailing])
        let noEar = SurfaceArbiter.arbitrate([item], on: [Self.notch], inputs: Fixture.inputs())
        #expect(noEar.placements == [Placement(activity: item.id, surface: "notch", lane: .trailing)])

        let withEar = SurfaceArbiter.arbitrate([item], on: [Self.notchWithEar], inputs: Fixture.inputs())
        #expect(withEar.placements == [Placement(activity: item.id, surface: "notch", lane: .leading)])

        let leader = Fixture.activity("m", "a", priority: 9, lanes: [.leading])
        let full = SurfaceArbiter.arbitrate([item, leader], on: [Self.notchWithEar], inputs: Fixture.inputs())
        #expect(full.placements == [
            Placement(activity: leader.id, surface: "notch", lane: .leading),
            Placement(activity: item.id, surface: "notch", lane: .trailing),
        ])
    }

    @Test("Surfaces are filled in ID order, whatever order they arrive in")
    func surfacesSortedByID() {
        let first = Fixture.activity("m", "1", priority: 2)
        let second = Fixture.activity("m", "2", priority: 1)
        let third = Fixture.activity("m", "3", priority: 0)
        let surfaces = [
            SurfaceSlots.notch(id: "notch-2", leadingEarAvailable: false),
            SurfaceSlots.notch(id: "notch-1", leadingEarAvailable: false),
        ]
        let result = SurfaceArbiter.arbitrate([third, second, first], on: surfaces, inputs: Fixture.inputs())
        #expect(result.placements == [
            Placement(activity: first.id, surface: "notch-1", lane: .trailing),
            Placement(activity: second.id, surface: "notch-2", lane: .trailing),
        ])
        #expect(result.unplaced == [third.id: .laneFull])
        #expect(result.activities(in: .trailing, on: "notch-2") == [second.id])
        #expect(result.activities(in: .overlay, on: "notch-1").isEmpty)
    }

    @Test("No activities give an empty answer")
    func emptyInput() {
        let result = SurfaceArbiter.arbitrate([], on: [Self.notch], inputs: Fixture.inputs())
        #expect(result == .empty)
    }
}
