//
//  RebrabScriptAccessTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

@MainActor
@Suite("AppleScript permission for one request")
struct RebrabScriptAccessTests {
    @MainActor
    private final class Fixture {
        let grants = SettingsURIDeputyGrants()
        var now = ContinuousClock.now
        lazy var gate = SettingsURIApprovalGate(now: { [unowned self] in now }, ownSession: 42)
        var enabled = true
        var zen = false
        var atConsole = true
        var sender: SettingsURISender = {
            var sender = SettingsURISender(bundleIdentifier: "com.apple.osascript", teamIdentifier: nil, codeHash: "hash")
            sender.replyAddress.signingIdentifier = "com.apple.osascript"
            sender.replyAddress.auditSessionID = 42
            return sender
        }()

        var access: RebrabScriptAccess {
            RebrabScriptAccess(
                gate: gate,
                grants: grants,
                ownSession: 42,
                session: .init(read: { (false, self.atConsole) }),
                enabled: { self.enabled },
                zen: { self.zen },
                endedByQuit: { false }
            )
        }

        func admit(
            _ command: RebrabScriptCommand = .listItems(includingIcons: false),
            _ ask: @escaping RebrabScriptAccess.Dialog = { _, _, _ in .allow }
        ) throws -> DeputyAdmission? {
            try access.admit(command, sender: sender, dialog: ask)
        }
    }

    @Test("Script hosts never keep permission or borrow a URL or Shortcuts grant")
    func oneRequest() throws {
        let fixture = Fixture()
        #expect(fixture.sender.isUnapprovable)
        let grant = try #require(try fixture.admit())
        #expect(grant.isStillValid())
        #expect(!fixture.grants.allows(fixture.sender, .read))
        #expect(!fixture.grants.allowsIntents(.read))
        #expect(throws: RebrabScriptError.denied) { try fixture.admit() }
        fixture.now += .seconds(4)
        fixture.grants.give(fixture.sender, .read)
        fixture.grants.giveIntents(.read)
        #expect(throws: RebrabScriptError.denied) {
            try fixture.admit(.identifiers) { operation, _, _ in
                #expect(operation == .read)
                return .deny
            }
        }
        fixture.grants.clear(because: "test")
        #expect(!grant.isStillValid())
        #expect(throws: RebrabScriptError.denied) { try fixture.access.validate(.listItems(includingIcons: false), admission: grant) }
    }

    @Test("End Menu Bar Access, a lock or Zen withdraws a pending Allow")
    func withdrawal() {
        for change in 0 ..< 4 {
            let fixture = Fixture()
            #expect(throws: RebrabScriptError.denied) {
                try fixture.admit(.press("org.example:item", .right)) { operation, _, withdrawn in
                    #expect(operation == .press)
                    #expect(!withdrawn())
                    switch change {
                    case 0: fixture.grants.clear(because: "test")
                    case 1: fixture.atConsole = false
                    case 2: fixture.zen = true
                    default: fixture.enabled = false
                    }
                    #expect(withdrawn())
                    fixture.atConsole = true
                    fixture.enabled = true
                    fixture.zen = false
                    #expect(withdrawn())
                    return .allow
                }
            }
            #expect(!fixture.gate.isDialogUp)
        }
    }

    @Test("Consent text identifies the kind of action, never item IDs or script-supplied queries")
    func consentScope() throws {
        let id = UUID()
        let sensitive = "private-text"
        let commands: [RebrabScriptCommand] = [
            .press(sensitive, .optionLeft), .showItem(sensitive), .search(sensitive),
            .identifiers, .listProfiles, .applyProfile(id),
        ]
        for command in commands {
            let operation = try #require(command.operation)
            #expect(!operation.explanation.isEmpty)
            #expect(!operation.explanation.contains(sensitive))
        }
        #expect(RebrabScriptCommand.Operation.apply(id).explanation.contains(id.uuidString))
    }

    @Test("Every sender must belong to the unlocked console session")
    func provenance() {
        let fixture = Fixture()
        fixture.sender.replyAddress.auditSessionID = nil
        #expect(throws: RebrabScriptError.denied) { try fixture.admit(.settings) }
        fixture.sender.replyAddress.auditSessionID = 12
        #expect(throws: RebrabScriptError.denied) { try fixture.admit(.listItems(includingIcons: false)) }
        fixture.sender.replyAddress.auditSessionID = 42
        fixture.atConsole = false
        #expect(throws: RebrabScriptError.denied) { try fixture.admit(.settings) }
        fixture.atConsole = true
        fixture.sender = .manual(bundleIdentifier: "com.amanthanvi.rebrab")
        fixture.sender.replyAddress.auditSessionID = 42
        #expect(throws: RebrabScriptError.denied) { try fixture.admit(.identifiers) }
    }

    @Test("Bare actions need no Settings permission, supplied data and reads always do")
    func privacy() throws {
        let fixture = Fixture()
        fixture.enabled = false
        for command in [RebrabScriptCommand.section(.toggle), .section(.show), .section(.hide), .settings, .search("")] {
            #expect(try fixture.admit(command) == nil)
        }
        let sensitive: [RebrabScriptCommand] = [
            .listItems(includingIcons: false), .identifiers, .showItem("org.example:item"), .press("org.example:item", .left),
            .search("query"), .listProfiles, .applyProfile(UUID()),
        ]
        for command in sensitive {
            #expect(throws: RebrabScriptError.disabled) { try fixture.admit(command) }
        }
        fixture.enabled = true
        fixture.zen = true
        for command in sensitive + [.search("")] {
            #expect(throws: RebrabScriptError.zenActive) { try fixture.admit(command) }
        }
        #expect(try fixture.admit(.section(.hide)) == nil)
    }
}
