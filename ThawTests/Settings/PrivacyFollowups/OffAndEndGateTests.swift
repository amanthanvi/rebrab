//
//  OffAndEndGateTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// A01: turning "Let apps change settings" off and End Menu Bar Access Now end Menu Bar Access on the store admission
/// uses, before the first write, and leave the approval gate's history alone (#414, #415).
@MainActor
@Suite("Off and End preserve the approval gate (A01)", .serialized, .scratchDefaults)
struct OffAndEndGateTests {
    typealias Link = ApprovalsSettingsLink

    @Test("Off clears sender and Intent grants and advances the epoch before its write, keeping cooldown, backoff and the last end")
    func offAndEndPreserveTheApprovalGate() throws {
        let stores = PrivacyStores()
        Defaults.set(true, forKey: .settingsURIEnabled)
        let sender = PrivacyRequests.sender("com.example.granted", team: "TEAMA00001")
        stores.grants.give(sender, .press)
        stores.grants.giveIntents(.read)
        stores.recordDeny(for: sender)
        #expect(stores.gate.refusalsInARow == 1 && stores.gate.cooldownCount == 1)

        var writes: [Defaults.Key] = []
        let context = stores.context(write: { value, key in
            // At the first write the clear has already happened, and the gate is as the person left it.
            #expect(stores.grants.epoch == 1 && stores.grants.currentEpoch == 1)
            #expect(stores.grants.count == 0 && stores.grants.intentsCount == 0)
            #expect(stores.gate.refusalsInARow == 1 && stores.gate.cooldownCount == 1)
            writes.append(key)
            Defaults.set(value, forKey: key)
        })
        let off = try stores.commit(.setSwitch(on: false), context: context)

        #expect(off == .committed(.init(rows: [], isEnabled: false)))
        #expect(writes == [.settingsURIEnabled])
        #expect(!Defaults.bool(forKey: .settingsURIEnabled))
        #expect(stores.gate.refusalsInARow == 1 && stores.gate.cooldownCount == 1)
        #expect(stores.gate.evaluate(sender: sender) == .refuse(.cooldown), "a genuine cooldown still refuses a new prompt")

        // A repeated Off writes nothing and still ends what was given since.
        stores.grants.give(sender, .read)
        writes.removeAll()
        #expect(try stores.commit(.setSwitch(on: false), context: context) == .committed(.init(rows: [], isEnabled: false)))
        #expect(writes.isEmpty)
        #expect(stores.grants.epoch == 2 && stores.grants.count == 0)

        // End with no rows and the switch off: the epoch moves anyway; nothing is written, the gate keeps its history.
        #expect(try stores.commit(.endAccess, context: context) == .committed(.init(rows: [], isEnabled: false)))
        #expect(writes.isEmpty)
        #expect(stores.grants.epoch == 3 && stores.grants.currentEpoch == 3)
        #expect(stores.gate.refusalsInARow == 1 && stores.gate.cooldownCount == 1)
    }

    @Test("A fresh Intent consent given while Off survives turning the switch on")
    func freshIntentConsentSurvivesOn() throws {
        let stores = PrivacyStores()
        Defaults.set(true, forKey: .settingsURIEnabled)
        try stores.commit(.setSwitch(on: false))
        #expect(stores.grants.epoch == 1)

        // Through the production wrapper: a shortcut may ask while Off (SET-021), and its yes is kept.
        let admission = IntentDeputy.admit(.read, grants: stores.grants, session: .open, ask: { true })
        #expect(admission == .run)
        #expect(stores.grants.allowsIntents(.read))

        var writes: [Defaults.Key] = []
        let on = try stores.commit(.setSwitch(on: true), context: stores.context(write: { value, key in
            writes.append(key)
            Defaults.set(value, forKey: key)
        }))
        #expect(on == .committed(.init(rows: [], isEnabled: true)))
        #expect(writes == [.settingsURIEnabled])
        #expect(stores.grants.allowsIntents(.read), "On ends nothing")
        #expect(stores.grants.epoch == 1)
    }
}
