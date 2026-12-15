//
//  LiteralRecoveryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// B01 and B03 (#416, r3 §3): rows are their stored bytes, Remove withdraws the admission family's live registrations,
/// and a Remove of a row no longer stored goes ahead only with a live ordinary owner of its family.
@MainActor
@Suite("Literal rows and bounded recovery (B01, B03)", .serialized, .scratchDefaults)
struct LiteralRecoveryTests {
    typealias Link = ApprovalsSettingsLink
    private let composed = "com.example.caf\u{E9}"
    private let decomposed = "com.example.cafe\u{301}"
    private let team = "TEAMA00001"

    // MARK: B01

    @Test("Snapshot rows compare by bytes, identical rows show once, and two spellings both show")
    func snapshotRowsAreLiteral() throws {
        #expect(composed == decomposed && !composed.utf8.elementsEqual(decomposed.utf8))
        #expect(Link.SnapshotRow(bundleID: composed, pin: nil) != Link.SnapshotRow(bundleID: decomposed, pin: nil))
        // The app's own snapshot, adopted as the in-app pane does.
        Defaults.set([composed, composed, decomposed], forKey: .settingsURIWhitelist)
        let model = PrivacySettings(isDetached: false)
        model.refreshWhitelist()
        #expect(model.whitelistedApps.map(\.id) .sorted { $0.lexicographicallyPrecedes($1) }
            == [Data(composed.utf8), Data(decomposed.utf8)].sorted { $0.lexicographicallyPrecedes($1) })
    }

    @Test("Remove of one spelling withdraws the live family, removes only that row and keeps the shared pin")
    func removeUsesAdmissionEqualityWithLiteralRows() throws {
        let stores = PrivacyStores()
        let reg = ScratchRegistrations()
        // The hold was made under one spelling; the row was then replaced out of band by the other, and a second
        // equivalent row is listed too.
        try PrivacyStores.seed([composed])
        reg.registerAll(composed, item: "\(composed):A")
        Defaults.set([decomposed, composed], forKey: .settingsURIWhitelist)
        let outcome = try stores.commit(.remove(bundleID: decomposed), context: stores.context(registrations: reg.registrations))
        #expect(outcome != .unconfirmed && outcome != nil)
        #expect(!reg.holdsAnything(composed), "the family's registrations went")
        let left = Link.StoredApprovals.read()
        #expect(left.members.count == 1 && left.members[0].utf8.elementsEqual(composed.utf8), "only the selected bytes went")
        #expect(left.teams[composed] == team, "the equivalent row keeps the shared pin")
    }

    // MARK: B03

    @Test("A Remove lost before it reached the app is retried after the row went, through both entry points, with live proof")
    func retryWithLiveProof() throws {
        for viaPipe in [true, false] {
            let stores = PrivacyStores()
            let reg = ScratchRegistrations()
            try PrivacyStores.seed([decomposed, composed])
            reg.registerAll(composed, item: "\(composed):A")
            // The first request never arrived. Then the row was erased outside the app; its equivalent stays.
            Defaults.set([composed], forKey: .settingsURIWhitelist)
            let attempt = try #require(stores.consent.begin(target: composed))
            let context = stores.context(registrations: reg.registrations)
            let remove = Link.Edit.remove(bundleID: decomposed)
            let outcome: Link.Outcome?
            if viaPipe {
                let run = try #require(Link.app(context: context).immediateRequests[Link.edit])
                let payload = try #require(SettingsLinkPayload.encode(remove))
                outcome = try SettingsLinkPayload.decode(Link.Outcome.self, from: run(payload))
            } else {
                outcome = try Link.editInApp(remove, context: context)
            }
            #expect(outcome != .unconfirmed && outcome != nil, "\(viaPipe)")
            #expect(!reg.holdsAnything(composed), "the family's registrations went")
            #expect(!stores.consent.isLive(attempt), "the same prompt fence as a Remove of a stored row")
            let left = Link.StoredApprovals.read()
            #expect(left.members.count == 1 && left.members[0].utf8.elementsEqual(composed.utf8))
            #expect(left.teams[composed] == team, "the surviving row keeps the shared pin")
        }
    }

    @Test("A Remove whose committed reply was lost after the last proof went is refused on retry, with nothing changed")
    func retryAfterLostCommitIsRefused() throws {
        let stores = PrivacyStores()
        let reg = ScratchRegistrations()
        try PrivacyStores.seed([decomposed])
        reg.registerAll(decomposed, item: "\(decomposed):A")
        let context = stores.context(registrations: reg.registrations)
        _ = try stores.commit(.remove(bundleID: decomposed), context: context)
        #expect(!reg.holdsAnything(decomposed))
        // The reply was lost; the pane still offers the retry, since the literal check accepts the row.
        let epoch = stores.grants.epoch
        let generation = stores.consent.generation
        var writes = 0
        let counting = stores.context(registrations: reg.registrations, write: { _, _ in writes += 1 })
        #expect(throws: Link.EditError.notListed) { try stores.commit(.remove(bundleID: decomposed), context: counting) }
        #expect(writes == 0 && stores.grants.epoch == epoch && stores.consent.generation == generation)

        // Through the app's own pane: the first answer was lost, so the row is unconfirmed. Remove again is refused as
        // notListed, which is the Remove's end state: the row is settled and the list read again, with the refusal shown.
        var installed: Link.Snapshot?
        var lostAnswers = 2
        let coordinator = PrivacyApprovalsCoordinator(
            isDetached: false,
            editInApp: { edit in
                if lostAnswers > 0 {
                    lostAnswers -= 1
                    throw Link.UncertainEdit()
                }
                return try Link.editInApp(edit, context: context)
            },
            readInApp: { Link.appSnapshot(context: context) },
            isListed: { _ in false },
            install: { installed = $0 }
        )
        coordinator.paneDidAppear()
        #expect(!coordinator.submit(.remove(bundleID: decomposed)))
        coordinator.refresh()
        // A second unconfirmed Remove, of the spelling Swift calls equal: the settle is by literal bytes, so it stays.
        #expect(!coordinator.submit(.remove(bundleID: composed)))
        #expect(coordinator.unconfirmed.map(\.bundleID) == [decomposed, composed])
        coordinator.refresh()
        installed = nil
        #expect(!coordinator.submit(.remove(bundleID: decomposed)))
        #expect(coordinator.unconfirmed.map(\.bundleID) == [composed], "the refusal settles that row only")
        #expect(coordinator.errorMessage == Link.EditError.notListed.localizedDescription)
        #expect(installed?.rows.isEmpty == true, "and the list is read again")
        #expect(coordinator.canEdit)
    }

    // MARK: B03, kept from #425: a Remove only takes access away

    @Test("Without live proof a Remove still ends the family's live Menu Bar Access grant, writing nothing and asking nothing")
    func unlistedRemoveEndsALiveGrant() throws {
        // The registrations hold it unowned: it lives to the end of the test.
        let kept = ScratchRegistrations()
        defer { withExtendedLifetime(kept) {} }
        let stores = PrivacyStores()
        try PrivacyStores.seed([])
        let before = Link.StoredApprovals.read()
        // The grant was given to the other spelling: the family, by admission's equality, is what ends.
        let holder = SettingsURISender(bundleIdentifier: decomposed, teamIdentifier: team, codeHash: nil)
        stores.grants.give(holder, .press)
        stores.gate.dialogDidEnd(.closedUnanswered, sender: SettingsURISender(bundleIdentifier: "com.example.asker", teamIdentifier: nil, codeHash: nil))
        var written: [Defaults.Key] = []
        let context = stores.context(registrations: kept.registrations, write: { value, key in
            written.append(key)
            Defaults.set(value, forKey: key)
        })
        let outcome = try stores.commit(.remove(bundleID: composed), context: context)
        #expect(outcome == .committed(.init(rows: [], isEnabled: true)))
        #expect(!stores.grants.allows(holder, .press) && stores.grants.epoch == 1)
        #expect(written.isEmpty && Link.StoredApprovals.read() == before, "no row and no pin written")
        #expect(stores.gate.refusalsInARow == 1, "the dialog gate isn't reset: nothing is granted or re-added")
    }

    @Test("Without live proof a Remove clears the family's orphan pins, writing only the pins")
    func unlistedRemoveClearsOrphanPins() throws {
        // The registrations hold it unowned: it lives to the end of the test.
        let kept = ScratchRegistrations()
        defer { withExtendedLifetime(kept) {} }
        let stores = PrivacyStores()
        try PrivacyStores.seed([])
        try Defaults.set(JSONEncoder().encode([composed: team]), forKey: .settingsURISigningIdentities)
        var written: [Defaults.Key] = []
        let context = stores.context(registrations: kept.registrations, write: { value, key in
            written.append(key)
            Defaults.set(value, forKey: key)
        })
        _ = try stores.commit(.remove(bundleID: composed), context: context)
        #expect(Link.StoredApprovals.read() == .init(members: [], teams: [:], hashes: [:]))
        #expect(!written.contains(.settingsURIWhitelist) && written.count == 2, "the two pin maps, never the list")
        #expect(stores.grants.epoch == 1)
    }

    @Test("With nothing left to take away, a Remove is refused with nothing changed: another app's grant and a listed equivalent's pin stay")
    func unlistedRemoveWithNothingLeftIsRefused() throws {
        // The registrations hold it unowned: it lives to the end of the test.
        let kept = ScratchRegistrations()
        defer { withExtendedLifetime(kept) {} }
        let stores = PrivacyStores()
        // The equivalent spelling is listed and shares its pin; another app holds a grant. Neither is this row's to end.
        try PrivacyStores.seed([decomposed])
        let before = Link.StoredApprovals.read()
        let other = SettingsURISender(bundleIdentifier: "com.example.other", teamIdentifier: team, codeHash: nil)
        stores.grants.give(other, .read)
        let generation = stores.consent.generation
        var writes = 0
        let context = stores.context(registrations: kept.registrations, write: { _, _ in writes += 1 })
        #expect(throws: Link.EditError.notListed) { try stores.commit(.remove(bundleID: composed), context: context) }
        #expect(writes == 0 && Link.StoredApprovals.read() == before)
        #expect(stores.grants.epoch == 0 && stores.grants.allows(other, .read) && stores.consent.generation == generation)
    }

    @Test("A Reset holding the approvals slot refuses the revoking Remove as busy, ending nothing")
    func unlistedRemoveWaitsForTheSlot() throws {
        // The registrations hold it unowned: it lives to the end of the test.
        let kept = ScratchRegistrations()
        defer { withExtendedLifetime(kept) {} }
        let stores = PrivacyStores()
        try PrivacyStores.seed([])
        let holder = SettingsURISender(bundleIdentifier: composed, teamIdentifier: team, codeHash: nil)
        let context = stores.context(registrations: kept.registrations)
        let reset = try #require(try AppSettings().beginApprovalsReset(context))
        defer { reset.releaseIfUnfinished() }
        // Given after the Reset's own clear, so only the Remove could end it.
        stores.grants.give(holder, .press)
        #expect(throws: Link.EditError.busy) { try stores.commit(.remove(bundleID: composed), context: context) }
        #expect(stores.grants.epoch == 1 && stores.grants.allows(holder, .press), "only the Reset's own clear")
    }

    @Test("The pane says what a Remove of a row it didn't list did: access ended, or the app's refusal")
    func unlistedRemoveIsReportedTruly() throws {
        // The registrations hold it unowned: it lives to the end of the test.
        let kept = ScratchRegistrations()
        defer { withExtendedLifetime(kept) {} }
        let stores = PrivacyStores()
        try PrivacyStores.seed([])
        let holder = SettingsURISender(bundleIdentifier: composed, teamIdentifier: team, codeHash: nil)
        let context = stores.context(registrations: kept.registrations)
        let listed = FixtureState(Set<Data>())
        let coordinator = PrivacyApprovalsCoordinator(
            isDetached: false,
            editInApp: { try Link.editInApp($0, context: context) },
            readInApp: { Link.appSnapshot(context: context) },
            isListed: { listed.value.contains($0) },
            install: { _ in }
        )
        coordinator.paneDidAppear()

        stores.grants.give(holder, .press)
        #expect(coordinator.submit(.remove(bundleID: composed)))
        #expect(coordinator.banner == .unlistedAccessEnded && coordinator.errorMessage == nil)
        #expect(OtherAppsSection.bannerText(.unlistedAccessEnded).key == "This app is no longer listed. Rebrab ended the access it still had.")

        #expect(!coordinator.submit(.remove(bundleID: composed)))
        #expect(coordinator.banner == nil && coordinator.errorMessage == Link.EditError.notListed.localizedDescription)

        // A listed row's Remove is the plain one, with no banner.
        try PrivacyStores.seed([composed])
        listed.value = [Data(composed.utf8)]
        #expect(coordinator.submit(.remove(bundleID: composed)))
        #expect(coordinator.banner == nil && coordinator.errorMessage == nil)
    }

    @Test("Only a built-in's registration is no proof")
    func builtInOnlyProofIsRefused() throws {
        let stores = PrivacyStores()
        let reg = ScratchRegistrations()
        let builtIn = "com.amanthanvi.rebrab.module.triggers"
        reg.builtIns = [builtIn]
        try PrivacyStores.seed([])
        reg.registerAll(builtIn, item: "\(builtIn):A")
        #expect(throws: Link.EditError.notListed) {
            try stores.commit(.remove(bundleID: builtIn), context: stores.context(registrations: reg.registrations))
        }
        #expect(reg.holdsAnything(builtIn) && stores.grants.epoch == 0)
    }

    @Test("A missing malformed or oversized row gets no retry and stale requests are refused; Off releases its holder")
    func malformedAndOversizedRecoverOnlyByOff() throws {
        let malformed = " com.example.legacy "
        // Longer than a request may be: refused before the app decodes it.
        let oversized = "com.example." + String(repeating: "x", count: 9000)
        for row in [malformed, oversized] {
            let stores = PrivacyStores()
            let reg = ScratchRegistrations()
            try PrivacyStores.seed([])
            reg.registerAll(row, item: "com.example.x:A")
            // The pane: a missing row the literal check fails has no "Remove again", only the Off-or-quit line.
            let edit = PrivacyApprovalsCoordinator.Unconfirmed(.remove(bundleID: row))
            let model = PrivacySettings(isDetached: true)
            #expect(!OtherAppsSection.offersRemoveAgain(edit, settings: model))
            #expect(OtherAppsSection.needsOffOrQuit(edit, settings: model))
            // A stale literal request, through the real encoded path, changes nothing.
            let context = stores.context(registrations: reg.registrations)
            let run = try #require(Link.app(context: context).immediateRequests[Link.edit])
            let payload = try #require(SettingsLinkPayload.encode(Link.Edit.remove(bundleID: row)))
            if payload.count <= Link.maxRequestBytes {
                let reply = try run(payload)
                #expect(SettingsLinkPayload.decode(Link.Outcome.self, from: reply) == .refused(.invalid))
            } else {
                #expect(throws: (any Error).self) { try run(payload) }
            }
            #expect(stores.grants.epoch == 0 && reg.holdsAnything(row))
            // Off releases it.
            _ = try stores.commit(.setSwitch(on: false), context: context)
            #expect(!reg.holdsAnything(row))
        }
    }

    @Test("A valid missing row offers the retry; a stored one doesn't need it")
    func validMissingRowOffersRetry() {
        let edit = PrivacyApprovalsCoordinator.Unconfirmed(.remove(bundleID: decomposed))
        let model = PrivacySettings(isDetached: true)
        #expect(OtherAppsSection.offersRemoveAgain(edit, settings: model))
        #expect(!OtherAppsSection.needsOffOrQuit(edit, settings: model))
        Defaults.set([decomposed], forKey: .settingsURIWhitelist)
        let listed = PrivacySettings(isDetached: false)
        listed.refreshWhitelist()
        #expect(!OtherAppsSection.offersRemoveAgain(edit, settings: listed), "still listed: the row's own Remove")
    }
}
