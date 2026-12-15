//
//  AddWhileOffTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// A15: the app refuses Add while its own switch is off, whatever a stale pane showed, before any effect (#414).
@MainActor
@Suite("The app refuses Add while effectively off (A15)", .serialized, .scratchDefaults)
struct AddWhileOffTests {
    typealias Link = ApprovalsSettingsLink
    private let id = "com.example.added"
    private let team = "TEAMA00001"

    @Test("A stale pane and the in-app path both get a typed refusal while the app is off, with nothing changed")
    func appRefusesAddWhileEffectivelyOff() throws {
        let stores = PrivacyStores()
        let sender = PrivacyRequests.sender("com.example.granted", team: team)
        stores.grants.give(sender, .press)
        stores.recordDeny(for: sender)
        Defaults.set(false, forKey: .settingsURIEnabled)
        let before = Link.StoredApprovals.read()
        var writes = 0
        let context = stores.context(write: { value, key in
            writes += 1
            Defaults.set(value, forKey: key)
        })
        let add = Link.Edit.add(bundleID: id, signingID: id, pin: .team(team))

        // The detached request, as a settings process whose view still showed the switch on sends it.
        let run = try #require(Link.app(context: context).immediateRequests[Link.edit])
        let reply = try run(#require(SettingsLinkPayload.encode(add)))
        #expect(SettingsLinkPayload.decode(Link.Outcome.self, from: reply) == .refused(.switchedOff))

        // The in-app pane, whose projection still says on.
        Defaults.set(true, forKey: .settingsURIEnabled)
        let model = PrivacySettings(isDetached: false)
        model.approvalEdits = PrivacyApprovalsCoordinator(
            isDetached: false, editInApp: { try Link.editInApp($0, context: context) }, install: { _ in }
        )
        Defaults.set(false, forKey: .settingsURIEnabled)
        #expect(model.isSettingsURIEnabled, "a stale projection")
        #expect(!model.approvalEdits.submit(add))
        #expect(model.approvalEdits.errorMessage == Link.EditError.switchedOff.localizedDescription)
        #expect(model.approvalEdits.unconfirmed.isEmpty, "a refusal is not uncertainty")

        #expect(writes == 0 && Link.StoredApprovals.read() == before)
        #expect(stores.grants.epoch == 0 && stores.grants.allows(sender, .press))
        #expect(stores.gate.refusalsInARow == 1 && stores.gate.cooldownCount == 1)
        #expect(stores.consent.generation == 0)
    }

    @Test("With the app on, Add writes pins first; Remove still works while off")
    func addWhileOnAndRemoveWhileOff() throws {
        let stores = PrivacyStores()
        Defaults.set(true, forKey: .settingsURIEnabled)
        var writes: [Defaults.Key] = []
        let context = stores.context(write: { value, key in
            writes.append(key)
            Defaults.set(value, forKey: key)
        })
        let added = try stores.commit(.add(bundleID: id, signingID: id, pin: .team(team)), context: context)
        #expect(added == .committed(.init(rows: [.init(bundleID: id, pin: .team(team))], isEnabled: true)))
        #expect(writes == [.settingsURISigningIdentities, .settingsURICodeHashes, .settingsURIWhitelist])

        try stores.commit(.setSwitch(on: false), context: context)
        writes.removeAll()
        let removed = try stores.commit(.remove(bundleID: id), context: context)
        #expect(removed == .committed(.init(rows: [], isEnabled: false)))
        #expect(writes == [.settingsURIWhitelist, .settingsURISigningIdentities, .settingsURICodeHashes])
        #expect(SettingsURIHandler.getWhitelist().isEmpty)
    }
}
