//
//  TestingScopeReplayBackoffTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
@_spi(Testing) import MenuBarControlCore
import Testing
@testable import Thaw

/// Inside a replay's backoff, an unconfirmed intent decides whether a reservation starts a pass. Under a Debug write scope that
/// intent counts only for an app the scope names: one for the real app (journaled by another build) starts nothing.
@MainActor
@Suite("A Debug write scope decides which unconfirmed intents restart a replay inside its backoff", .serialized, .scratchDefaults)
struct TestingScopeReplayBackoffTests {
    private func journalIntents(_ fixture: TestingScopeRig, _ mechanism: MenuBarMechanism, for bundleIDs: [String]) throws {
        try mechanism.control.journal.update {
            $0.removeTracked(keys: [fixture.inside, fixture.outside])
            for bundleID in bundleIDs { $0.beginTrackedWrite(bundleID: bundleID, previous: false, intended: true) }
        }
    }

    /// Replay pending inside a fresh backoff with the inputs unchanged, so only an owed intent can start a pass.
    private func pauseInsideBackoff(_ mechanism: MenuBarMechanism) {
        mechanism.leftoverReplay.pending = true
        mechanism.leftoverReplay.retryNotBefore = .now + .seconds(60)
        mechanism.leftoverReplay.pausedInputs = LeftoverReplayInputs(mode: .perApp, kept: [])
    }

    @Test("Inside the backoff an unscoped app's intent starts no pass under a scope, and a scoped app's does")
    func backoffReservationIsScoped() async throws {
        let fixture = try TestingScopeRig()
        defer { fixture.cleanUp() }
        let mechanism = fixture.rig.makeMechanism()
        try journalIntents(fixture, mechanism, for: [fixture.outside])
        try fixture.setList([fixture.inside: false, fixture.outside: false])

        TestingWriteScope.$locations.withValue(fixture.scope) {
            pauseInsideBackoff(mechanism)
            #expect(mechanism.reservePendingLeftoverReplay(keeping: { [] }) == nil, "the real app's intent isn't owed under the scope")
            #expect(mechanism.leftoverReplay.task == nil)
        }
        #expect(try fixture.entry(mechanism, fixture.outside)?.unconfirmedWrite != nil, "its intent is kept")

        // The control: an intent for the scoped app is owed, so the same reservation starts a pass that resolves it.
        try journalIntents(fixture, mechanism, for: [fixture.inside])
        let ran = TestingWriteScope.$locations.withValue(fixture.scope) { () -> Task<String?, Never>? in
            pauseInsideBackoff(mechanism)
            return mechanism.reservePendingLeftoverReplay(keeping: { [] })
        }
        #expect(ran != nil, "the scoped app's intent is owed")
        _ = await ran?.value
        #expect(try fixture.entry(mechanism, fixture.inside) == nil)
    }
}
