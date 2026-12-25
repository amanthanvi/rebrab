//
//  UntitledOrderDriftTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarModel
import Testing
@testable import Thaw

/// #309, Opus F14: an app's untitled items swap walk names with nothing moved (an item gained or lost a title, or the app
/// changed its items), so drift correction doesn't judge their order, and never moves them to match their names.
@MainActor
@Suite("Drift correction doesn't judge an app's untitled order (#309)")
struct UntitledOrderDriftTests {
    private let display = [CGRect(x: 0, y: 0, width: 1728, height: 1117)]

    @Test("A walk-name swap with unchanged table keys isn't drift; the titled neighbours are still judged")
    func walkNameSwapIsNotDrift() throws {
        let before = [
            DriftWorld.walked("Item-0", x: 1000), DriftWorld.walked("Item-1", x: 1040),
            DriftWorld.walked("T1", x: 1080, bundle: "com.example.t1"), DriftWorld.walked("T2", x: 1120, bundle: "com.example.t2"),
        ]
        let recorded = before.map(\.uniqueIdentifier)
        let swapped = [
            DriftWorld.walked("Item-1", x: 1000), DriftWorld.walked("Item-0", x: 1040),
            DriftWorld.walked("T1", x: 1080, bundle: "com.example.t1"), DriftWorld.walked("T2", x: 1120, bundle: "com.example.t2"),
        ]
        var baseline = DriftCorrection.Baseline()
        #expect(try baseline.observe(#require(DriftCorrection.look(of: before, recorded: recorded, displays: display)), recorded: recorded) == nil)
        #expect(baseline.hasAgreed, "the titled items agree")
        #expect(try baseline.observe(#require(DriftCorrection.look(of: swapped, recorded: recorded, displays: display)), recorded: recorded) == nil)
        let look = try #require(DriftCorrection.look(of: swapped, recorded: recorded, displays: display))
        #expect(look.members == [recorded[2], recorded[3]], "only the titled items are members")
        #expect(!look.sequence.contains(recorded[0]) && !look.sequence.contains(recorded[1]))
        // The titled items are still judged: swapping them is drift.
        let titledSwapped = [before[0], before[1], DriftWorld.walked("T2", x: 1080, bundle: "com.example.t2"), DriftWorld.walked("T1", x: 1120, bundle: "com.example.t1")]
        #expect(try baseline.observe(#require(DriftCorrection.look(of: titledSwapped, recorded: recorded, displays: display)), recorded: recorded) != nil)
    }

    @Test("An app with one untitled item is judged as before; only apps with two or more are refused, Apple's never")
    func oneUntitledItemIsJudged() {
        let app = DriftWorld.bundle
        let one = [DriftWorld.walked("Item-0", x: 1000), DriftWorld.walked("Meter", x: 1040)]
        #expect(DriftCorrection.untitledSiblings(one).isEmpty)
        let two = [DriftWorld.walked("Item-0", x: 1000), DriftWorld.walked("Item-1", x: 1040), DriftWorld.walked("Item-0", x: 1080, bundle: "com.example.t1")]
        #expect(DriftCorrection.untitledSiblings(two) == [app: [two[0].canonicalIdentifier, two[1].canonicalIdentifier]])
    }
}
