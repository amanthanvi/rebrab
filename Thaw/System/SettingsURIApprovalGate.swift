//
//  SettingsURIApprovalGate.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation

/// Where the approval dialog is raised, how often and for whom (#140's plain-path hardening).
///
/// A program that wants an approval chooses its own name, so a loop of senders could raise a dialog each time and
/// wear the person down. The gate keeps that bounded: one dialog at a time, never two within 3 seconds of each other
/// (an Allow included), a gap that grows with every refusal, a cooldown for an identity that was just refused, no
/// dialog for a request from another login session (an SSH session can't put a dialog on the console) or one whose
/// session can't be read, and none for a script host or a program that only passes requests on.
@MainActor
@Observable
final class SettingsURIApprovalGate {
    static let shared = SettingsURIApprovalGate()

    /// Why no dialog was raised.
    enum Refusal: Equatable {
        /// Another dialog is up.
        case dialogUp
        /// Too soon after the last dialog; the gap grows with every refusal.
        case tooSoon
        /// This identity was just refused.
        case cooldown
        /// The sender isn't in Rebrab's own login session, or its session (or Rebrab's) can't be read.
        case notConsoleSession
        /// A script host, shell or proxy, which can't be approved (the path is shown for the rest).
        case interpreter
        /// It claims an identifier that belongs to Rebrab itself but is not Rebrab.
        case impersonation
    }

    enum Decision: Equatable {
        case raise
        case refuse(Refusal)
    }

    /// How a dialog ended.
    enum Answer: Equatable {
        case allow
        case deny
        /// Closed without the person's answer: it timed out, or its sender left. It counts toward the backoff, never
        /// toward the identity's cooldown. Nothing on the plain path closes a dialog this way; the socket path would.
        case closedUnanswered
    }

    /// The minimum gap between two dialogs: 3 s at first and after a single refusal, then longer with every
    /// refusal in a row since the last Allow.
    static let gaps: [Duration] = [.seconds(3), .seconds(10), .seconds(30), .seconds(60), .seconds(300)]
    /// How long an identity is answered with no dialog after the person refused it.
    static let cooldown: Duration = .seconds(60)

    private(set) var isDialogUp = false
    private(set) var refusalsInARow = 0
    private var lastDialogEnd: ContinuousClock.Instant?
    private var cooldowns: [String: ContinuousClock.Instant] = [:]
    private let now: () -> ContinuousClock.Instant
    private let ownSession: UInt32?
    private let ownBundleIdentifier: String?
    private(set) var loggedUnknownOwnSession = false

    init(
        now: @escaping () -> ContinuousClock.Instant = { .now },
        ownSession: UInt32? = SettingsURIApprovalGate.ownAuditSession,
        ownBundleIdentifier: String? = Bundle.main.bundleIdentifier
    ) {
        self.now = now
        self.ownSession = ownSession
        self.ownBundleIdentifier = ownBundleIdentifier
    }

    /// How many identities are in a cooldown (expired ones leave at the next evaluation).
    var cooldownCount: Int { cooldowns.count }

    /// The gap that applies now.
    var currentGap: Duration {
        Self.gaps[min(max(refusalsInARow - 1, 0), Self.gaps.count - 1)]
    }

    /// The identifiers of Rebrab's three builds. A sender claiming any of them, or a module of any, is not Rebrab.
    nonisolated static let rebrabBundleIdentifiers = ["com.amanthanvi.rebrab", "com.amanthanvi.rebrab.dev", "com.amanthanvi.rebrab-test"]

    /// Whether identifier is Rebrab's own: this app's, any build's, or a partner's or module's under any of them. Only a
    /// built-in trusted sender may use one. `admit` checks it for every other sender before the approvals list decides
    /// (#159), and the gate again before a dialog.
    static func claimsToBeRebrab(_ identifier: String, ownBundleIdentifier: String?) -> Bool {
        let own = [ownBundleIdentifier].compactMap(\.self) + rebrabBundleIdentifiers
        return own.contains { identifier == $0 || SettingsURIHandler.isBuiltInBundleID(identifier, ownBundleID: $0) }
    }

    /// Whether a dialog may be raised for this sender. The first refusing rule wins.
    func evaluate(sender: SettingsURISender) -> Decision {
        if sender.isUnapprovable {
            return .refuse(.interpreter)
        }
        // A sender that claims the identifier of any Rebrab build, a partner or a module, and was not trusted as one, is not it.
        if Self.claimsToBeRebrab(sender.bundleIdentifier, ownBundleIdentifier: ownBundleIdentifier) {
            return .refuse(.impersonation)
        }
        if !Self.sessionAllows(senderSession: sender.replyAddress.auditSessionID, ownSession: ownSession) {
            if ownSession == nil, !loggedUnknownOwnSession {
                loggedUnknownOwnSession = true
                SettingsURIHandler.diagLog.warning("Settings URI: Rebrab's own login session can't be read, so no approval dialog is raised")
            }
            return .refuse(.notConsoleSession)
        }
        if isDialogUp {
            return .refuse(.dialogUp)
        }
        let current = now()
        cooldowns = cooldowns.filter { current < $0.value }
        if cooldowns[Self.identityKey(sender)] != nil {
            return .refuse(.cooldown)
        }
        if let lastDialogEnd, lastDialogEnd.duration(to: current) < currentGap {
            return .refuse(.tooSoon)
        }
        return .raise
    }

    func dialogWillShow() {
        isDialogUp = true
    }

    /// Returns once no approval dialog is up: at once when none is.
    func dialogClosed() async {
        for await up in Observations({ self.isDialogUp }) where !up {
            return
        }
    }

    /// Records how a dialog ended. Every end starts the 3 s floor, an Allow included.
    func dialogDidEnd(_ answer: Answer, sender: SettingsURISender) {
        isDialogUp = false
        let current = now()
        lastDialogEnd = current
        switch answer {
        case .allow:
            resetRefusals()
        case .deny:
            refusalsInARow += 1
            cooldowns[Self.identityKey(sender)] = current + Self.cooldown
        case .closedUnanswered:
            refusalsInARow += 1
        }
    }

    /// Forgets the refusals and cooldowns, keeping the time of the last dialog so the 3 s floor still holds.
    func resetRefusals() {
        refusalsInARow = 0
        cooldowns.removeAll()
    }

    /// Forgets everything. Called when the approvals list is changed by an explicit action (an app added or removed in
    /// Privacy, by way of the app, never by watching the stored list); never because a settings page appeared.
    func reset() {
        resetRefusals()
        lastDialogEnd = nil
    }

    /// An identity is a name and what it is pinned to, so a different program using a refused name isn't covered
    /// by that name's cooldown.
    static func identityKey(_ sender: SettingsURISender) -> String {
        [sender.bundleIdentifier, sender.teamIdentifier ?? "", sender.codeHash ?? ""].joined(separator: "\u{1F}")
    }

    // MARK: Session

    /// Whether a sender in senderSession may be asked of the person at the console. It fails closed: a session that can't
    /// be read, the sender's or Rebrab's own, means no dialog. The kernel stamps a token on every real event, so
    /// refusing one without costs nothing.
    nonisolated static func sessionAllows(senderSession: UInt32?, ownSession: UInt32?) -> Bool {
        guard let senderSession, let ownSession else { return false }
        return senderSession == ownSession
    }

    /// This process's audit session identifier, read from its own audit token.
    nonisolated static var ownAuditSession: UInt32? {
        var token = audit_token_t()
        var count = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &token) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        // Word 6 is the audit session ID, as audit_token_to_asid in libbsm (<bsm/libbsm.h>) reads it. That function would
        // be the way to read it, but it lives in libbsm, which this target doesn't link.
        return token.val.6
    }

    // MARK: Programs that can't be approved

    /// Names a script host or shell goes by, whole. Approving one would approve whatever script it is fed.
    nonisolated static let interpreterNames: Set<String> = [
        "sh", "bash", "zsh", "dash", "ksh", "csh", "tcsh", "fish", "pwsh", "tclsh", "expect",
        "php", "node", "nodejs", "deno", "bun", "osascript", "nc", "ncat", "netcat", "socat", "jsc", "rscript",
        "swift-frontend",
    ]

    /// Language families, which carry a version: `python3.12`, `python3.12m`, `pypy3`, `luajit`, `perl5.34.1`, `node18`.
    /// `Pythonista`, `Perla`, `Nodes`, `nodemon` and `Node-RED` are not members.
    private nonisolated static let families = ["python", "pypy", "ruby", "perl", "lua", "luajit", "node", "php"]

    /// Signing identifiers of programs that only pass a request on, so approving one approves whatever runs through it:
    /// - `com.apple.open`: `/usr/bin/open` sends any URL for any program;
    /// - `com.apple.ScriptEditor2`: runs any AppleScript, which can `open location` a `rebrab://` URL;
    /// - `com.apple.Automator` and `com.apple.automatorCLI`: run any workflow.
    /// Decision (the council, #158 round 3): Shortcuts is **not** one. It runs shortcuts the person wrote, so it stays
    /// approvable, and its dialog says "Any shortcut you run can use this to control Rebrab".
    nonisolated static let proxyIdentifiers: Set<String> = [
        "com.apple.open", "com.apple.ScriptEditor2", "com.apple.Automator", "com.apple.automatorCLI",
    ]

    /// Whether the program is a script host, shell or proxy, by its signing identifier and, for a bare tool, its executable
    /// name. An app bundle is judged by its signing identifier alone: its executable is called whatever its maker likes
    /// (`Dash`, `Fish`, `Bun` are apps).
    nonisolated static func isUnapprovable(executableName: String?, signingIdentifier: String?, isAppBundle: Bool = false) -> Bool {
        if let signingIdentifier, proxyIdentifiers.contains(signingIdentifier) { return true }
        let names = [isAppBundle ? nil : executableName, signingIdentifier.map { String($0.split(separator: ".").last ?? "") }]
        return names.contains { candidate in
            guard let candidate else { return false }
            let name = baseName(candidate)
            return interpreterNames.contains(name) || isFamilyMember(name)
        }
    }

    private nonisolated static func isFamilyMember(_ name: String) -> Bool {
        families.contains { family in
            guard name.hasPrefix(family) else { return false }
            var rest = Substring(name.dropFirst(family.count))
            if family == "python", rest.last == "m" { rest = rest.dropLast() }
            return rest.allSatisfy { $0.isNumber || $0 == "." }
        }
    }

    /// A program name with its path cut, lowercased, and an ad-hoc hash suffix cut (`python3-5555aaaa`). A dash is cut only
    /// before a run of eight or more hex digits, so `Node-RED` and `SH-Tools` stay whole.
    nonisolated static func baseName(_ raw: String) -> String {
        var name = raw.split(separator: "/").last.map(String.init)?.lowercased() ?? ""
        if let suffix = name.firstMatch(of: /-[0-9a-f]{8,}$/) {
            name.removeSubrange(suffix.range)
        }
        return name
    }
}
