//
//  ApprovalTransactionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Combine
import CryptoKit
import Foundation
import Testing
@testable import Thaw

@MainActor
@Suite("App-side approval transactions", .scratchDefaults)
struct ApprovalTransactionTests {
    private typealias Link = ApprovalsSettingsLink
    private let id = "com.example.privacy"
    private let team = "TEAMA00001"
    private let hash = String(repeating: "ab", count: 20)

    @Test("The in-app Privacy model uses the commit that revokes Menu Bar Access")
    func inAppPrivacyEditRevokesIssuingStore() {
        let gate = SettingsURIApprovalGateTests.gate(SettingsURIApprovalGateTests.Clock())
        let grants = SettingsURIDeputyGrants()
        let sender = SettingsURISender(bundleIdentifier: id, teamIdentifier: team, codeHash: nil)
        SettingsURIHandler.addToWhitelist(bundleId: id, teamIdentifier: team)
        grants.give(sender, .press)
        grants.giveIntents(.read)
        gate.dialogWillShow()
        gate.dialogDidEnd(.deny, sender: sender)
        let model = PrivacySettings(isDetached: false, gate: gate, deputyGrants: grants)

        model.removeFromWhitelist(bundleId: id)

        #expect(Link.StoredApprovals.read() == .init(members: [], teams: [:], hashes: [:]))
        #expect(model.whitelistedApps.isEmpty)
        #expect(grants.epoch == 1 && !grants.allows(sender, .press) && !grants.allowsIntents(.read))
        #expect(gate.refusalsInARow == 0 && gate.cooldownCount == 0)
    }

    @Test("The issuing store is revoked before the first write, and membership is written last on Add")
    func approvalCommitClearsIssuingStoreBeforePublishing() throws {
        // Add needs the app's switch on (#414).
        Defaults.set(true, forKey: .settingsURIEnabled)
        let gate = SettingsURIApprovalGateTests.gate(SettingsURIApprovalGateTests.Clock())
        let grants = SettingsURIDeputyGrants()
        let otherStore = SettingsURIDeputyGrants()
        let sender = SettingsURISender(bundleIdentifier: id, teamIdentifier: team, codeHash: nil)
        grants.give(sender, .read)
        grants.give(sender, .press)
        grants.giveIntents(.read)
        otherStore.give(sender, .press)
        gate.dialogWillShow()
        gate.dialogDidEnd(.deny, sender: sender)
        gate.dialogWillShow()
        var keys = [Defaults.Key]()
        var published: [Link.StoredApprovals] = []
        let observer = SettingsURIHandler.settingsChangeNotificationCenter
            .publisher(for: .settingsURIWhitelistDidChange)
            .sink { _ in
                #expect(keys.count == 3)
                #expect(gate.isDialogUp)
                published.append(Link.StoredApprovals.read())
            }
        defer { observer.cancel() }

        let add = Link.Edit.add(bundleID: id, signingID: "com.example.signer", pin: .team(team))
        let data = try Link.commit(add, gate: gate, deputyGrants: grants, write: { value, key in
            #expect(grants.epoch == 1)
            #expect(grants.count == 0 && grants.intentsCount == 0)
            #expect(gate.refusalsInARow == 0 && gate.cooldownCount == 0)
            keys.append(key)
            Defaults.set(value, forKey: key)
        })

        let expected = Link.Snapshot(rows: [.init(bundleID: id, pin: .team(team))], isEnabled: true)
        #expect(SettingsLinkPayload.decode(Link.Outcome.self, from: data) == .committed(expected))
        #expect(keys == [.settingsURISigningIdentities, .settingsURICodeHashes, .settingsURIWhitelist])
        #expect(otherStore.allows(sender, .press))

        keys.removeAll()
        let remove = try Link.commit(.remove(bundleID: id), gate: gate, deputyGrants: grants, write: { value, key in
            #expect(grants.epoch == 2, "an empty clear must still invalidate admissions")
            keys.append(key)
            Defaults.set(value, forKey: key)
        })

        #expect(SettingsLinkPayload.decode(Link.Outcome.self, from: remove) == .committed(.init(rows: [], isEnabled: true)))
        #expect(keys == [.settingsURIWhitelist, .settingsURISigningIdentities, .settingsURICodeHashes])
        #expect(published.map { $0.snapshot(isEnabled: true) } == [expected, .init(rows: [], isEnabled: true)])
    }

    @Test("A shadowed effective write reports unconfirmed, with the issuing store still revoked",
          arguments: [Defaults.Key.settingsURIWhitelist, .settingsURISigningIdentities, .settingsURICodeHashes])
    func approvalReplyRequiresEffectiveReadback(_ shadowed: Defaults.Key) throws {
        let grants = SettingsURIDeputyGrants()
        grants.giveIntents(.read)
        let gate = SettingsURIApprovalGateTests.gate(SettingsURIApprovalGateTests.Clock())
        SettingsURIHandler.addToWhitelist(bundleId: id, teamIdentifier: team)
        // An external writer can leave a second pin. Removal must read back both maps.
        try Defaults.set(JSONEncoder().encode([id: hash]), forKey: .settingsURICodeHashes)

        let reply = try Link.commit(.remove(bundleID: id), gate: gate, deputyGrants: grants, write: { value, key in
            if key != shadowed { Defaults.set(value, forKey: key) }
        })

        #expect(SettingsLinkPayload.decode(Link.Outcome.self, from: reply) == .unconfirmed)
        #expect(grants.intentsCount == 0 && grants.epoch == 1)
        let restarted = SettingsURIDeputyGrants()
        #expect(restarted.count == 0 && restarted.intentsCount == 0)
        #expect(restarted.epoch == 0)
    }

    @Test("Malformed, excluded and duplicate additions leave the list, gate and grants intact")
    func onlyValidExplicitApprovalEditsCommit() throws {
        Defaults.set(true, forKey: .settingsURIEnabled)
        let grants = SettingsURIDeputyGrants()
        let gate = SettingsURIApprovalGateTests.gate(SettingsURIApprovalGateTests.Clock())
        let sender = SettingsURISender(bundleIdentifier: id, teamIdentifier: team, codeHash: nil)
        let otherSender = SettingsURIApprovalGateTests.sender("com.example.other", team: team)
        grants.give(sender, .press)
        grants.giveIntents(.read)
        gate.dialogWillShow()
        gate.dialogDidEnd(.deny, sender: sender)
        SettingsURIHandler.addToWhitelist(bundleId: id, teamIdentifier: team)
        let before = Link.StoredApprovals.read()

        let invalid: [Link.Edit] = [
            .add(bundleID: id, signingID: id, pin: .team(team)),
            .add(bundleID: " com.example.padded", signingID: id, pin: .team(team)),
            .add(bundleID: "com.example.padded", signingID: "com.example.signer ", pin: .team(team)),
            .add(bundleID: "com.example.empty", signingID: "", pin: .team(team)),
            .add(bundleID: "com.example.long", signingID: String(repeating: "é", count: 128), pin: .team(team)),
            .add(bundleID: "com.example.control", signingID: "bad\0signer", pin: .team(team)),
            .add(bundleID: "com.example.pin", signingID: id, pin: .team("bad")),
            .add(bundleID: "com.example.pin", signingID: id, pin: .team("lowercase1")),
            .add(bundleID: "com.example.hash", signingID: id, pin: .codeHash("aa")),
            .add(bundleID: "com.example.hash", signingID: id, pin: .codeHash(String(repeating: "z", count: 40))),
            .add(bundleID: "com.example.signer", signingID: "com.apple.ScriptEditor2", pin: .codeHash(hash)),
            .add(bundleID: "com.apple.ScriptEditor2", signingID: id, pin: .codeHash(hash)),
            .remove(bundleID: ""),
            .remove(bundleID: "bad\0entry"),
        ]
        for edit in invalid {
            #expect(throws: Link.EditError.self) {
                try Link.commit(edit, gate: gate, deputyGrants: grants)
            }
            #expect(Link.StoredApprovals.read() == before)
            #expect(grants.epoch == 0 && grants.allows(sender, .press) && grants.allowsIntents(.read))
            #expect(gate.refusalsInARow == 1 && gate.cooldownCount == 1)
            #expect(gate.evaluate(sender: otherSender) == .refuse(.tooSoon), "the last dialog end remains recorded")
        }

        let feature = Link.app(gate: gate, deputyGrants: grants)
        let run = try #require(feature.immediateRequests[Link.edit])
        #expect(throws: SettingsRequestError.unreadable) { try run(Data("not-json".utf8)) }
        let duplicate = try #require(SettingsLinkPayload.encode(invalid[0]))
        let denied = try run(duplicate)
        #expect(SettingsLinkPayload.decode(Link.Outcome.self, from: denied) == .refused(.alreadyAllowed))
        #expect(feature.commands["privacy.approvalsChanged"] == nil)
        #expect(Link.StoredApprovals.read() == before && grants.epoch == 0)
    }

    @Test("Explicit Remove clears an absent row's orphan pins and a listed legacy identifier")
    func explicitRemoveRevokesForAbsentAndLegacyRows() throws {
        let grants = SettingsURIDeputyGrants()
        let gate = SettingsURIApprovalGateTests.gate(SettingsURIApprovalGateTests.Clock())
        let legacy = " com.example.legacy "
        Defaults.set([legacy], forKey: .settingsURIWhitelist)
        try Defaults.set(JSONEncoder().encode([id: team, legacy: team]), forKey: .settingsURISigningIdentities)
        try Defaults.set(JSONEncoder().encode([id: hash]), forKey: .settingsURICodeHashes)

        _ = try Link.commit(.remove(bundleID: id), gate: gate, deputyGrants: grants)

        #expect(grants.epoch == 1)
        #expect(Link.StoredApprovals.read() == .init(members: [legacy], teams: [legacy: team], hashes: [:]))
        _ = try Link.commit(.remove(bundleID: legacy), gate: gate, deputyGrants: grants)
        #expect(Link.StoredApprovals.read() == .init(members: [], teams: [:], hashes: [:]))
        #expect(grants.epoch == 2)
    }

    @Test("A canonically equivalent spelling does not identify a malformed legacy row")
    func legacyRemoveRequiresLiteralMembership() throws {
        let grants = SettingsURIDeputyGrants()
        let gate = SettingsURIApprovalGateTests.gate(SettingsURIApprovalGateTests.Clock())
        let legacy = " com.example.caf\u{E9} "
        let absent = " com.example.cafe\u{301} "
        #expect(legacy == absent && !legacy.utf8.elementsEqual(absent.utf8))
        Defaults.set([legacy], forKey: .settingsURIWhitelist)
        try Defaults.set(JSONEncoder().encode([legacy: team]), forKey: .settingsURISigningIdentities)

        #expect(throws: Link.EditError.invalid) {
            try Link.commit(.remove(bundleID: absent), gate: gate, deputyGrants: grants)
        }
        let retained = try #require(SettingsURIHandler.getWhitelist().first)
        #expect(retained.utf8.elementsEqual(legacy.utf8))
        #expect(Link.StoredApprovals.read().teams[legacy] == team && grants.epoch == 0)

        _ = try Link.commit(.remove(bundleID: legacy), gate: gate, deputyGrants: grants)
        #expect(Link.StoredApprovals.read() == .init(members: [], teams: [:], hashes: [:]))
    }

    @Test("Removing one Unicode spelling preserves the shared pin of an equivalent row")
    func literalRemovalPreservesAnotherRowsPin() throws {
        let grants = SettingsURIDeputyGrants()
        let gate = SettingsURIApprovalGateTests.gate(SettingsURIApprovalGateTests.Clock())
        let first = "com.example.caf\u{E9}"
        let second = "com.example.cafe\u{301}"
        Defaults.set([first, second], forKey: .settingsURIWhitelist)
        try Defaults.set(JSONEncoder().encode([first: team]), forKey: .settingsURISigningIdentities)
        _ = try Link.commit(.remove(bundleID: first), gate: gate, deputyGrants: grants)
        let remaining = Link.StoredApprovals.read()
        let retained = try #require(remaining.members.first)
        #expect(remaining.members.count == 1 && retained.utf8.elementsEqual(second.utf8))
        #expect(remaining.teams[second] == team && grants.epoch == 1)
    }

    @Test("Readback cannot confirm removal if the store retained the other Unicode spelling")
    func removalReadbackChecksLiteralMembership() throws {
        let grants = SettingsURIDeputyGrants()
        let gate = SettingsURIApprovalGateTests.gate(SettingsURIApprovalGateTests.Clock())
        let first = "com.example.caf\u{E9}"
        let second = "com.example.cafe\u{301}"
        Defaults.set([first, second], forKey: .settingsURIWhitelist)
        let result = try Link.commit(.remove(bundleID: first), gate: gate, deputyGrants: grants, write: { value, key in
            Defaults.set(key == .settingsURIWhitelist ? [first] : value, forKey: key)
        })
        #expect(SettingsLinkPayload.decode(Link.Outcome.self, from: result) == .unconfirmed)
        #expect(grants.epoch == 1)
    }

    @Test("An oversized removal reference names one exact stored row and cannot be replayed for another")
    func oversizedRemovalDigestRequiresExactStoredRow() throws {
        let prefix = "com.example." + String(repeating: "a", count: Link.maxRequestBytes)
        let compact = prefix + "\u{E9}"
        let decomposed = prefix + "e\u{301}"
        let short = "com.example.short"
        let grant = SettingsURIDeputyGrants()
        let gate = SettingsURIApprovalGateTests.gate(SettingsURIApprovalGateTests.Clock())
        let handler = try #require(Link.app(gate: gate, deputyGrants: grant).immediateRequests[Link.edit])
        #expect(compact == decomposed && !compact.utf8.elementsEqual(decomposed.utf8))
        Defaults.set([compact, decomposed, short], forKey: .settingsURIWhitelist)
        try Defaults.set(JSONEncoder().encode([compact: "TEAMA00001"]), forKey: .settingsURISigningIdentities)
        try Defaults.set(JSONEncoder().encode([short: String(repeating: "ab", count: 20)]), forKey: .settingsURICodeHashes)

        let reference = try Self.removalReference(for: compact)
        let reply = try handler(reference)
        let remaining = Link.StoredApprovals(members: [decomposed, short], teams: [decomposed: "TEAMA00001"],
                                            hashes: [short: String(repeating: "ab", count: 20)])
        #expect(SettingsLinkPayload.decode(Link.Outcome.self, from: reply) == .committed(remaining.snapshot(isEnabled: SettingsURIHandler.isEnabled())))
        #expect(Link.StoredApprovals.read() == remaining && grant.epoch == 1 && grant.currentEpoch == 1)

        for request in [reference, try Self.removalReference(for: short)] {
            let refusal = try handler(request)
            #expect(SettingsLinkPayload.decode(Link.Outcome.self, from: refusal) == .refused(.invalid))
            #expect(Link.StoredApprovals.read() == remaining && grant.epoch == 1 && grant.currentEpoch == 1)
        }
        // The wire encodes digest bytes as base64. Neither a short digest nor non-base64 is a stored reference.
        for malformed in ["AA==", "!"] {
            let request = try JSONEncoder().encode(["storedIdentifierDigest": malformed])
            #expect(throws: SettingsRequestError.unreadable) { try handler(request) }
            #expect(Link.StoredApprovals.read() == remaining && grant.epoch == 1 && grant.currentEpoch == 1)
        }

        _ = try handler(Self.removalReference(for: decomposed))
        #expect(Link.StoredApprovals.read() == .init(members: [short], teams: [:], hashes: remaining.hashes))
        #expect(grant.epoch == 2 && grant.currentEpoch == 2)
    }

    private static func removalReference(for identifier: String) throws -> Data {
        let digest = Data(SHA256.hash(data: Data(identifier.utf8)))
        return try JSONEncoder().encode(["storedIdentifierDigest": digest])
    }

    @Test("The app refuses oversized approval payloads before applying an otherwise valid edit")
    func refusesOversizedApprovalRequests() throws {
        let grants = SettingsURIDeputyGrants()
        let gate = SettingsURIApprovalGateTests.gate(SettingsURIApprovalGateTests.Clock())
        SettingsURIHandler.addToWhitelist(bundleId: id, teamIdentifier: team)
        let requests = Link.app(gate: gate, deputyGrants: grants).immediateRequests
        let edit = try #require(requests[Link.edit])
        let snapshot = try #require(requests[Link.snapshot])
        let excess = Data(repeating: 0x20, count: Link.maxRequestBytes)
        let validEdit = try #require(SettingsLinkPayload.encode(Link.Edit.remove(bundleID: id)))
        let validSnapshot = try #require(SettingsLinkPayload.encode(Link.SnapshotRequest()))
        #expect(throws: SettingsRequestError.unreadable) { try edit(validEdit + excess) }
        #expect(throws: SettingsRequestError.unreadable) { try snapshot(validSnapshot + excess) }
        #expect(SettingsURIHandler.getWhitelist() == [id] && grants.epoch == 0)
    }
}
