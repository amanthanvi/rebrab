//
//  SettingsURIHandler+ApprovalDialog.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

/// Asking the person about a sender: what is checked before the dialog, and what the dialog is for.
extension SettingsURIHandler {
    /// Typed public log code for `Admission.stop` so rewording English text never degrades logging silently.
    nonisolated enum StopCode: String, Equatable, Sendable {
        case widgetsOnly = "widgets-only"
        case invalidRequest = "invalid-request"
        case unapprovableSender = "unapprovable-sender"
        case impersonatesRebrab = "impersonates-rebrab"
        case zenActive = "zen-active"
        case notApproved = "not-approved"
        case menuBarAccessRefused = "menu-bar-access-refused"
        case clearedWhileAsking = "cleared-while-asking"
        case stopped = "stopped"
    }

    /// What to do with a request once its sender is known.
    enum Admission: Equatable {
        /// The sender is approved: run the request.
        case run
        /// The request only asked to be authorized; that is all there was to do.
        case authorizedOnly
        /// Turn it away, for this reason and typed log code.
        case stop(String, code: StopCode = .stopped)

        static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case (.run, .run), (.authorizedOnly, .authorizedOnly): true
            case let (.stop(left, _), .stop(right, _)): left == right
            default: false
            }
        }
    }

    /// Dispatch-level admission that carries the route-bound `DeputyAdmission` (nil for
    /// non-deputy routes and built-in trusted senders) across async handoffs (#399).
    enum RouteAdmission {
        case run(DeputyAdmission?)
        case authorizedOnly
        case stop(String, code: StopCode = .stopped)

        var admission: Admission {
            switch self {
            case .run: .run
            case .authorizedOnly: .authorizedOnly
            case let .stop(reason, code): .stop(reason, code: code)
            }
        }
    }

    /// The Widgets module's bundle ID under this app's: the only sender that may ask for what is playing.
    static func widgetsModuleBundleID(ownBundleID: String?) -> String? {
        ownBundleID.map { $0 + ModuleLaunchEnvironment.moduleBundleSeparator + "widgets" }
    }

    /// Decides whether a request from a known sender runs. The two Now Playing routes come first: only the Widgets module,
    /// by its exact bundle ID **and** a built-in trusted signature (this app's team), runs them, and everyone else is
    /// turned away with no dialog and no whitelist, whatever the Settings URI switch says. Every other route keeps its
    /// order: a request is turned away **before** the sender is asked anything when `refusal` gives a reason; the four
    /// that press or read other apps' menu bar items go to `admitDeputyForDispatch`, where the list counts for nothing (#159); and
    /// for the rest an approved sender runs it, and anyone else is asked, through the gate.
    /// - Parameters:
    ///   - builtInTrust: the signature check, `isBuiltInTrustedSender` in the app and a stand-in in a test.
    ///   - ownBundleID: this app's bundle ID, which names the Widgets module and Rebrab's own identifiers.
    ///   - isZenModeActive: whether Zen Mode is on, the app's own state; a stand-in in a test.
    ///   - prompt: asks the person about the settings routes. Nil asks through `consent`'s gate, ordinary attempt owner
    ///     and switch (#414); a stand-in in a test.
    ///   - deputyGrants: the kept yeses for the menu bar routes; the app's, or a test's.
    ///   - askDeputy: asks the person about a menu bar route. Nil asks through `consent`'s gate and deputyGrants.
    ///   - consent: what the default dialogs are bound to; only its dialog runner is a stand-in in a test.
    static func admit(
        forDispatch request: SettingsURIRequest,
        identity: SettingsURISender,
        builtInTrust: (SettingsURISender) -> Bool = { isBuiltInTrustedSender($0) },
        ownBundleID: String? = Bundle.main.bundleIdentifier,
        isZenModeActive: () -> Bool = { false },
        prompt: ((SettingsURISender) -> Bool)? = nil,
        deputyGrants: SettingsURIDeputyGrants = .shared,
        askDeputy: ((SettingsURISender, SettingsURIDeputyRoute) -> Bool)? = nil,
        consent: ConsentContext = ConsentContext()
    ) -> RouteAdmission {
        let prompt = prompt ?? { consent.promptForAuthorization(sender: $0) }
        let askDeputy = askDeputy ?? { consent.promptForDeputy(sender: $0, route: $1, grants: deputyGrants) }
        if request.isNowPlayingRoute {
            guard identity.bundleIdentifier == widgetsModuleBundleID(ownBundleID: ownBundleID), builtInTrust(identity) else {
                return .stop("only the Widgets module may ask for what is playing", code: .widgetsOnly)
            }
        }
        if let refused = refusal(of: request, identity: identity, builtInTrust: builtInTrust, ownBundleID: ownBundleID, isZenModeActive: isZenModeActive) {
            return .stop(refused.reason, code: refused.code)
        }
        if request.route == .authorize {
            if !isWhitelisted(sender: identity, builtInTrust: builtInTrust) {
                _ = prompt(identity)
            }
            return .authorizedOnly
        }
        if let deputy = request.deputyRoute {
            return admitDeputyForDispatch(
                deputy, identity: identity, isBuiltIn: builtInTrust(identity), grants: deputyGrants, ask: askDeputy, isZenModeActive: isZenModeActive
            )
        }
        if !isWhitelisted(sender: identity, builtInTrust: builtInTrust), !prompt(identity) {
            // A request that is not approved, or a dialog declined or not raised, fails silently.
            return .stop("not approved", code: .notApproved)
        }
        // Zen Mode may have started while the dialog was up: what it would show is turned away after all (MB-REV-016).
        if turnedAwayForZen(request, isZenModeActive: isZenModeActive) {
            return .stop(zenRefusal, code: .zenActive)
        }
        return .run(nil)
    }

    static func admit(
        _ request: SettingsURIRequest,
        identity: SettingsURISender,
        builtInTrust: (SettingsURISender) -> Bool = { isBuiltInTrustedSender($0) },
        ownBundleID: String? = Bundle.main.bundleIdentifier,
        isZenModeActive: () -> Bool = { false },
        prompt: ((SettingsURISender) -> Bool)? = nil,
        deputyGrants: SettingsURIDeputyGrants = .shared,
        askDeputy: ((SettingsURISender, SettingsURIDeputyRoute) -> Bool)? = nil,
        consent: ConsentContext = ConsentContext()
    ) -> Admission {
        admit(
            forDispatch: request,
            identity: identity,
            builtInTrust: builtInTrust,
            ownBundleID: ownBundleID,
            isZenModeActive: isZenModeActive,
            prompt: prompt,
            deputyGrants: deputyGrants,
            askDeputy: askDeputy,
            consent: consent
        ).admission
    }

    /// Whether Zen Mode turns the request away now: a plain reveal, or Search with text, which lists hidden items' names
    /// and pictures as the bare search link does (MB-REV-016). A hold is not turned away; it is kept and shown when Zen
    /// ends (#245).
    static func turnedAwayForZen(_ request: SettingsURIRequest, isZenModeActive: () -> Bool) -> Bool {
        (request.isPlainReveal || request.isPrefilledSearch) && isZenModeActive()
    }

    /// Why a request is turned away before the list or the person is asked, the first that applies: it can't succeed; its
    /// sender is a script host or proxy; its sender uses an identifier of Rebrab's or a module's without being built in,
    /// which the list, written by any program running as the user, must never let through (#159); or it is a plain
    /// reveal while Zen is on. nil when it goes on. The signature check runs only for an identifier that is Rebrab's.
    private static func refusal(
        of request: SettingsURIRequest,
        identity: SettingsURISender,
        builtInTrust: (SettingsURISender) -> Bool,
        ownBundleID: String?,
        isZenModeActive: () -> Bool
    ) -> (reason: String, code: StopCode)? {
        if let invalid = invalidReason(for: request.route) {
            return ("invalid request: \(invalid)", .invalidRequest)
        }
        if identity.isUnapprovable {
            return ("can't be approved: a script host or proxy", .unapprovableSender)
        }
        if SettingsURIApprovalGate.claimsToBeRebrab(identity.bundleIdentifier, ownBundleIdentifier: ownBundleID), !builtInTrust(identity) {
            return ("claims to be Rebrab or one of its modules", .impersonatesRebrab)
        }
        // Zen Mode locks reveal gestures, and a request to reveal is one: turned away before anyone is asked, so no
        // dialog comes up in a call, and again after the dialog (admit).
        if turnedAwayForZen(request, isZenModeActive: isZenModeActive) {
            return (zenRefusal, .zenActive)
        }
        return nil
    }

    /// Whether the sender's identifier is approved but this isn't the program that was approved: its team, or for code
    /// without one its code hash, no longer matches the grant.
    static func isPinMismatch(sender: SettingsURISender) -> Bool {
        let whitelist = Defaults.stringArray(forKey: .settingsURIWhitelist) ?? []
        guard whitelist.contains(sender.bundleIdentifier) else { return false }
        return differsFromGrant(sender, bundleId: sender.bundleIdentifier)
    }

    /// Whether identity isn't the program the approval for bundleId is pinned to: another team, or for code without one
    /// another code hash, or no pin at all. Privacy marks a row with it for the app installed under that identifier.
    static func differsFromGrant(_ identity: SettingsURISender, bundleId: String) -> Bool {
        !identity.matchesGrant(
            storedTeamIdentifier: loadIdentityMap(.settingsURISigningIdentities)[bundleId],
            storedCodeHash: loadIdentityMap(.settingsURICodeHashes)[bundleId]
        )
    }

    /// Why a request is turned away before anyone is asked about it: it can't succeed. It is malformed, names a setting
    /// that doesn't exist or can't be written, gives a value that doesn't parse, or names a display that isn't known; or it
    /// asks to list or press menu bar items without the parameter the launcher needs to do anything with it.
    /// nil when it should go on. The handler's own checks decide each case.
    static func invalidReason(for route: SettingsURIRoute) -> String? {
        switch route {
        case let .malformed(host):
            "\(host) is missing required parameters"
        case let .set(key, value, displayUUID):
            setProblem(key: canonicalKey(key), value: value, displayUUID: displayUUID)
        case let .toggle(key, displayUUID):
            toggleProblem(key: canonicalKey(key), displayUUID: displayUUID)
        case let .launcher(operation, query) where operation == .listItems || operation == .activateItem:
            LauncherURIRequest(operation: operation, query: query).missingParameter.map { "\(operation.rawValue) needs \($0)" }
        default:
            nil
        }
    }

    private static func setProblem(key: String, value: String, displayUUID: String?) -> String? {
        guard isValidSettingsKey(key) else { return "unknown setting" }
        if perDisplayKeys.contains(key) {
            return perDisplaySetProblem(key: key, value: value, displayUUID: displayUUID)
        }
        guard let entry = keyTable[key] else { return "unknown setting" }
        guard entry.isWritable else { return "read-only setting" }
        switch entry.kind {
        case .boolean:
            return parseBool(value) == nil ? "not a Boolean value" : nil
        case .double:
            return parseDouble(value)?.isFinite == true ? nil : "not a number"
        case .enumeration:
            return enumerationProblem(key: key, value: value)
        case .integer, .string:
            return "unsupported setting"
        }
    }

    private static func enumerationProblem(key: String, value: String) -> String? {
        switch key {
        case "rehideStrategy": RehideStrategy.fromString(value) == nil ? "not a known value" : nil
        case "settingsAppearance": SettingsAppearance.fromString(value) == nil ? "not a known value" : nil
        default: "unsupported setting"
        }
    }

    private static func perDisplaySetProblem(key: String, value: String, displayUUID: String?) -> String? {
        guard let entry = PerDisplayURIKeys.key(key) else { return "unknown setting" }
        guard resolvePerDisplayScope(key: key, displayUUID: displayUUID) != nil else { return "unknown display" }
        switch entry.kind {
        case .flag:
            return parseBool(value) == nil ? "not a Boolean value" : nil
        case let .value(accept, _, _):
            return accept(value) == nil ? "not a known value" : nil
        }
    }

    private static func toggleProblem(key: String, displayUUID: String?) -> String? {
        guard isValidSettingsKey(key) else { return "unknown setting" }
        if perDisplayKeys.contains(key) {
            guard PerDisplayURIKeys.key(key)?.isFlag == true else { return "not a Boolean setting" }
            return resolvePerDisplayScope(key: key, displayUUID: displayUUID) == nil ? "unknown display" : nil
        }
        guard let entry = keyTable[key], entry.isBoolean else { return "not a Boolean setting" }
        return entry.isWritable ? nil : "read-only setting"
    }

    /// What the dialog shows for a sender.
    static func approvalDisplay(for sender: SettingsURISender) -> SettingsURIApprovalAlert.Display {
        SettingsURIApprovalAlert.Display(
            name: sender.displayName,
            identifier: sender.bundleIdentifier,
            path: sender.replyAddress.bundleURL?.path,
            teamIdentifier: sender.teamIdentifier,
            isPlatformBinary: sender.replyAddress.isPlatformBinary,
            isCommandLineTool: sender.isCommandLineTool && !sender.runsShortcuts,
            runsShortcuts: sender.runsShortcuts,
            changedProgram: isPinMismatch(sender: sender)
        )
    }
}
