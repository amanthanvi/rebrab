//
//  OffEndZenComposeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// A17: after End, or Off then On, a sender whose grant was ended gets MB-REV-016b's no-dialog refusal during Zen, and a
/// shortcut can still be given fresh consent outside Zen while the switch is off, which turning it on keeps (#414, #415).
@MainActor
@Suite("Off and End compose with Zen and fresh Intents (A17)", .serialized, .scratchDefaults)
struct OffEndZenComposeTests {
    private let appState = AppState()

    init() {
        var cache = MenuBarItemCache(displayID: listingDisplay)
        cache[.visible] = [listingTile("a", x: 100)]
        appState.itemManager.itemCache = cache
    }

    private static let revocations: [(String, @MainActor (PrivacyStores) throws -> Void)] = [
        ("End while On", { try $0.commit(.endAccess) }),
        ("Off then On", { stores in
            try stores.commit(.setSwitch(on: false))
            try stores.commit(.setSwitch(on: true))
        }),
    ]

    @Test("A revoked sender asks again outside Zen, and gets no dialog during it, on all four routes")
    func revokedGrantMeetsZenWithoutADialog() throws {
        for (name, revoke) in Self.revocations {
            for request in PrivacyRequests.deputyRoutes {
                let stores = PrivacyStores()
                Defaults.set(true, forKey: .settingsURIEnabled)
                let stranger = PrivacyRequests.stranger()
                // A real grant, given through the dialog, then ended.
                var asked = 0
                let consent = stores.consentContext { _, _ in
                    asked += 1
                    return true
                }
                var dispatched = 0
                _ = PrivacyRequests.admitAndDispatch(PrivacyRequests.activate, stranger, stores: stores, consent: consent, dispatched: &dispatched)
                #expect(stores.grants.allows(stranger, .press))
                try revoke(stores)
                #expect(stores.grants.count == 0 && SettingsURIHandler.isEnabled(), "\(name): the switch admits the URL")
                stores.clock.advance(400)
                #expect(stores.gate.evaluate(sender: stranger) == .raise, "\(name): no cooldown masks the Zen branch")

                let inZen = PrivacyRequests.admitAndDispatch(
                    request, stranger, stores: stores, consent: consent, isZenModeActive: { true }, dispatched: &dispatched
                )
                #expect(inZen.stopCode == .zenActive, "\(name) \(request.route)")
                #expect(asked == 1, "\(name) \(request.route): no dialog in Zen")
                #expect(dispatched == 1)
            }
        }
    }

    @Test("A kept grant from before Zen still reads, and a built-in sender still runs, during Zen")
    func keptAndBuiltInControls() throws {
        let stores = PrivacyStores()
        let kept = PrivacyRequests.stranger("kept")
        stores.grants.give(kept, .read)
        let read = SettingsURIHandler.admit(
            forDispatch: PrivacyRequests.listItems, identity: kept, builtInTrust: { _ in false }, ownBundleID: PrivacyRequests.own,
            isZenModeActive: { true }, deputyGrants: stores.grants, consent: stores.consentContext { _, _ in
                Issue.record("asked")
                return false
            }
        )
        #expect(read.runs)
        let builtIn = SettingsURIHandler.admit(
            forDispatch: PrivacyRequests.proxyPress, identity: PrivacyRequests.stranger("partner"), builtInTrust: { _ in true },
            ownBundleID: PrivacyRequests.own, isZenModeActive: { true }, deputyGrants: stores.grants,
            consent: stores.consentContext { _, _ in false }
        )
        #expect(builtIn.runs)
    }

    @Test("Fresh Intent consent outside Zen is given while Off through List Menu Bar Items, and On keeps it; Zen asks nothing")
    func freshIntentWhileOff() throws {
        let session = try #require(SettingsURIApprovalGate.ownAuditSession)
        let stores = PrivacyStores()
        let gate = SettingsURIApprovalGateTests.gate(stores.clock, session: session)
        Defaults.set(true, forKey: .settingsURIEnabled)
        try stores.commit(.setSwitch(on: false))
        var runs = 0
        let run: IntentDeputy.DialogRunner = { _, _, _ in
            runs += 1
            return .allow
        }
        let listed = try ThawIntentError.$trustOverride.withValue(true) {
            try withIntentAppStateNow(appState) {
                try ListMenuBarItemsIntent.list(only: nil, gate: gate, grants: stores.grants, session: .open, run: run)
            }
        }
        #expect(!listed.isEmpty && runs == 1)
        #expect(stores.grants.allowsIntents(.read))
        try stores.commit(.setSwitch(on: true))
        #expect(stores.grants.allowsIntents(.read))

        // In Zen, with the yes ended, nothing is asked, though the gate would allow a dialog by now.
        try stores.commit(.endAccess)
        stores.clock.advance(400)
        appState.menuBarManager.isZenModeActive = true
        defer { appState.menuBarManager.isZenModeActive = false }
        #expect(throws: ThawIntentError.zenModeIsOn) {
            try ThawIntentError.$trustOverride.withValue(true) {
                try withIntentAppStateNow(appState) {
                    try ListMenuBarItemsIntent.list(only: nil, gate: gate, grants: stores.grants, session: .open, run: run)
                }
            }
        }
        #expect(runs == 1)
    }
}
