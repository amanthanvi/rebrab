//
//  OrdinaryConsentFenceTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// A06: turning the switch off, or Reset, withdraws an ordinary approval dialog that is up, even when the switch is back
/// on by the time it is answered: its Allow writes no row or pin, and no route registers (#414).
@MainActor
@Suite("Off and Reset fence ordinary .authorize and the registering routes (A06)", .serialized, .scratchDefaults)
struct OrdinaryConsentFenceTests {
    typealias Link = ApprovalsSettingsLink

    private static let fences: [(String, @MainActor (PrivacyStores) throws -> Void)] = [
        ("Off then On", { stores in
            try stores.commit(.setSwitch(on: false))
            try stores.commit(.setSwitch(on: true))
        }),
        ("Reset then On", { stores in
            try AppSettings().resetAllowedApps(approvals: stores.context())
            try stores.commit(.setSwitch(on: true))
        }),
    ]

    @Test("An Allow given across Off or Reset writes nothing and registers nothing, with the switch on again")
    func offAndResetFenceOrdinaryAuthorizeAndRegisteringRoutes() throws {
        for (name, fence) in Self.fences {
            for request in [PrivacyRequests.authorize] + PrivacyRequests.registering {
                let stores = PrivacyStores()
                Defaults.set(true, forKey: .settingsURIEnabled)
                let stranger = PrivacyRequests.stranger()
                var writes = 0
                let consent = stores.consentContext(write: { value, key in
                    writes += 1
                    Defaults.set(value, forKey: key)
                }) { _, shouldClose in
                    // A fence that throws fails the test here: its effect must not be taken on trust.
                    do { try fence(stores) } catch { Issue.record("\(name) threw: \(error)") }
                    #expect(SettingsURIHandler.isEnabled(), "\(name): the switch is on again")
                    #expect(shouldClose(), "\(name): the dialog is withdrawn")
                    return true
                }
                var dispatched = 0
                let admission = PrivacyRequests.admitAndDispatch(request, stranger, stores: stores, consent: consent, dispatched: &dispatched)

                #expect(!admission.runs, "\(name) \(request.route)")
                #expect(writes == 0 && dispatched == 0, "\(name) \(request.route)")
                #expect(!SettingsURIHandler.getWhitelist().contains(stranger.bundleIdentifier))
                #expect(SettingsURIHandler.loadIdentityMap(.settingsURICodeHashes)[stranger.bundleIdentifier] == nil)
                #expect(stores.gate.cooldownCount == 0, "\(name): unanswered")
                #expect(stores.consent.active == nil)
            }
        }
    }

    @Test("After On a fresh request is approved and registers; End alone leaves an ordinary Allow standing")
    func freshAndEndControls() throws {
        for request in PrivacyRequests.registering {
            let stores = PrivacyStores()
            Defaults.set(true, forKey: .settingsURIEnabled)
            try stores.commit(.setSwitch(on: false))
            try stores.commit(.setSwitch(on: true))
            let stranger = PrivacyRequests.stranger()
            var dispatched = 0
            let fresh = PrivacyRequests.admitAndDispatch(
                request, stranger, stores: stores, consent: stores.consentContext { _, _ in true }, dispatched: &dispatched
            )
            #expect(fresh.runs && dispatched == 1)
            #expect(SettingsURIHandler.isWhitelisted(sender: stranger, builtInTrust: { _ in false }))

            stores.clock.advance(by: .seconds(400))
            let other = PrivacyRequests.stranger("ended")
            let afterEnd = PrivacyRequests.admitAndDispatch(
                request, other, stores: stores,
                consent: stores.consentContext { _, shouldClose in
                    _ = try? stores.commit(.endAccess)
                    #expect(!shouldClose(), "End ends Menu Bar Access only")
                    return true
                },
                dispatched: &dispatched
            )
            #expect(afterEnd.runs && dispatched == 2)
            #expect(SettingsURIHandler.isWhitelisted(sender: other, builtInTrust: { _ in false }))
        }
    }

    @Test("A switch turned off and on again outside the app while the dialog is up still voids its answer: no Deny, no cooldown",
          arguments: [true, false])
    func outsideSwitchFlapStaysWithdrawn(_ answer: Bool) throws {
        let stores = PrivacyStores()
        Defaults.set(true, forKey: .settingsURIEnabled)
        let stranger = PrivacyRequests.stranger()
        var writes = 0
        let consent = stores.consentContext(write: { value, key in
            writes += 1
            Defaults.set(value, forKey: key)
        }) { _, shouldClose in
            // Another program writes the preference: off, which the dialog's watch sees, then on again.
            Defaults.set(false, forKey: .settingsURIEnabled)
            #expect(shouldClose())
            Defaults.set(true, forKey: .settingsURIEnabled)
            #expect(shouldClose(), "once withdrawn, withdrawn for good")
            return answer
        }
        var dispatched = 0
        let admission = PrivacyRequests.admitAndDispatch(
            PrivacyRequests.authorize, stranger, stores: stores, consent: consent, dispatched: &dispatched
        )
        #expect(!admission.runs && dispatched == 0 && writes == 0)
        #expect(stores.gate.cooldownCount == 0, "no Deny is recorded")
        #expect(stores.gate.refusalsInARow == 1, "recorded as unanswered")
    }
}
