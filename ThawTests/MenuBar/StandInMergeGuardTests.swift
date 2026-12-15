//
//  StandInMergeGuardTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// #296: when the stand-in merge waits, and what runs around it. Each guard holds the merge off over passes that prove
/// the pair, and the merge runs at the first pass after the guard clears. The new-icon follower sees T's first listing
/// while S is still recorded, and a profile apply never merges in its own commit.
@MainActor
@Suite("The stand-in merge waits for edits, applies, swaps, reveals and drags (#296)")
struct StandInMergeGuardTests {
    private let suites = ScratchSuites(prefix: "StandInMergeGuardTests")

    enum Guard: String, CaseIterable, CustomTestStringConvertible {
        case authoredOrderPending, orderApplyPending, layoutApplying, swap, reveal, present, drag, laneBusy, laneRefused, menuOpen

        var testDescription: String { rawValue }
    }

    @Test("Each guard holds the merge off, and it runs once the guard clears", arguments: Guard.allCases)
    func guardHoldsThenClears(_ gate: Guard) async throws {
        let fixture = try StandInMergeFixture(suites)
        set(gate, true, on: fixture)
        await fixture.passes(3)
        #expect(fixture.assignment[fixture.standIn] == .visible, "held off by \(gate)")
        set(gate, false, on: fixture)
        await fixture.pass([StandInMergeFixture.titled()])
        #expect(fixture.assignment == [fixture.titled: .hidden])
    }

    private func set(_ gate: Guard, _ on: Bool, on fixture: StandInMergeFixture) {
        let controller = fixture.controller
        switch gate {
        case .authoredOrderPending:
            // A clock that stands still, so the edit stays inside its bridge however long the passes take.
            let start = ContinuousClock.now
            controller.listing.now = { start }
            controller.listing.visibleEditAt = on ? start : nil
        case .orderApplyPending: fixture.context.isOrderApplyPending = on
        case .layoutApplying: fixture.gates.layoutApplying = on
        case .swap: fixture.gates.swapInProgress = on
        case .drag: fixture.gates.dragging = on
        case .laneBusy: fixture.gates.laneBusy = on
        case .laneRefused: fixture.laneRefused = on
        case .menuOpen: fixture.context.openMenus = on ? [fixture.titled] : []
        case .reveal:
            if on { controller.show(.hidden, reconcileBoundary: false, synchronizeOrder: false) } else { controller.hideRevealedSections() }
        case .present:
            if on { controller.revealItemTemporarily(fixture.titled) } else { controller.concealTemporarilyRevealedItem(fixture.titled) }
        }
    }

    @Test("A swap's own commit (a profile apply of the swapped mirror) never merges, nor do later passes while the swap is on; once it's off, the next pass merges")
    func swapCommitNeverMerges() async throws {
        let bundle = StandInMergeFixture.bundle
        let fixture = try StandInMergeFixture(suites, saved: ["hidden": ["\(bundle):Item-0"]])
        await fixture.pass([])
        fixture.gates.swapInProgress = true
        // The swap trades Hidden into Visible through applyProfileLayout; PA is then drawn and walked.
        fixture.controller.applyProfileLayout(itemSectionMap: ["\(bundle):Item-0": "visible"], itemOrder: ["visible": ["\(bundle):Item-0"]])
        await fixture.controller.applyNow()
        #expect(fixture.assignment == [fixture.standIn: .visible])
        await fixture.passes(3)
        #expect(fixture.assignment == [fixture.standIn: .visible])
        fixture.gates.swapInProgress = false
        await fixture.pass([StandInMergeFixture.titled()])
        #expect(fixture.assignment == [fixture.titled: .visible])
    }

    @Test("A profile captured while the app was folded holds Item-0 and PA: its apply shows the app until the lane merges, then the app hides")
    func profileApplyIsATransient() async throws {
        let bundle = StandInMergeFixture.bundle
        let fixture = try StandInMergeFixture(suites, saved: ["hidden": ["\(bundle):PA"]])
        fixture.context.liveItems = [StandInMergeFixture.titled()]
        await fixture.pass([StandInMergeFixture.titled()])
        #expect(fixture.hider.hidden.contains(bundle))
        fixture.controller.applyProfileLayout(
            itemSectionMap: ["\(bundle):Item-0": "visible", "\(bundle):PA": "hidden"],
            itemOrder: ["visible": ["\(bundle):Item-0"], "hidden": ["\(bundle):PA"]]
        )
        await fixture.controller.applyNow()
        #expect(fixture.assignment[fixture.standIn] == .visible, "never merged in the profile's own commit")
        #expect(!fixture.hider.hidden.contains(bundle), "the transient: the split app is shown")
        await fixture.passes(2)
        #expect(fixture.assignment == [fixture.titled: .hidden])
        #expect(fixture.hider.hidden.contains(bundle))
    }

    @Test("The follower: PA's first listing while Item-0 is hidden joins PA to Hidden; the next pass merges Item-0 away, with no New Items placement")
    func followerSeesTheStandIn() async throws {
        let bundle = StandInMergeFixture.bundle
        let fixture = try StandInMergeFixture(suites, saved: ["hidden": ["\(bundle):Item-0"]])
        let controller = fixture.controller
        var arrivals = try #require(NewIconArrivals.baseline(current: ["com.example.b:B"], known: [], saved: []))
        await fixture.pass([StandInMergeFixture.titled()])
        let saved = Array(controller.sectionItemOrder.values.joined())
        let placements = arrivals.placements(
            current: ["com.example.b:B", fixture.titled],
            saved: saved,
            authored: controller.authoredSection(for:),
            newItemsSection: .visible,
            placesNewAppsInVisible: true
        )
        #expect(placements == [NewIconArrivals.Placement(identifier: fixture.titled, section: .hidden, isNewApp: false)])
        for placement in placements {
            controller.setSection(placement.section, identifier: placement.identifier)
        }
        await fixture.pass([StandInMergeFixture.titled()])
        #expect(fixture.assignment == [fixture.titled: .hidden])
        #expect(fixture.hider.hidden.contains(bundle))
    }

    /// The live app's lane guard reads the repair ledger, which lists the merge itself once it has entered the lane, and
    /// `commitStandInMerge` checks the guards again there. Counting its own run as busy would hold every live merge off.
    @Test("The live lane guard counts other repair work, not the merge's own run in the lane")
    func liveLaneGuardIgnoresTheMergesOwnRun() async throws {
        let repairs = RepairOrchestrator()
        repairs.request(.standInMerge, cause: .standInProven)
        let hold = try #require(await repairs.enter(.standInMerge, priority: .user))
        #expect(repairs.ledger.isRunning(.standInMerge))
        #expect(!StandInMergeEnvironment.otherWorkRunning(repairs.ledger), "the merge in the lane isn't held off by itself")
        repairs.leave(hold)
        var ledger = RepairLedger()
        _ = ledger.begin(.driftCorrection)
        #expect(StandInMergeEnvironment.otherWorkRunning(ledger), "another work item's run holds the merge off")
    }
}
