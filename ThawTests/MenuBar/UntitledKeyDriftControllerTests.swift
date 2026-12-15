//
//  UntitledKeyDriftControllerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// A controller whose passes walk DriftWorld's app: each pass is rebucketed and published as the app's are, with a read that
/// draws exactly what the pass walked, on the cache's display.
@MainActor
final class UntitledDriftFixture {
    let controller: RebrabSectionController
    let context = StandInMergeContext()
    let hider = StandInMergeHider()
    let defaults: UserDefaults
    let takenAt = ContinuousClock.now
    var entries: [DrawnItem] = []
    private(set) var published: [Set<String>] = []

    init(_ suites: ScratchSuites, saved: [String: [String]], retained: [MenuBarItem] = []) throws {
        let defaults = try #require(suites.make())
        self.defaults = defaults
        let snapshots = Dictionary(uniqueKeysWithValues: retained.map { ($0.canonicalIdentifier, $0) })
        RetainedSnapshots.save(snapshots, to: defaults)
        RetainedSnapshotPrune.save(snapshots.mapValues { _ in Date() }, to: defaults)
        context.savedSectionOrder = saved
        controller = RebrabSectionController(context: context, hider: hider, defaults: defaults, ownBundleIDs: ["com.rebrab"])
        controller.listing.read = { _ in nil }
        controller.listing.displayBounds = { _ in DriftWorld.bar }
        let takenAt = takenAt
        controller.standInMerge.environment = StandInMergeEnvironment(reading: { [weak self] in self?.reading }, now: { takenAt })
        controller.untitledDrift.publish = { [weak self] in self?.published.append($0) }
    }

    var reading: BarObservation.Reading {
        BarObservation.Reading(generation: 1, takenAt: takenAt, finishedAt: takenAt, snapshot: StandInMergeFixture.snapshot(entries), table: nil)
    }

    /// One accepted scan that walked these items, as publication runs it; returns the published cache.
    @discardableResult
    func pass(_ walked: [MenuBarItem]) async -> MenuBarItemCache {
        entries = DriftWorld.entries(for: walked)
        var walk = MenuBarItemCache(displayID: 1)
        walk[.visible] = walked
        let running = DriftWorld.running()
        let cache = walk.rebucketedLive(backend: RebrabMenuBarBackend(), hider: controller, allowsAlwaysHidden: true, running: running)
        context.liveItems = cache.managedItems
        controller.cacheDidPublish(cache)
        await controller.standInMerge.task?.value
        await controller.applyNow()
        return cache
    }

    /// What `layoutListing` lists for these walked items: `rebucket` alone, as a capture and the sort read it.
    func layoutListing(_ walked: [MenuBarItem]) -> MenuBarItemCache {
        var walk = MenuBarItemCache(displayID: 1)
        walk[.visible] = walked
        return RebrabMenuBarBackend().rebucket(walk, hider: controller, allowsAlwaysHidden: true)
    }
}

@MainActor
@Suite("Untitled keys no item wears: the notice, the listing and Forget Missing Items (#309)")
struct UntitledKeyDriftControllerTests {
    private typealias World = DriftWorld
    private let suites = ScratchSuites(prefix: "UntitledKeyDriftControllerTests")
    private let saved = ["visible": [DriftWorld.key("Item-0")], "hidden": [DriftWorld.key("Item-1"), DriftWorld.key("Item-2")]]
    private let two = [DriftWorld.walked("Item-0", x: 800), DriftWorld.walked("Item-1", x: 850)]
    /// The icon that last wore Item-2, retained: the ghost a stale key would list.
    private let ghost = DriftWorld.walked("Item-2", x: 900)

    private func listed(_ cache: MenuBarItemCache) -> Set<String> {
        Set(cache.managedItems.map(\.canonicalIdentifier))
    }

    @Test("Two passes with Item-2 unworn hold the app drifted, and Layout names it: its Item-K keys sit in two sections")
    func heldAndNamed() async throws {
        let fixture = try UntitledDriftFixture(suites, saved: saved)
        await fixture.pass(two)
        #expect(fixture.controller.untitledDrift.drifted.isEmpty)
        #expect(fixture.published.isEmpty)
        await fixture.pass(two)
        #expect(fixture.controller.untitledDrift.drifted == [World.bundle: [World.key("Item-2")]])
        #expect(fixture.published.last == [World.bundle])
        #expect(fixture.controller.sectionAssignment[World.key("Item-2")] == .hidden, "the detector changes nothing in the record")
    }

    @Test("Keys all in one section: held drifted, but Layout names nothing")
    func oneSectionNotNamed() async throws {
        let fixture = try UntitledDriftFixture(suites, saved: ["hidden": [World.key("Item-0"), World.key("Item-1"), World.key("Item-2")]])
        await fixture.pass(two)
        await fixture.pass(two)
        #expect(fixture.controller.untitledDrift.drifted[World.bundle] == [World.key("Item-2")])
        let namedNothing = fixture.published.allSatisfy(\.isEmpty)
        #expect(namedNothing)
    }

    @Test("Publication lists no tile for an unworn key once held; the layout listing (capture, sort) still has it")
    func withheldOnPublicationOnly() async throws {
        let fixture = try UntitledDriftFixture(suites, saved: saved, retained: [ghost])
        let first = await fixture.pass(two)
        #expect(listed(first).contains(World.key("Item-2")), "not held yet: listed from its snapshot")
        await fixture.pass(two)
        let third = await fixture.pass(two)
        #expect(!listed(third).contains(World.key("Item-2")))
        #expect(listed(fixture.layoutListing(two)).contains(World.key("Item-2")))
    }

    @Test("A key worn again is listed as the walked item, and the drift ends")
    func wornAgain() async throws {
        let fixture = try UntitledDriftFixture(suites, saved: saved, retained: [ghost])
        await fixture.passes(2, two)
        let three = two + [World.walked("Item-2", x: 900)]
        let cache = await fixture.pass(three)
        #expect(cache[.hidden].contains { $0.canonicalIdentifier == World.key("Item-2") && $0.ownerPID == World.pid })
        #expect(fixture.controller.untitledDrift.drifted.isEmpty)
        #expect(fixture.published.last == [])
    }

    @Test("Forget Missing Items removes only the unworn keys, and Layout stops naming the app")
    func forgetsOnlyUnworn() async throws {
        let fixture = try UntitledDriftFixture(suites, saved: saved)
        await fixture.passes(2, two)
        let forgotten = fixture.controller.forgetMissingUntitledItems(of: World.bundle)
        #expect(forgotten.map(\.key) == [World.key("Item-2")])
        #expect(fixture.controller.sectionAssignment == [World.key("Item-0"): .visible, World.key("Item-1"): .hidden])
        #expect(fixture.published.last == [])
    }

    @Test("Forget does nothing once the drift is gone, though the key is still recorded")
    func forgetNeedsTheCurrentVerdict() async throws {
        let fixture = try UntitledDriftFixture(suites, saved: saved)
        await fixture.passes(2, two)
        await fixture.pass(two + [World.walked("Item-2", x: 900)])
        let before = fixture.controller.sectionAssignment
        #expect(fixture.controller.forgetMissingUntitledItems(of: World.bundle).isEmpty)
        #expect(fixture.controller.sectionAssignment == before)
    }

    @Test("One undo puts the forgotten key back as it was, section, place and departed slot; redo forgets it again")
    func undoAndRedo() async throws {
        let saved = ["visible": [World.key("Item-0")], "hidden": [World.key("Item-1"), World.key("Item-2"), World.key("Meter")]]
        let fixture = try UntitledDriftFixture(suites, saved: saved)
        // Item-2 left Visible once, so it has a departed slot there.
        fixture.controller.setSection(.visible, identifier: World.key("Item-2"))
        fixture.controller.setSection(.hidden, identifier: World.key("Item-2"))
        let walked = two + [World.walked("Meter", x: 950)]
        await fixture.passes(2, walked)
        let before = fixture.controller.record
        let undo = UndoManager()
        undo.groupsByEvent = false
        LayoutEditUndo.forgetMissingUntitledItems(of: World.bundle, controller: fixture.controller, undoManager: undo)
        let after = fixture.controller.record
        #expect(after.assignedSection(of: World.key("Item-2")) == nil)
        #expect(undo.canUndo)
        undo.undo()
        #expect(fixture.controller.record == before)
        undo.redo()
        #expect(fixture.controller.record == after)
    }

    @Test("Known limit, pinned: when the walk's K shifts, an item takes the section of the key its new name hits, both ways")
    func kShiftTransfersPlacementToday() async throws {
        // A (Item-0) Visible and B (Item-1) Hidden; A goes, and B walks as Item-0: B is listed Visible, Item-1 left unworn.
        let fixture = try UntitledDriftFixture(suites, saved: ["visible": [World.key("Item-0")], "hidden": [World.key("Item-1")]])
        await fixture.pass([World.walked("Item-0", x: 800), World.walked("Item-1", x: 850)])
        #expect(fixture.controller.section(for: World.key("Item-1")) == .hidden)
        let bAlone = await fixture.pass([World.walked("Item-0", x: 850)])
        #expect(bAlone[.visible].contains { $0.bounds.minX == 850 }, "B takes A's Visible")
        // The other way: the user hid A (Item-0); a new untitled item comes first, wears Item-0 and is listed Hidden, and A,
        // now Item-1 and never assigned, isn't.
        let other = try UntitledDriftFixture(suites, saved: ["hidden": [World.key("Item-0")], "visible": [World.key("Meter")]])
        let inserted = await other.pass([World.walked("Item-0", x: 750), World.walked("Item-1", x: 800), World.walked("Meter", x: 850)])
        #expect(inserted[.hidden].contains { $0.bounds.minX == 750 }, "the new icon takes A's Hidden")
        #expect(!inserted[.hidden].contains { $0.bounds.minX == 800 }, "A shows")
    }
}

extension UntitledDriftFixture {
    func passes(_ count: Int, _ walked: [MenuBarItem]) async {
        for _ in 0 ..< count {
            await pass(walked)
        }
    }
}
