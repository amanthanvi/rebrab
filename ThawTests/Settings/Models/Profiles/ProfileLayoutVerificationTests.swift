//
//  ProfileLayoutVerificationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControlCore
import Testing
@testable import Thaw

struct ProfileLayoutVerificationTests {
    private typealias Verification = ProfileLayoutVerification

    private let expected = Verification.Expected(
        displayID: 17, sections: ["alpha": "visible", "other": "hidden"],
        tableOrder: [["alpha-key", "beta-key"]], drawnOrder: [["alpha", "beta"]],
        hiddenOwners: ["AlphaOwner": false, "OtherOwner": true], limits: [.macOSOverflow]
    )

    @Test("A trustworthy match needs no writes, and the readable settle can confirm a late match")
    func acceptsAReadOnlyMatch() {
        let matched = sample()
        let unsettled = sample(steady: false, positions: ["alpha-key": 40, "beta-key": 60])
        #expect(Verification.verdict(for: expected, first: matched, afterSettle: nil) == .applied(limits: [.macOSOverflow]))
        #expect(Verification.verdict(for: expected, first: unsettled, afterSettle: matched) == .applied(limits: [.macOSOverflow]))
    }

    @Test("A first mismatch or an incomplete reflow stays unverified")
    func doesNotTreatMissingOrTransientEvidenceAsFailure() {
        let moved = sample(positions: ["alpha-key": 40, "beta-key": 60])
        let clockOnly = sample(positions: [:], drawn: ["Clock"])
        let differentDisplay = sample(display: 18)
        let verdict = ProfileApplyResult.LayoutVerdict.unverified(limits: [.macOSOverflow])
        #expect(Verification.verdict(for: expected, first: moved, afterSettle: nil) == verdict)
        #expect(Verification.verdict(for: expected, first: moved, afterSettle: clockOnly) == verdict)
        #expect(Verification.verdict(for: expected, first: moved, afterSettle: differentDisplay) == verdict)
        #expect(Verification.verdict(for: expected, first: nil, afterSettle: nil) == verdict)
    }

    @Test("Stable mismatches fail for either hiding direction and for an unapplied item order")
    func checksOrderAndBothHidingDirections() {
        let wrongTable = sample(positions: ["alpha-key": 50, "beta-key": 50])
        let wrongDrawn = sample(drawn: ["beta", "alpha"])
        let wrongShow = sample(hidden: ["AlphaOwner": true, "OtherOwner": true])
        let wrongHide = sample(hidden: ["AlphaOwner": false, "OtherOwner": false])
        let wrongSection = sample(sections: ["alpha": "hidden", "other": "hidden"])
        for wrong in [wrongTable, wrongDrawn, wrongShow, wrongHide, wrongSection] {
            #expect(Verification.verdict(for: expected, first: wrong, afterSettle: wrong) == .failed(.arrangementMismatch, limits: [.macOSOverflow]))
        }
        #expect(Verification.verdict(for: expected, first: wrongShow, afterSettle: wrongHide) == .unverified(limits: [.macOSOverflow]))
    }

    @Test("A proved hiding mismatch stands on its own when order is incomplete and stays unknown before the plan is in force")
    func hidingMismatchNeedsThePlanInForce() {
        let wrongButPending = sample(drawn: ["beta"], hidden: ["AlphaOwner": true, "OtherOwner": true], hidingPlanCoversAttempt: false)
        let wrongAfterHiding = sample(drawn: ["beta"], hidden: ["AlphaOwner": true, "OtherOwner": true])
        #expect(Verification.verdict(for: expected, first: wrongButPending, afterSettle: wrongButPending) == .unverified(limits: [.macOSOverflow]))
        #expect(Verification.verdict(for: expected, first: wrongAfterHiding, afterSettle: wrongAfterHiding) == .failed(.arrangementMismatch, limits: [.macOSOverflow]))
    }

    @MainActor
    @Test("Required refused writes are proved by the ledger, while exclusions or a later write discharge them")
    func aProvedRefusalCannotBecomeASuccess() {
        let key = ItemKey("alpha-key")
        let change = PositionChange(key: key, from: 20, to: 40)
        // The writer's own refusals are checked in ProfileLayoutLedgerTests; this one keeps the discharge rules.
        let refused = OrderWriteOutcome(disposition: .refused, operation: .orderItems(count: 1), planned: [change])
        let report = LayoutApplyReport()
        report.noteOutcome(refused)
        let required = report.refusedRequiredOrder(in: [key])
        #expect(Verification.verdict(for: expected, first: nil, afterSettle: nil, requiredRefusalProved: required)
            == .failed(.requiredWriteRefused, limits: [.macOSOverflow]))
        report.noteOutcome(OrderWriteOutcome(disposition: .committed, committed: [change], possiblyTouched: [change]))
        #expect(!report.refusedRequiredOrder(in: [key]))
        report.noteExclusion(.testingWriteScope, scope: .key(key))
        report.noteOutcome(refused)
        #expect(!report.refusedRequiredOrder(in: [key]))
    }

    private func sample(
        display: UInt32 = 17,
        steady: Bool = true,
        sections: [String: String] = ["alpha": "visible", "other": "hidden"],
        positions: [String: Double] = ["alpha-key": 60, "beta-key": 40],
        drawn: [String] = ["alpha", "beta"],
        hidden: [String: Bool] = ["AlphaOwner": false, "OtherOwner": true],
        hidingPlanCoversAttempt: Bool = true
    ) -> Verification.Sample {
        Verification.Sample(displayID: display, steady: steady, sections: sections, positions: positions, drawnItems: drawn, hiddenOwners: hidden, hidingPlanCoversAttempt: hidingPlanCoversAttempt)
    }
}
