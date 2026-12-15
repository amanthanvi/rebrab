//
//  SettingsURIApprovalGateTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

/// How often, and for whom, the approval dialog may be raised (#140's plain-path hardening).
@MainActor
@Suite("Settings URI approval gate")
struct SettingsURIApprovalGateTests {
    /// A clock the test moves.
    final class Clock {
        var instant = ContinuousClock.now
        func advance(_ seconds: Int) { instant = instant.advanced(by: .seconds(seconds)) }
    }

    static let consoleSession: UInt32 = 100_015

    static func gate(_ clock: Clock, session: UInt32? = consoleSession, ownBundle: String? = "com.amanthanvi.rebrab") -> SettingsURIApprovalGate {
        SettingsURIApprovalGate(now: { clock.instant }, ownSession: session, ownBundleIdentifier: ownBundle)
    }

    static func sender(
        _ name: String = "com.example.app", team: String? = nil, hash: String? = "aa", session: UInt32? = consoleSession, path: String? = "/tmp/app.app"
    ) -> SettingsURISender {
        var sender = SettingsURISender(bundleIdentifier: name, teamIdentifier: team, codeHash: hash)
        sender.replyAddress.auditSessionID = session
        sender.replyAddress.bundleURL = path.map { URL(fileURLWithPath: $0) }
        return sender
    }

    private func gate(_ clock: Clock) -> SettingsURIApprovalGate { Self.gate(clock) }
    private func sender(_ name: String = "com.example.app", hash: String? = "aa", session: UInt32? = consoleSession) -> SettingsURISender {
        Self.sender(name, hash: hash, session: session)
    }

    // MARK: One dialog, the floor, the gap and the backoff

    @Test("A first request raises a dialog")
    func firstRaises() {
        #expect(gate(Clock()).evaluate(sender: sender()) == .raise)
    }

    @Test("A request while a dialog is up raises none")
    func oneDialogAtATime() {
        let gate = gate(Clock())
        gate.dialogWillShow()
        #expect(gate.isDialogUp)
        #expect(gate.evaluate(sender: sender("com.example.other")) == .refuse(.dialogUp))
    }

    @Test("No two dialogs open within 3 seconds, an Allow included")
    func floorAfterAnAllow() {
        let clock = Clock()
        let gate = gate(clock)
        gate.dialogWillShow()
        gate.dialogDidEnd(.allow, sender: sender())
        #expect(gate.evaluate(sender: sender("com.example.other")) == .refuse(.tooSoon))
        clock.advance(2)
        #expect(gate.evaluate(sender: sender("com.example.other")) == .refuse(.tooSoon))
        clock.advance(1)
        #expect(gate.evaluate(sender: sender("com.example.other")) == .raise)
    }

    @Test("The gap is 3 s, 3, 10, 30, 60 s and then 5 minutes as refusals follow one another")
    func gapsGrow() {
        let clock = Clock()
        let gate = gate(clock)
        #expect(gate.currentGap == .seconds(3))
        for (n, seconds) in [3, 10, 30, 60, 300, 300].enumerated() {
            gate.dialogWillShow()
            gate.dialogDidEnd(.deny, sender: sender("com.example.name\(n)"))
            #expect(gate.currentGap == .seconds(seconds), "after refusal \(n + 1)")
            let next = sender("com.example.fresh\(n)")
            clock.advance(seconds - 1)
            #expect(gate.evaluate(sender: next) == .refuse(.tooSoon), "after refusal \(n + 1), \(seconds - 1) s is too soon")
            clock.advance(1)
            #expect(gate.evaluate(sender: next) == .raise, "after refusal \(n + 1), \(seconds) s is enough")
        }
    }

    @Test("The same identity gets no dialog for 60 s after a Deny, and a different program under the name is not covered")
    func cooldownPerIdentity() {
        let clock = Clock()
        let gate = gate(clock)
        let refused = sender("com.example.app", hash: "aa")
        gate.dialogWillShow()
        gate.dialogDidEnd(.deny, sender: refused)
        clock.advance(4)
        #expect(gate.evaluate(sender: refused) == .refuse(.cooldown), "the gap has passed, the cooldown has not")
        #expect(gate.evaluate(sender: sender("com.example.app", hash: "bb")) == .raise, "another program is another identity")
        clock.advance(55)
        #expect(gate.evaluate(sender: refused) == .refuse(.cooldown), "59 s after the Deny")
        clock.advance(1)
        #expect(gate.evaluate(sender: refused) == .raise, "60 s after the Deny")
    }

    @Test("Expired cooldowns are forgotten")
    func cooldownsArePruned() {
        let clock = Clock()
        let gate = gate(clock)
        gate.dialogWillShow()
        gate.dialogDidEnd(.deny, sender: sender())
        #expect(gate.cooldownCount == 1)
        clock.advance(61)
        _ = gate.evaluate(sender: sender("com.example.other"))
        #expect(gate.cooldownCount == 0)
    }

    @Test("A dialog closed without an answer counts toward the gap and never toward the identity's cooldown")
    func closedUnanswered() {
        // No code on the plain path closes a dialog this way; the gate is built for the socket path that would.
        let clock = Clock()
        let gate = gate(clock)
        let who = sender()
        gate.dialogWillShow()
        gate.dialogDidEnd(.closedUnanswered, sender: who)
        gate.dialogWillShow()
        gate.dialogDidEnd(.closedUnanswered, sender: who)
        #expect(gate.refusalsInARow == 2)
        #expect(gate.currentGap == .seconds(10))
        #expect(gate.cooldownCount == 0)
        clock.advance(10)
        #expect(gate.evaluate(sender: who) == .raise, "no cooldown for the identity")
    }

    @Test("An Allow forgets the refusals and cooldowns but keeps the 3 s floor")
    func allowResets() {
        let clock = Clock()
        let gate = gate(clock)
        let refused = sender()
        gate.dialogWillShow()
        gate.dialogDidEnd(.deny, sender: refused)
        gate.dialogWillShow()
        gate.dialogDidEnd(.allow, sender: sender("com.example.other"))
        #expect(gate.refusalsInARow == 0)
        #expect(gate.cooldownCount == 0)
        #expect(gate.evaluate(sender: refused) == .refuse(.tooSoon), "the floor still holds")
        clock.advance(3)
        #expect(gate.evaluate(sender: refused) == .raise)
    }

    @Test("An explicit reset forgets everything, the floor too")
    func resetForgetsEverything() {
        let gate = gate(Clock())
        gate.dialogWillShow()
        gate.dialogDidEnd(.deny, sender: sender())
        gate.reset()
        #expect(gate.refusalsInARow == 0)
        #expect(gate.evaluate(sender: sender()) == .raise)
    }

    // MARK: The console session

    @Test("A sender in another session, or whose session can't be read, raises no dialog, and neither does an unreadable own session")
    func consoleSessionFailsClosed() {
        let clock = Clock()
        #expect(Self.gate(clock).evaluate(sender: sender(session: 100_022)) == .refuse(.notConsoleSession))
        #expect(Self.gate(clock).evaluate(sender: sender(session: nil)) == .refuse(.notConsoleSession), "an event with no token")
        #expect(Self.gate(clock, session: nil).evaluate(sender: sender(session: Self.consoleSession)) == .refuse(.notConsoleSession))
        #expect(Self.gate(clock).evaluate(sender: sender(session: Self.consoleSession)) == .raise)
        #expect(!SettingsURIApprovalGate.sessionAllows(senderSession: nil, ownSession: nil))
    }

    @Test("An own session that can't be read is logged when a request is refused for it, and a sender in another session is not")
    func unreadableOwnSessionIsLogged() {
        let clock = Clock()
        let unreadable = Self.gate(clock, session: nil)
        #expect(!unreadable.loggedUnknownOwnSession)
        #expect(unreadable.evaluate(sender: sender(session: Self.consoleSession)) == .refuse(.notConsoleSession))
        #expect(unreadable.loggedUnknownOwnSession)
        let readable = Self.gate(clock)
        #expect(readable.evaluate(sender: sender(session: 100_022)) == .refuse(.notConsoleSession))
        #expect(!readable.loggedUnknownOwnSession)
    }

    @Test("The Debug-only manual sender is in this session")
    func manualSenderIsInThisSession() {
        let manual = SettingsURISender.manual(bundleIdentifier: "com.example.manual")
        #expect(manual.replyAddress.auditSessionID == SettingsURIApprovalGate.ownAuditSession)
        #expect(SettingsURIApprovalGate.ownAuditSession != nil)
    }

    @Test("The audit session of a token is read from its seventh word")
    func sessionFromToken() {
        var words = [UInt32](repeating: 0, count: 8)
        words[5] = 4242
        words[6] = 100_015
        let token = words.withUnsafeBytes { Data($0) }
        #expect(SettingsURISender.auditSessionID(fromAuditToken: token) == 100_015)
        #expect(SettingsURISender.auditSessionID(fromAuditToken: Data(count: 12)) == nil)
    }

    // MARK: Claims to be Rebrab

    @Test("A sender that claims Rebrab's own identifier, and was not trusted, gets no dialog")
    func impersonation() {
        let gate = gate(Clock())
        #expect(gate.evaluate(sender: sender("com.amanthanvi.rebrab")) == .refuse(.impersonation))
        #expect(gate.evaluate(sender: sender("com.amanthanvi.rebrab.module.triggers")) == .refuse(.impersonation))
        #expect(gate.evaluate(sender: sender("com.amanthanvi.rebrab.dev")) == .refuse(.impersonation), "another build of Rebrab")
        #expect(gate.evaluate(sender: sender("com.amanthanvi.rebrab-test")) == .refuse(.impersonation))
        #expect(gate.evaluate(sender: sender("com.amanthanvi.rebrab.dev.module.triggers")) == .refuse(.impersonation))
        #expect(gate.evaluate(sender: sender("com.thaw.floe")) == .refuse(.impersonation), "a partner that was not trusted as one")
        #expect(gate.evaluate(sender: sender("com.amanthanvi.rebrabish")) == .raise)
    }

    // MARK: Programs that can't be approved

    @Test("Script hosts and shells are refused by executable name, version and signing identifier", arguments: [
        ("/usr/bin/python3", nil), ("python3.12", nil), ("python3.12m", nil), ("pypy3", nil), ("luajit", nil), ("perl5.34.1", nil),
        ("node18", nil), ("bash", nil), ("osascript", nil), ("nc", nil), ("ruby", nil), ("tclsh", nil), ("expect", nil),
        ("tool", "com.apple.python3"), ("tool", "python3-5555aaaa"), ("tool", "org.python.python"), ("tool", "node"),
        ("tool", "com.apple.swift-frontend"), ("tool", "com.tcltk.tclsh"), ("tool", "com.apple.jsc"), ("tool", "com.apple.expect"),
        ("python3.12m", nil), ("php8", nil), ("lua5.4", nil),
    ] as [(String, String?)])
    func interpreters(name: String, identifier: String?) {
        #expect(SettingsURIApprovalGate.isUnapprovable(executableName: name, signingIdentifier: identifier))
    }

    @Test("/usr/bin/open, which only passes a request on, is refused by its signing identifier")
    func proxyIsRefused() {
        #expect(SettingsURIApprovalGate.isUnapprovable(executableName: "open", signingIdentifier: "com.apple.open"))
        #expect(!SettingsURIApprovalGate.isUnapprovable(executableName: "Notes", signingIdentifier: "com.apple.Notes"))
        // The Shortcuts tool runs a shortcut a person made, so it stays approvable.
        #expect(!SettingsURIApprovalGate.isUnapprovable(executableName: "shortcuts", signingIdentifier: "com.apple.shortcuts.ShortcutsCommandLine"))
    }

    @Test("Ordinary programs are not script hosts, whatever they are called around the word", arguments: [
        ("Rebrab Dev.app", "com.amanthanvi.rebrab.dev"), ("rebrabctl", "rebrabctl-5555aaaa"), ("Notes.app", "com.apple.Notes"),
        ("nodemon", "com.example.nodemon"), ("pythonista", "com.omz-software.Pythonista3"), ("shell-helper", "com.example.shellhelper"),
        ("Node-RED", "org.nodered.node-red"), ("SH-Tools", "com.example.sh-tools"), ("Lua-Studio", "com.example.lua-studio"),
        ("Pythonista3", "com.omz-software.Pythonista3"), ("Perlman", "com.example.perlman"), ("Perla", "com.example.perla"),
        ("Nodes", "com.example.nodes"), ("Dash", "com.kapeli.dashdoc"), ("Fish", "com.example.fishy"), ("Bun", "com.example.bunny"),
    ])
    func notInterpreters(name: String, identifier: String) {
        #expect(!SettingsURIApprovalGate.isUnapprovable(executableName: name, signingIdentifier: identifier, isAppBundle: true))
        // A bare tool is judged by its name too, which is why only the bare words below are refused.
        if !["Dash", "Fish", "Bun"].contains(name) {
            #expect(!SettingsURIApprovalGate.isUnapprovable(executableName: name, signingIdentifier: identifier))
        }
    }

    @Test("A dash is cut only before a hash of eight or more hex digits")
    func baseNames() {
        #expect(SettingsURIApprovalGate.baseName("python3-5555aaaa") == "python3")
        #expect(SettingsURIApprovalGate.baseName("/usr/bin/Python3") == "python3")
        #expect(SettingsURIApprovalGate.baseName("Node-RED") == "node-red")
        #expect(SettingsURIApprovalGate.baseName("tool-abc") == "tool-abc")
    }

    @Test("A bare tool is judged by its main executable's name too; an app only by its signing identifier")
    func mainExecutableCounts() {
        var tool = Self.sender("wrapper-5555aaaa", path: "/usr/local/bin/wrapper")
        #expect(!tool.isUnapprovable)
        tool.replyAddress.mainExecutableName = "python3"
        #expect(tool.executableName == "python3")
        #expect(tool.isUnapprovable)
        #expect(gate(Clock()).evaluate(sender: tool) == .refuse(.interpreter))
        // An app whose executable is called Python or Fish is an app: the name is its maker's choice.
        var app = Self.sender("com.example.launcher", path: "/Applications/Launcher.app")
        app.replyAddress.mainExecutableName = "python3"
        #expect(!app.isUnapprovable)
        app.replyAddress.signingIdentifier = "com.apple.python3"
        #expect(app.isUnapprovable, "its signing identifier still counts")
    }

    @Test("Executable and signing identifier are read from the signing information")
    func signingInformation() {
        let info: [String: Any] = [
            kSecCodeInfoIdentifier as String: "com.example.tool",
            kSecCodeInfoMainExecutable as String: URL(fileURLWithPath: "/usr/local/bin/python3"),
            kSecCodeInfoPlatformIdentifier as String: NSNumber(value: 1),
        ]
        let sender = SettingsURISender.identity(fromSigningInfo: info, isAppleSigned: false)
        #expect(sender?.replyAddress.mainExecutableName == "python3")
        #expect(sender?.replyAddress.signingIdentifier == "com.example.tool")
    }

    @Test("A platform identifier counts only under Apple's anchor: the byte is the signer's to write")
    func platformNeedsApple() {
        let info: [String: Any] = [kSecCodeInfoIdentifier as String: "com.apple.shortcuts.ShortcutsCommandLine", kSecCodeInfoPlatformIdentifier as String: NSNumber(value: 1)]
        #expect(SettingsURISender.identity(fromSigningInfo: info, isAppleSigned: false)?.replyAddress.isPlatformBinary == false)
        #expect(SettingsURISender.identity(fromSigningInfo: info, isAppleSigned: true)?.replyAddress.isPlatformBinary == true)
        let noPlatform: [String: Any] = [kSecCodeInfoIdentifier as String: "com.apple.something"]
        #expect(SettingsURISender.identity(fromSigningInfo: noPlatform, isAppleSigned: true)?.replyAddress.isPlatformBinary == false)
    }

    @Test("The requirement is exactly `anchor apple`: the generic one admits Developer ID and Apple Development certificates")
    func appleRequirementText() {
        #expect(SettingsURISender.appleAnchorRequirement == "anchor apple")
        #expect(!SettingsURISender.appleAnchorRequirement.contains("generic"))
    }

    @Test("Apple's signature is only asked about when the platform byte is set")
    func appleSignatureIsLazy() {
        var asked = 0
        let noPlatform: [String: Any] = [kSecCodeInfoIdentifier as String: "com.example.tool"]
        _ = SettingsURISender.identity(fromSigningInfo: noPlatform, isAppleSigned: { asked += 1; return true }())
        #expect(asked == 0)
        let platform: [String: Any] = [kSecCodeInfoIdentifier as String: "com.example.tool", kSecCodeInfoPlatformIdentifier as String: NSNumber(value: 1)]
        _ = SettingsURISender.identity(fromSigningInfo: platform, isAppleSigned: { asked += 1; return true }())
        #expect(asked == 1)
    }

    @Test("A program whose location is unknown is a bare tool, so its executable's name counts")
    func unknownLocationIsABareTool() {
        var host = SettingsURISender(bundleIdentifier: "wrapper", teamIdentifier: nil, codeHash: "aa")
        host.replyAddress.mainExecutableName = "python3"
        #expect(host.replyAddress.bundleURL == nil)
        #expect(host.isUnapprovable)
        host.replyAddress.bundleURL = URL(fileURLWithPath: "/Applications/Wrapper.app")
        #expect(!host.isUnapprovable, "as an app it is judged by its signing identifier")
    }

    @Test("Script Editor, Automator and its command-line tool pass requests on and can't be approved; Shortcuts can")
    func appleAutomationTools() {
        for id in ["com.apple.ScriptEditor2", "com.apple.Automator", "com.apple.automatorCLI", "com.apple.open"] {
            #expect(SettingsURIApprovalGate.isUnapprovable(executableName: nil, signingIdentifier: id, isAppBundle: true), "\(id)")
        }
        for id in ["com.apple.shortcuts", "com.apple.shortcuts.ShortcutsCommandLine"] {
            #expect(!SettingsURIApprovalGate.isUnapprovable(executableName: "shortcuts", signingIdentifier: id))
        }
        var shortcuts = Self.sender("com.apple.shortcuts.ShortcutsCommandLine", path: "/usr/bin/shortcuts")
        shortcuts.replyAddress.signingIdentifier = "com.apple.shortcuts.ShortcutsCommandLine"
        #expect(shortcuts.runsShortcuts)
        #expect(!Self.sender("com.example.other").runsShortcuts)
    }

    @Test("Apple's anchor is true for a system program and false for code Apple didn't sign")
    func appleAnchor() {
        #expect(SettingsURISender.isAppleSigned(atPath: "/bin/ls"))
        #expect(!SettingsURISender.isAppleSigned(atPath: Bundle.main.bundleURL.path), "this test host is not signed by Apple")
        #expect(!SettingsURISender.isAppleSigned(atPath: "/nonexistent/program"))
    }

    @Test("A script host is refused before anything else")
    func interpreterFirst() {
        let gate = gate(Clock())
        gate.dialogWillShow()
        #expect(gate.evaluate(sender: Self.sender(path: "/usr/bin/python3")) == .refuse(.interpreter))
    }

    @Test("An existing grant to a bare tool whose executable is a script host is no longer honoured", .scratchDefaults)
    func existingGrantByExecutable() {
        var tool = SettingsURISender(bundleIdentifier: "wrapped-tool-\(UUID().uuidString)", teamIdentifier: nil, codeHash: "aa")
        tool.replyAddress.bundleURL = URL(fileURLWithPath: "/usr/local/bin/wrapped-tool")
        tool.replyAddress.mainExecutableName = "python3.12"
        SettingsURIHandler.addToWhitelist(bundleId: tool.bundleIdentifier, codeHash: "aa")
        #expect(!SettingsURIHandler.isWhitelisted(sender: tool, builtInTrust: { _ in false }))
    }

    @Test("A script host asking is stopped with its own reason, before anyone is asked", .scratchDefaults)
    func interpreterStopsWithItsOwnReason() {
        var asked = 0
        let host = Self.sender("tool-5555aaaa", path: "/usr/bin/python3")
        let admission = SettingsURIHandler.admit(SettingsURIRequest(route: .authorize), identity: host) { _ in asked += 1; return true }
        #expect(admission == .stop("can't be approved: a script host or proxy"))
        #expect(asked == 0)
    }

    @Test("An existing grant to a script host is no longer honoured", .scratchDefaults)
    func existingInterpreterGrant() {
        var host = SettingsURISender(bundleIdentifier: "com.apple.python3", teamIdentifier: nil, codeHash: "aa")
        host.replyAddress.signingIdentifier = "com.apple.python3"
        SettingsURIHandler.addToWhitelist(bundleId: host.bundleIdentifier, codeHash: "aa")
        #expect(!SettingsURIHandler.isWhitelisted(sender: host, builtInTrust: { _ in false }))
        let ordinary = SettingsURISender(bundleIdentifier: "com.example.ordinary.\(UUID().uuidString)", teamIdentifier: nil, codeHash: "aa")
        SettingsURIHandler.addToWhitelist(bundleId: ordinary.bundleIdentifier, codeHash: "aa")
        #expect(SettingsURIHandler.isWhitelisted(sender: ordinary, builtInTrust: { _ in false }))
    }

    @Test("A list entry for a script host says it can't be approved")
    func listEntryLabel() {
        let python = PrivacySettings.WhitelistedApp(bundleId: "com.apple.python3", appName: nil, icon: nil)
        let ordinary = PrivacySettings.WhitelistedApp(bundleId: "com.example.ordinary", appName: nil, icon: nil)
        #expect(python.cannotBeApproved)
        #expect(!ordinary.cannotBeApproved)
    }

    // MARK: A pin mismatch

    @Test("An approved identifier whose code hash or team changed is a mismatch; an unlisted one and the approved program are not", .scratchDefaults)
    func pinMismatch() {
        let name = "com.example.pin.\(UUID().uuidString)"
        let program = Self.sender(name, hash: "aa")
        #expect(!SettingsURIHandler.isPinMismatch(sender: program))
        SettingsURIHandler.addToWhitelist(bundleId: name, codeHash: "aa")
        #expect(!SettingsURIHandler.isPinMismatch(sender: program))
        #expect(SettingsURIHandler.isPinMismatch(sender: Self.sender(name, hash: "bb")))
        #expect(SettingsURIHandler.isPinMismatch(sender: Self.sender(name, team: "OTHERTEAM", hash: "aa")))
    }
}
