//
//  UntitledOrderDriftTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// #309, Opus F14: an app's untitled items swap walk names with nothing moved (an item gained or lost a title, or the app
/// changed its items), so drift correction doesn't judge their order, and never moves them to match their names.
@MainActor
@Suite("Drift correction doesn't judge an app's untitled order (#309)")
struct UntitledOrderDriftTests {
    private let display = [CGRect(x: 0, y: 0, width: 1728, height: 1117)]

    private func item(_ bundle: String, _ title: String, x: CGFloat) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(bundle), title: title, instanceIndex: 0),
            windowID: CGWindowID(x) + 1, ownerPID: 100_320, sourcePID: 100_320,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: title, isOnScreen: true
        )
    }

    @Test("A walk-name swap with unchanged table keys isn't drift; the titled neighbours are still judged")
    func walkNameSwapIsNotDrift() throws {
        let app = DriftWorld.bundle
        let recorded = [item(app, "Item-0", x: 1000), item(app, "Item-1", x: 1040), item("com.example.t1", "T1", x: 1080), item("com.example.t2", "T2", x: 1120)]
            .map(\.uniqueIdentifier)
        let before = [item(app, "Item-0", x: 1000), item(app, "Item-1", x: 1040), item("com.example.t1", "T1", x: 1080), item("com.example.t2", "T2", x: 1120)]
        let swapped = [item(app, "Item-1", x: 1000), item(app, "Item-0", x: 1040), item("com.example.t1", "T1", x: 1080), item("com.example.t2", "T2", x: 1120)]
        var baseline = DriftCorrection.Baseline()
        #expect(try baseline.observe(#require(DriftCorrection.look(of: before, recorded: recorded, displays: display)), recorded: recorded) == nil)
        #expect(baseline.hasAgreed, "the titled items agree")
        #expect(try baseline.observe(#require(DriftCorrection.look(of: swapped, recorded: recorded, displays: display)), recorded: recorded) == nil)
        let look = try #require(DriftCorrection.look(of: swapped, recorded: recorded, displays: display))
        #expect(look.members == [recorded[2], recorded[3]], "only the titled items are members")
        #expect(!look.sequence.contains(recorded[0]) && !look.sequence.contains(recorded[1]))
        // The titled items are still judged: swapping them is drift.
        let titledSwapped = [before[0], before[1], item("com.example.t2", "T2", x: 1080), item("com.example.t1", "T1", x: 1120)]
        #expect(try baseline.observe(#require(DriftCorrection.look(of: titledSwapped, recorded: recorded, displays: display)), recorded: recorded) != nil)
    }

    @Test("An app with one untitled item is judged as before; only apps with two or more are refused, Apple's never")
    func oneUntitledItemIsJudged() {
        let app = DriftWorld.bundle
        let one = [item(app, "Item-0", x: 1000), item(app, "Meter", x: 1040)]
        #expect(DriftCorrection.untitledSiblings(one).isEmpty)
        let two = [item(app, "Item-0", x: 1000), item(app, "Item-1", x: 1040), item("com.example.t1", "Item-0", x: 1080)]
        #expect(DriftCorrection.untitledSiblings(two) == [app: [two[0].canonicalIdentifier, two[1].canonicalIdentifier]])
    }
}
