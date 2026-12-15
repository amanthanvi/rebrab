//
//  IntentDeliveryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// A04, the Shortcuts path after its dialog: List Menu Bar Items reads from the run loop and resumes behind whatever is
/// already on the main queue. An End or Off that commits there keeps the items from Shortcuts, as a URL delivery is
/// checked; and whatever the read throws reaches Shortcuts unchanged (#414, review R463r2).
@MainActor
@Suite("List Menu Bar Items hands over only what Menu Bar Access still covers (A04)", .serialized, .scratchDefaults)
struct IntentDeliveryTests {
    @Test("An End that commits after the read, before perform resumes, keeps the items from Shortcuts")
    func endBeforeResumeWithholdsTheItems() async throws {
        let stores = PrivacyStores()
        stores.grants.giveIntents(.read)
        let grants = stores.grants
        await #expect(throws: ThawIntentError.allowAtTheMac) {
            try await ListMenuBarItemsIntent.listFromRunLoop(grants: grants) {
                let listing = ListMenuBarItemsIntent.Listing(entities: [], epoch: grants.epoch)
                // Settings' End reaches the main queue ahead of perform's own resumption, as a link frame read meanwhile does.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { _ = try? stores.commit(.endAccess) }
                }
                return listing
            }
        }
        #expect(!grants.allowsIntents(.read), "the End committed")

        // With nothing in between, the read is handed over.
        grants.giveIntents(.read)
        let delivered = try await ListMenuBarItemsIntent.listFromRunLoop(grants: grants) {
            ListMenuBarItemsIntent.Listing(entities: [], epoch: grants.epoch)
        }
        #expect(delivered.isEmpty)
    }

    @Test("What the read throws reaches Shortcuts unchanged")
    func readErrorsCrossTheRunLoop() async {
        await #expect(throws: ThawIntentError.allowAtTheMac) {
            try await IntentDeputy.onRunLoop { throw ThawIntentError.allowAtTheMac }
        }
        await #expect(throws: ThawIntentError.zenModeIsOn) {
            try await ListMenuBarItemsIntent.listFromRunLoop { throw ThawIntentError.zenModeIsOn }
        }
    }
}
