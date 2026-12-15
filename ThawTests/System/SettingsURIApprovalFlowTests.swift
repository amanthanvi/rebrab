//
//  SettingsURIApprovalFlowTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// The whole sequence: what a request goes through before and around the dialog, with the dialog replaced by a stand-in.
@MainActor
@Suite("Settings URI approval flow")
struct SettingsURIApprovalFlowTests {
    typealias Clock = SettingsURIApprovalGateTests.Clock

    @MainActor
    private final class Dialogs {
        var shown: [SettingsURIApprovalAlert.Display] = []
        var answer = false
        /// Whether the gate said a dialog was up while it was shown.
        var wasUp: [Bool] = []
        let gate: SettingsURIApprovalGate
        init(_ gate: SettingsURIApprovalGate) { self.gate = gate }
        /// Clears `endedByQuit` as the real dialog does when it shows, so the flag a quit test left set can't turn this
        /// stand-in's Deny into a quit: on CI, a Deny that ran after `SettingsURIApprovalAlertTests`' quit tests started no
        /// cooldown, and the same program was asked again.
        func run(_ display: SettingsURIApprovalAlert.Display) -> Bool {
            SettingsURIApprovalAlert.endedByQuit = false
            shown.append(display)
            wasUp.append(gate.isDialogUp)
            return answer
        }
    }

    private func unapproved(_ name: String = "com.example.flow") -> SettingsURISender {
        SettingsURIApprovalGateTests.sender("\(name).\(UUID().uuidString)")
    }

    // MARK: promptForAuthorization through the gate

    @Test("A dialog is shown through the gate, with it marked up while it is on screen", .scratchDefaults)
    func dialogShownThroughTheGate() {
        let clock = Clock()
        let gate = SettingsURIApprovalGateTests.gate(clock)
        let dialogs = Dialogs(gate)
        let who = unapproved()
        let approved = SettingsURIHandler.promptForAuthorization(sender: who, gate: gate, run: dialogs.run)
        #expect(!approved)
        #expect(dialogs.shown.count == 1)
        #expect(dialogs.wasUp == [true], "dialogWillShow came before the dialog")
        #expect(!gate.isDialogUp, "and the end after it")
    }

    @Test("An Allow approves the sender and starts the floor", .scratchDefaults)
    func allowApproves() {
        // An ordinary dialog asks only while the switch is on; one it turns off withdraws the dialog (#414).
        Defaults.set(true, forKey: .settingsURIEnabled)
        let clock = Clock()
        let gate = SettingsURIApprovalGateTests.gate(clock)
        let dialogs = Dialogs(gate)
        dialogs.answer = true
        let who = unapproved()
        #expect(SettingsURIHandler.promptForAuthorization(sender: who, gate: gate, run: dialogs.run))
        #expect(SettingsURIHandler.isWhitelisted(sender: who, builtInTrust: { _ in false }))
        #expect(gate.refusalsInARow == 0)
        #expect(gate.evaluate(sender: unapproved()) == .refuse(.tooSoon))
    }

    @Test("A Deny is a Deny: it starts the identity's cooldown, which outlasts the gap", .scratchDefaults)
    func denyStartsTheCooldown() {
        // An ordinary dialog asks only while the switch is on; one it turns off withdraws the dialog (#414).
        Defaults.set(true, forKey: .settingsURIEnabled)
        let clock = Clock()
        let gate = SettingsURIApprovalGateTests.gate(clock)
        let dialogs = Dialogs(gate)
        let who = unapproved()
        _ = SettingsURIHandler.promptForAuthorization(sender: who, gate: gate, run: dialogs.run)
        #expect(gate.refusalsInARow == 1)
        clock.advance(10)
        #expect(!SettingsURIHandler.promptForAuthorization(sender: who, gate: gate, run: dialogs.run))
        #expect(dialogs.shown.count == 1, "the same program is not asked again for 60 s")
        #expect(!SettingsURIHandler.isWhitelisted(sender: who, builtInTrust: { _ in false }))
    }

    @Test("When the gate refuses, no dialog is shown", .scratchDefaults)
    func gateRefusalShowsNothing() {
        let gate = SettingsURIApprovalGateTests.gate(Clock())
        let dialogs = Dialogs(gate)
        for sender in [
            SettingsURIApprovalGateTests.sender("com.example.far.\(UUID().uuidString)", session: 7),
            SettingsURIApprovalGateTests.sender("com.example.nosession.\(UUID().uuidString)", session: nil),
            SettingsURIApprovalGateTests.sender("com.example.python", path: "/usr/bin/python3"),
            SettingsURIApprovalGateTests.sender("com.amanthanvi.rebrab.module.fake"),
        ] {
            #expect(!SettingsURIHandler.promptForAuthorization(sender: sender, gate: gate, run: dialogs.run))
        }
        #expect(dialogs.shown.isEmpty)
        #expect(gate.refusalsInARow == 0, "a refusal by the gate is not the person's Deny")
    }

    @Test("A second request while a dialog is on screen gets none", .scratchDefaults)
    func nothingWhileADialogIsUp() {
        let gate = SettingsURIApprovalGateTests.gate(Clock())
        var nested: Bool?
        let first = unapproved()
        let second = unapproved("com.example.second")
        _ = SettingsURIHandler.promptForAuthorization(sender: first, gate: gate) { _ in
            nested = SettingsURIHandler.promptForAuthorization(sender: second, gate: gate) { _ in true }
            return false
        }
        #expect(nested == false)
        #expect(!SettingsURIHandler.isWhitelisted(sender: second, builtInTrust: { _ in false }))
    }

    @Test("The dialog is told when the program is not the one that was approved", .scratchDefaults)
    func changedProgramIsPassedOn() {
        let gate = SettingsURIApprovalGateTests.gate(Clock())
        let dialogs = Dialogs(gate)
        let name = "com.example.changed.\(UUID().uuidString)"
        SettingsURIHandler.addToWhitelist(bundleId: name, codeHash: "aa")
        _ = SettingsURIHandler.promptForAuthorization(sender: SettingsURIApprovalGateTests.sender(name, hash: "bb"), gate: gate, run: dialogs.run)
        #expect(dialogs.shown.first?.changedProgram == true)
        _ = SettingsURIHandler.promptForAuthorization(sender: unapproved(), gate: SettingsURIApprovalGateTests.gate(Clock()), run: dialogs.run)
        #expect(dialogs.shown.last?.changedProgram == false)
    }

    // MARK: admit: validation before the dialog

    @MainActor
    private final class Prompts {
        var asked = 0
        var answer = true
        func ask(_: SettingsURISender) -> Bool { asked += 1; return answer }
    }

    @Test("A malformed request, an unknown setting and a value that can't work are dropped before anyone is asked", arguments: [
        SettingsURIRoute.malformed(host: "set"),
        .set(key: "noSuchSettingAnywhere", value: "true", displayUUID: nil),
        .toggle(key: "noSuchSettingAnywhere", displayUUID: nil),
        .set(key: "showOnHover", value: "perhaps", displayUUID: nil),
    ])
    func invalidIsDroppedFirst(route: SettingsURIRoute) {
        let prompts = Prompts()
        let admission = SettingsURIHandler.admit(SettingsURIRequest(route: route), identity: unapproved(), prompt: prompts.ask)
        guard case .stop = admission else {
            Issue.record("expected the request to stop, got \(admission)")
            return
        }
        #expect(prompts.asked == 0)
    }

    @Test("A valid request from a stranger asks, and runs only when the answer is yes", .scratchDefaults)
    func validAsks() throws {
        let key = try #require(SettingsURIHandler.keyTable.first { $0.value.isBoolean && $0.value.isWritable }?.key)
        let request = SettingsURIRequest(route: .set(key: key, value: "true", displayUUID: nil))
        let prompts = Prompts()
        prompts.answer = false
        #expect(SettingsURIHandler.admit(request, identity: unapproved(), prompt: prompts.ask) == .stop("not approved"))
        prompts.answer = true
        #expect(SettingsURIHandler.admit(request, identity: unapproved(), prompt: prompts.ask) == .run)
        #expect(prompts.asked == 2)
    }

    @Test("An approved sender runs without being asked", .scratchDefaults)
    func approvedRuns() throws {
        let key = try #require(SettingsURIHandler.keyTable.first { $0.value.isBoolean && $0.value.isWritable }?.key)
        let who = unapproved("com.example.approved")
        SettingsURIHandler.addToWhitelist(bundleId: who.bundleIdentifier, codeHash: who.codeHash)
        let prompts = Prompts()
        #expect(SettingsURIHandler.admit(SettingsURIRequest(route: .set(key: key, value: "true", displayUUID: nil)), identity: who, prompt: prompts.ask) == .run)
        #expect(prompts.asked == 0)
    }

    // MARK: Zen Mode (#245)

    nonisolated static let plainReveals: [SettingsURIRoute] = [.revealItem(bundle: "com.example.app", itemID: nil, hold: false), .revealSection(hold: false)]
    nonisolated static let holds: [SettingsURIRoute] = [.revealItem(bundle: "com.example.app", itemID: nil, hold: true), .revealSection(hold: true)]

    @Test("While Zen Mode is on a plain reveal is turned away, for an approved sender or a stranger, before anyone is asked", .scratchDefaults, arguments: SettingsURIApprovalFlowTests.plainReveals)
    func zenTurnsAwayAPlainReveal(route: SettingsURIRoute) {
        let approved = unapproved("com.example.zen.approved")
        SettingsURIHandler.addToWhitelist(bundleId: approved.bundleIdentifier, codeHash: approved.codeHash)
        let prompts = Prompts()
        let request = SettingsURIRequest(route: route)
        #expect(SettingsURIHandler.admit(request, identity: approved, isZenModeActive: { true }, prompt: prompts.ask) == .stop("Zen is on"))
        #expect(SettingsURIHandler.admit(request, identity: unapproved(), isZenModeActive: { true }, prompt: prompts.ask) == .stop("Zen is on"))
        #expect(prompts.asked == 0, "No dialog comes up in a call")
        #expect(SettingsURIHandler.admit(request, identity: approved, isZenModeActive: { false }, prompt: prompts.ask) == .run)
    }

    @Test("A hold is not turned away by Zen Mode: it runs for an approved sender and asks a stranger as before", .scratchDefaults, arguments: SettingsURIApprovalFlowTests.holds)
    func zenLeavesAHoldAlone(route: SettingsURIRoute) {
        let approved = unapproved("com.example.zen.holder")
        SettingsURIHandler.addToWhitelist(bundleId: approved.bundleIdentifier, codeHash: approved.codeHash)
        let prompts = Prompts()
        let request = SettingsURIRequest(route: route)
        #expect(SettingsURIHandler.admit(request, identity: approved, isZenModeActive: { true }, prompt: prompts.ask) == .run)
        #expect(prompts.asked == 0)
        #expect(SettingsURIHandler.admit(request, identity: unapproved(), isZenModeActive: { true }, prompt: prompts.ask) == .run)
        #expect(prompts.asked == 1)
    }

    /// MB-REV-016: Search with text an app chose lists hidden items' names and pictures, as the bare search link does.
    @Test("While Zen Mode is on, search with text is turned away for an approved sender or a stranger", .scratchDefaults)
    func zenTurnsAwayPrefilledSearch() {
        let approved = unapproved("com.example.zen.searcher")
        SettingsURIHandler.addToWhitelist(bundleId: approved.bundleIdentifier, codeHash: approved.codeHash)
        let prompts = Prompts()
        let request = SettingsURIRequest(route: .searchPrefilled(SettingsURISearchQuery(text: "wifi", layout: nil)))
        #expect(request.isPrefilledSearch)
        #expect(!SettingsURIRequest(route: .action(.search)).isPrefilledSearch)
        #expect(SettingsURIHandler.admit(request, identity: approved, isZenModeActive: { true }, prompt: prompts.ask) == .stop("Zen is on"))
        #expect(SettingsURIHandler.admit(request, identity: unapproved(), isZenModeActive: { true }, prompt: prompts.ask) == .stop("Zen is on"))
        #expect(prompts.asked == 0, "No dialog comes up in a call")
        #expect(SettingsURIHandler.admit(request, identity: approved, isZenModeActive: { false }, prompt: prompts.ask) == .run)
    }

    /// MB-REV-016: Zen Mode starting while the approval dialog is up turns away what it would show; a hold still runs.
    @Test("Zen starting while the sender's dialog is up turns away a plain reveal or search with text the person approves", .scratchDefaults, arguments: SettingsURIApprovalFlowTests.plainReveals + [.searchPrefilled(SettingsURISearchQuery(text: "wifi", layout: nil))])
    func zenStartsDuringTheDialog(route: SettingsURIRoute) {
        let zen = ZenFlag()
        let admission = SettingsURIHandler.admit(SettingsURIRequest(route: route), identity: unapproved(), isZenModeActive: { zen.on }, prompt: { _ in
            zen.on = true
            return true
        })
        #expect(admission == .stop("Zen is on"))
    }

    @Test("A hold approved while Zen starts still runs: it is kept and shown when Zen ends", .scratchDefaults, arguments: SettingsURIApprovalFlowTests.holds)
    func holdApprovedAsZenStarts(route: SettingsURIRoute) {
        let zen = ZenFlag()
        let admission = SettingsURIHandler.admit(SettingsURIRequest(route: route), identity: unapproved(), isZenModeActive: { zen.on }, prompt: { _ in
            zen.on = true
            return true
        })
        #expect(admission == .run)
    }

    private final class ZenFlag {
        var on = false
    }

    @Test("Only a reveal without a hold counts as a plain reveal")
    func plainRevealRoutes() {
        #expect(Self.plainReveals.allSatisfy { SettingsURIRequest(route: $0).isPlainReveal })
        #expect(Self.holds.allSatisfy { !SettingsURIRequest(route: $0).isPlainReveal })
        #expect(!SettingsURIRequest(route: .releaseSection).isPlainReveal)
        #expect(!SettingsURIRequest(route: .authorize).isPlainReveal)
    }

    @Test("Authorize asks an unapproved sender and does nothing else", .scratchDefaults)
    func authorizeOnly() {
        let prompts = Prompts()
        #expect(SettingsURIHandler.admit(SettingsURIRequest(route: .authorize), identity: unapproved(), prompt: prompts.ask) == .authorizedOnly)
        #expect(prompts.asked == 1)
        let who = unapproved("com.example.known")
        SettingsURIHandler.addToWhitelist(bundleId: who.bundleIdentifier, codeHash: who.codeHash)
        #expect(SettingsURIHandler.admit(SettingsURIRequest(route: .authorize), identity: who, prompt: prompts.ask) == .authorizedOnly)
        #expect(prompts.asked == 1, "an approved sender is not asked again")
    }

    // MARK: Validation, case by case

    @Test("Read-only settings, non-Boolean toggles and unparsable values can't succeed")
    func validationCases() throws {
        if let readOnly = SettingsURIHandler.keyTable.first(where: { !$0.value.isWritable })?.key {
            #expect(SettingsURIHandler.invalidReason(for: .set(key: readOnly, value: "true", displayUUID: nil)) == "read-only setting")
            #expect(SettingsURIHandler.invalidReason(for: .toggle(key: readOnly, displayUUID: nil)) != nil)
        }
        let double = SettingsURIHandler.keyTable.first { if case .double = $0.value.kind { $0.value.isWritable } else { false } }?.key
        if let double {
            #expect(SettingsURIHandler.invalidReason(for: .set(key: double, value: "abc", displayUUID: nil)) == "not a number")
            #expect(SettingsURIHandler.invalidReason(for: .set(key: double, value: "nan", displayUUID: nil)) == "not a number")
            #expect(SettingsURIHandler.invalidReason(for: .toggle(key: double, displayUUID: nil)) == "not a Boolean setting")
        }
        let boolean = try #require(SettingsURIHandler.keyTable.first { $0.value.isBoolean && $0.value.isWritable }?.key)
        #expect(SettingsURIHandler.invalidReason(for: .set(key: boolean, value: "true", displayUUID: nil)) == nil)
        #expect(SettingsURIHandler.invalidReason(for: .toggle(key: boolean, displayUUID: nil)) == nil)
        #expect(SettingsURIHandler.invalidReason(for: .authorize) == nil)
        #expect(SettingsURIHandler.invalidReason(for: .toggleThawBar) == nil)
    }

    @Test("An unknown appearance or layout value is dropped, a known one goes on")
    func enumerationValues() {
        #expect(SettingsURIHandler.invalidReason(for: .set(key: "settingsAppearance", value: "nope", displayUUID: nil)) == "not a known value")
        #expect(SettingsURIHandler.invalidReason(for: .set(key: "settingsAppearance", value: "dark", displayUUID: nil)) == nil)
        #expect(SettingsURIHandler.invalidReason(for: .set(key: "thawBarLayout", value: "bogus", displayUUID: nil)) == "not a known value")
        #expect(SettingsURIHandler.invalidReason(for: .set(key: "thawBarLayout", value: "grid", displayUUID: nil)) == nil)
        #expect(SettingsURIHandler.invalidReason(for: .set(key: "rehideStrategy", value: "timed", displayUUID: nil)) == nil)
        #expect(SettingsURIHandler.invalidReason(for: .set(key: "rehideStrategy", value: "sometimes", displayUUID: nil)) == "not a known value")
    }

    @Test("A per-display setting with a display that isn't known can't succeed")
    func unknownDisplay() throws {
        let key = try #require(SettingsURIHandler.perDisplayKeys.first { PerDisplayURIKeys.key($0)?.isFlag == true })
        #expect(SettingsURIHandler.invalidReason(for: .toggle(key: key, displayUUID: UUID().uuidString)) == "unknown display")
        #expect(SettingsURIHandler.invalidReason(for: .set(key: key, value: "true", displayUUID: "not-a-uuid")) == "unknown display")
    }

    // MARK: The approvals list, across the two processes

    @Test("An explicit edit through the registered request resets the app gate", .scratchDefaults)
    func approvalsListThroughTheLink() throws {
        let gate = SettingsURIApprovalGateTests.gate(Clock())
        let grants = SettingsURIDeputyGrants()
        gate.dialogWillShow()
        gate.dialogDidEnd(.deny, sender: unapproved())

        let feature = ApprovalsSettingsLink.app(gate: gate, deputyGrants: grants)
        let handler = try #require(feature.immediateRequests[ApprovalsSettingsLink.edit])
        let edit = ApprovalsSettingsLink.Edit.remove(bundleID: "com.example.removed")
        let payload = try #require(SettingsLinkPayload.encode(edit))
        // A Remove needs the row stored, a live registration, a live grant of its family, or its orphan pins (#416, #425); this one has none.
        Defaults.set(["com.example.removed"], forKey: .settingsURIWhitelist)
        let reply = try handler(payload)

        #expect(SettingsLinkPayload.decode(ApprovalsSettingsLink.Outcome.self, from: reply) == .committed(.init(rows: [], isEnabled: SettingsURIHandler.isEnabled())))
        #expect(gate.refusalsInARow == 0)
        #expect(grants.epoch == 1)
    }

    @Test("Only an explicit Privacy edit commits a grant clear", .scratchDefaults)
    func privacyReportsExplicitChanges() throws {
        // An ordinary dialog asks only while the switch is on; one it turns off withdraws the dialog (#414).
        Defaults.set(true, forKey: .settingsURIEnabled)
        let grants = SettingsURIDeputyGrants()
        let gate = SettingsURIApprovalGateTests.gate(Clock())
        let settings = PrivacySettings(isDetached: false, gate: gate, deputyGrants: grants)
        let name = "com.example.privacy.\(UUID().uuidString)"
        let sender = SettingsURIApprovalGateTests.sender(name)
        grants.give(sender, .read)
        grants.giveIntents(.read)
        #expect(SettingsURIHandler.promptForAuthorization(sender: sender, gate: gate, run: { _ in true }))
        let feature = ApprovalsSettingsLink.app(gate: gate, deputyGrants: grants)
        let read = try #require(feature.immediateRequests[ApprovalsSettingsLink.snapshot])
        let query = try #require(SettingsLinkPayload.encode(ApprovalsSettingsLink.SnapshotRequest()))
        let data = try read(query)
        let snapshot = try #require(SettingsLinkPayload.decode(ApprovalsSettingsLink.Snapshot.self, from: data))
        #expect(snapshot.rows.map(\.bundleID) == [name])
        SettingsURIHandler.removeFromWhitelist(bundleId: name)
        settings.loadInitialState()
        #expect(grants.allows(sender, .read) && grants.allowsIntents(.read))
        #expect(grants.epoch == 0)
        settings.removeFromWhitelist(bundleId: name)
        #expect(!grants.allows(sender, .read) && !grants.allowsIntents(.read))
        #expect(grants.epoch == 1)
    }

    @Test("Privacy refuses to approve an app whose signing identifier is a script host, whatever bundle identifier it gives", .scratchDefaults)
    func privacyRefusesScriptHost() {
        let settings = PrivacySettings()
        let url = URL(fileURLWithPath: "/Applications/Wrapper.app")
        var host = SettingsURISender(bundleIdentifier: "com.example.wrapper", teamIdentifier: "TEAM123456", codeHash: "aa")
        host.replyAddress.signingIdentifier = "com.apple.python3"
        #expect(!settings.addToWhitelist(appAt: url, bundleID: "com.example.wrapper", identify: { _ in host }))
        var proxy = SettingsURISender(bundleIdentifier: "com.apple.ScriptEditor2", teamIdentifier: nil, codeHash: "aa")
        proxy.replyAddress.signingIdentifier = "com.apple.ScriptEditor2"
        #expect(!settings.addToWhitelist(appAt: url, bundleID: "com.apple.ScriptEditor2", identify: { _ in proxy }))
        #expect(!SettingsURIHandler.getWhitelist().contains("com.example.wrapper"))
        var fine = SettingsURISender(bundleIdentifier: "com.example.fine", teamIdentifier: "TEAM123456", codeHash: "aa")
        fine.replyAddress.signingIdentifier = "com.example.fine"
        #expect(PrivacySettings.cannotBeApproved(host))
        #expect(!PrivacySettings.cannotBeApproved(fine))
    }

    @Test("The app registers approvals as requests and discards the legacy clear command", .scratchDefaults)
    func approvalsLinkIsRegistered() {
        let appState = AppState()
        let features = SettingsLinkFeatures.app(appState)
        let immediateNames = features.flatMap { $0.immediateRequests.keys }
        #expect(Set(immediateNames).count == immediateNames.count)
        #expect(Set(immediateNames).isDisjoint(with: features.flatMap { $0.requests.keys }))
        #expect(features.contains { $0.immediateRequests[ApprovalsSettingsLink.edit] != nil })
        #expect(features.contains { $0.immediateRequests[ApprovalsSettingsLink.snapshot] != nil })
        #expect(!features.contains { $0.commands["privacy.approvalsChanged"] != nil })
    }
}
