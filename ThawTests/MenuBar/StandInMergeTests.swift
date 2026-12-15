//
//  StandInMergeTests.swift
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

/// #296: a record key `<bundle>:Item-N` that is the walk's placeholder for an app's one icon is merged into the icon's own
/// key once two passes in a row prove them one icon (StandInMergeProof), and nothing changes otherwise. Each refusal
/// changes one condition of a fixture that merges.
@MainActor
@Suite("A stand-in key is merged into its app's own key only on proof (#296)")
struct StandInMergeTests {
    private let suites = ScratchSuites(prefix: "StandInMergeTests")

    // MARK: Merges

    @Test("Item-0 in Visible, PA in Hidden: after two passes Item-0 is gone, PA stays Hidden, the app hides, and Item-0's snapshot and date go")
    func mergesTheSplitApp() async throws {
        let snapshot = StandInMergeFixture.titled("Item-0")
        let fixture = try StandInMergeFixture(suites, retained: [snapshot])
        await fixture.pass([StandInMergeFixture.titled()])
        #expect(fixture.assignment[fixture.standIn] == .visible, "one pass proves nothing yet")
        #expect(!fixture.hider.hidden.contains(fixture.bundle), "split: the app is shown")
        await fixture.pass([StandInMergeFixture.titled()])
        #expect(fixture.assignment == [fixture.titled: .hidden])
        #expect(fixture.controller.sectionItemOrder[.visible] ?? [] == [])
        #expect(fixture.hider.hidden.contains(fixture.bundle))
        #expect(fixture.controller.retained[fixture.standIn] == nil)
        #expect(RetainedSnapshots.load(from: fixture.defaults)[fixture.standIn] == nil)
        #expect(RetainedSnapshotPrune.load(from: fixture.defaults)[fixture.standIn] == nil)
        #expect(fixture.laneEntries == 1, "the merge took the lane once")
    }

    @Test("S may be any Item-N: Item-1 merges as Item-0 does")
    func anyItemNMerges() async throws {
        let fixture = try StandInMergeFixture(suites, saved: ["visible": ["\(StandInMergeFixture.bundle):Item-1"], "hidden": ["\(StandInMergeFixture.bundle):PA"]])
        await fixture.passes(2)
        #expect(fixture.assignment == [fixture.titled: .hidden])
    }

    @Test(
        "One key of any name merges: an unnamed one-item app keyed Item-0, and an autosave name that isn't the title",
        arguments: ["Item-0", "gate-status-item"]
    )
    func oneKeyOfAnyNameMerges(name: String) async throws {
        let fixture = try StandInMergeFixture(suites)
        fixture.table = StandInMergeFixture.table(["status:\(fixture.bundle)::\(name)"])
        await fixture.passes(2)
        #expect(fixture.assignment == [fixture.titled: .hidden])
        #expect(fixture.hider.hidden.contains(fixture.bundle))
    }

    @Test("An image-only icon named by its symbol's description is the app's own key, and merges")
    func symbolNamedIconMerges() async throws {
        let bundle = StandInMergeFixture.bundle
        let fixture = try StandInMergeFixture(suites, saved: ["visible": ["\(bundle):Item-0"], "hidden": ["\(bundle):star.fill"]])
        await fixture.passes(2, walking: [StandInMergeFixture.titled("star.fill")])
        #expect(fixture.assignment == ["\(bundle):star.fill": .hidden])
    }

    @Test("Folded: the walk lists the stand-in Item-0, one key, one folded entry: Item-0 goes and PA keeps Hidden")
    func foldedFormMerges() async throws {
        let fixture = try StandInMergeFixture(suites)
        fixture.fold()
        await fixture.passes(2, walking: [StandInMergeFixture.standInItem()])
        #expect(fixture.assignment == [fixture.titled: .hidden])
        #expect(fixture.hider.hidden.contains(fixture.bundle))
    }

    @Test("Folded with PA unassigned: nothing, since PA must be recorded")
    func foldedNeedsAnAssignedTitle() async throws {
        let fixture = try StandInMergeFixture(suites, saved: ["visible": ["\(StandInMergeFixture.bundle):Item-0", "com.example.b:B"]])
        fixture.fold()
        await fixture.passes(3, walking: [StandInMergeFixture.standInItem()])
        #expect(fixture.assignment[fixture.standIn] == .visible)
    }

    @Test("The mirror: Item-0 in Hidden, PA unassigned and walked. PA takes Hidden at Item-0's slot; the bar doesn't change")
    func mirrorTakesTheSlot() async throws {
        let bundle = StandInMergeFixture.bundle
        let fixture = try StandInMergeFixture(
            suites,
            saved: ["hidden": ["com.example.x:X", "\(bundle):Item-0", "com.example.y:Y"]],
            retained: [StandInMergeFixture.titled("Item-0")]
        )
        await fixture.pass([StandInMergeFixture.titled()])
        #expect(fixture.hider.hidden.contains(bundle))
        await fixture.pass([StandInMergeFixture.titled()])
        #expect(fixture.assignment[fixture.titled] == .hidden)
        #expect(fixture.assignment[fixture.standIn] == nil)
        #expect(fixture.controller.sectionItemOrder[.hidden] == ["com.example.x:X", fixture.titled, "com.example.y:Y"])
        #expect(fixture.hider.hidden.contains(bundle), "hidden before and after")
    }

    @Test("A key not yet written: no merge while the table has none for the app, then two passes once it has, and it merges")
    func waitsForTheKey() async throws {
        let fixture = try StandInMergeFixture(suites)
        fixture.table = StandInMergeFixture.table([])
        await fixture.passes(3)
        #expect(fixture.assignment[fixture.standIn] == .visible)
        fixture.table = StandInMergeFixture.table(["status:\(fixture.bundle)::PA"])
        await fixture.pass([StandInMergeFixture.titled()])
        #expect(fixture.assignment[fixture.standIn] == .visible, "the first pass with the key")
        await fixture.pass([StandInMergeFixture.titled()])
        #expect(fixture.assignment == [fixture.titled: .hidden])
    }

    // MARK: Refusals

    /// One condition of the proof changed; everything else holds.
    enum Refusal: String, CaseIterable, CustomTestStringConvertible {
        case realUnnamedSecondItem, autosaveNamedSecondItem, secondLocation, twoProcesses, twoEntries, staleRead, otherDisplay
        case noSnapshot, noTable, appleBundle, ownApp, multilineApp, otherDeadKey, standInNotGeneric, titledGeneric, twoWalkedItems
        case noDisplay

        var testDescription: String { rawValue }
    }

    @Test("Each refusal leaves the record, the snapshot and the plan alone", arguments: Refusal.allCases)
    func refuses(_ refusal: Refusal) async throws {
        let fixture = try refusing(refusal)
        let before = fixture.assignment
        await fixture.passes(3, walking: walked(for: refusal, fixture))
        #expect(fixture.assignment == before)
        #expect(fixture.laneEntries == 0)
        #expect(!fixture.hider.hidden.contains(fixture.bundle))
    }

    private func refusing(_ refusal: Refusal) throws -> StandInMergeFixture {
        let bundle = StandInMergeFixture.bundle
        switch refusal {
        case .appleBundle: return try StandInMergeFixture(suites, bundle: "com.apple.gatefixture")
        case .ownApp: return try StandInMergeFixture(suites, bundle: "com.example.rebrabfixture", own: ["com.example.rebrabfixture"])
        case .multilineApp: return try StandInMergeFixture(suites, bundle: "com.microsoft.OneDrive")
        case .otherDeadKey:
            // #30's rule: an app with another dead key is left alone.
            return try StandInMergeFixture(suites, saved: ["visible": ["\(bundle):Item-0", "\(bundle):Old"], "hidden": ["\(bundle):PA"]])
        case .standInNotGeneric: return try StandInMergeFixture(suites, saved: ["visible": ["\(bundle):Old"], "hidden": ["\(bundle):PA"]])
        case .titledGeneric: return try StandInMergeFixture(suites, saved: ["visible": ["\(bundle):Item-0"], "hidden": ["\(bundle):Item-1"]])
        default: break
        }
        let fixture = try StandInMergeFixture(suites)
        switch refusal {
        case .realUnnamedSecondItem: fixture.table = StandInMergeFixture.table(["status:\(bundle)::PA", "status:\(bundle)::Item-1"])
        // The wrong merge the name-based proof made: a real second item with an autosave name, not drawn this pass.
        case .autosaveNamedSecondItem: fixture.table = StandInMergeFixture.table(["status:\(bundle)::PA", "status:\(bundle)::rec"])
        case .secondLocation: fixture.table = StandInMergeFixture.table(["status:\(bundle)::PA", "status:Gate::Item-0"])
        case .twoProcesses:
            fixture.running = RunningApplicationSnapshot(
                processIDs: [StandInMergeFixture.pid, 42], bundleIdentifiers: [bundle], bundleIdentifiersByPID: [StandInMergeFixture.pid: bundle, 42: bundle]
            )
        case .twoEntries:
            fixture.snapshot = StandInMergeFixture.snapshot([StandInMergeFixture.entry(), StandInMergeFixture.entry(x: 700, index: 1)])
        case .staleRead: fixture.takenAt = fixture.now - .seconds(2)
        case .otherDisplay: fixture.displayID = 2
        case .noDisplay: fixture.displayID = nil
        case .noSnapshot: fixture.snapshot = nil
        case .noTable: fixture.table = nil
        default: break
        }
        return fixture
    }

    private func walked(for refusal: Refusal, _ fixture: StandInMergeFixture) -> [MenuBarItem] {
        switch refusal {
        case .titledGeneric: [StandInMergeFixture.titled("Item-1", bundle: fixture.bundle)]
        case .twoWalkedItems: [StandInMergeFixture.titled(bundle: fixture.bundle), StandInMergeFixture.titled("PB", bundle: fixture.bundle, x: 700)]
        default: [StandInMergeFixture.titled(bundle: fixture.bundle)]
        }
    }

    @Test("Folded, with another app drawn at the shared executable-name location: an identity conflict, so nothing")
    func identityConflictRefuses() async throws {
        let fixture = try StandInMergeFixture(suites)
        fixture.snapshot = StandInMergeFixture.snapshot([
            StandInMergeFixture.entry(x: 960, path: nil, executable: "Tool"),
            StandInMergeFixture.entry(bundle: "com.example.other", pid: 77, x: 700, index: 1, path: nil, executable: "Tool"),
        ], folded: true)
        fixture.table = StandInMergeFixture.table(["status:Tool::PA"])
        await fixture.passes(3, walking: [StandInMergeFixture.standInItem()])
        #expect(fixture.assignment[fixture.standIn] == .visible)
        #expect(fixture.laneEntries == 0)
    }

    @Test("A candidate in one pass only: proven, unproven, proven is no merge; one more proven pass merges")
    func onePassIsNotEnough() async throws {
        let fixture = try StandInMergeFixture(suites)
        await fixture.pass([StandInMergeFixture.titled()])
        await fixture.pass([])
        await fixture.pass([StandInMergeFixture.titled()])
        #expect(fixture.assignment[fixture.standIn] == .visible)
        await fixture.pass([StandInMergeFixture.titled()])
        #expect(fixture.assignment == [fixture.titled: .hidden])
    }

    @Test("Another app with a real untitled item beside a titled one, both drawn: nothing, and the app stays shown")
    func bothLiveItemsStaySplit() async throws {
        let fixture = try StandInMergeFixture(suites)
        fixture.snapshot = StandInMergeFixture.snapshot([StandInMergeFixture.entry(), StandInMergeFixture.entry(x: 700, index: 1)])
        fixture.table = StandInMergeFixture.table(["status:\(fixture.bundle)::PA", "status:\(fixture.bundle)::Item-1"])
        await fixture.passes(3, walking: [StandInMergeFixture.titled(), StandInMergeFixture.titled("Item-0", x: 700)])
        #expect(fixture.assignment[fixture.standIn] == .visible)
        #expect(!fixture.hider.hidden.contains(fixture.bundle))
    }
}
