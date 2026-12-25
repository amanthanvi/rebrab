//
//  LateAllowZenTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// A09: an ordinary Allow given after Zen Mode began, with End processed while it waited, still saves the approval, but
/// the plain reveal it asked for is turned away at the handoff (#414, MB-REV-016).
@MainActor
@Suite("A late ordinary Allow keeps consent but Zen refuses the plain reveal (A09)", .serialized, .scratchDefaults)
struct LateAllowZenTests {
    @Test("Zen and End during the dialog: the approval is written, the reveal never runs")
    func lateOrdinaryAllowKeepsConsentButZenRefusesPlainReveal() throws {
        let stores = PrivacyStores()
        Defaults.set(true, forKey: .settingsURIEnabled)
        let stranger = PrivacyRequests.stranger()
        var zen = false
        var dispatched = 0
        let admission = PrivacyRequests.admitAndDispatch(
            PrivacyRequests.plainReveal, stranger, stores: stores,
            consent: stores.consentContext { _, shouldClose in
                zen = true
                _ = try? stores.commit(.endAccess)
                #expect(!shouldClose(), "neither Zen nor End withdraws ordinary consent")
                return true
            },
            isZenModeActive: { zen }, dispatched: &dispatched
        )
        #expect(admission.stopCode == .zenActive)
        #expect(dispatched == 0)
        #expect(SettingsURIHandler.isWhitelisted(sender: stranger, builtInTrust: { _ in false }), "the Allow was saved")
    }

    @Test("Outside Zen the same Allow reveals; in Zen a hold still registers, kept for when Zen ends")
    func controls() throws {
        let stores = PrivacyStores()
        Defaults.set(true, forKey: .settingsURIEnabled)
        var dispatched = 0
        let reveal = PrivacyRequests.admitAndDispatch(
            PrivacyRequests.plainReveal, PrivacyRequests.stranger(), stores: stores,
            consent: stores.consentContext { _, _ in true }, dispatched: &dispatched
        )
        #expect(reveal.runs && dispatched == 1)

        stores.clock.advance(by: .seconds(400))
        let hold = PrivacyRequests.admitAndDispatch(
            PrivacyRequests.sectionHold, PrivacyRequests.stranger("hold"), stores: stores,
            consent: stores.consentContext { _, _ in true }, isZenModeActive: { true }, dispatched: &dispatched
        )
        #expect(hold.runs && dispatched == 2)
    }
}
