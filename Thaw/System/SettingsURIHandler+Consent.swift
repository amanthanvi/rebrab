//
//  SettingsURIHandler+Consent.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import OSLog

/// The approval dialogs as admission raises them: through the gate, with what withdraws them settled before anything
/// is recorded (#414, #415).
extension SettingsURIHandler {
    /// The headless CLI check can observe an ordinary approval refusal without
    /// enabling detailed logging or recording any details about the sender.
    private static let approvalLog = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.amanthanvi.rebrab",
        category: "SettingsURIApproval"
    )

    /// Shows a dialog until it is answered, or closed because shouldClose answered true. True only for a click on Allow.
    typealias DialogRunner = @MainActor (SettingsURIApprovalAlert.Display, _ shouldClose: @escaping @MainActor () -> Bool) -> Bool

    /// What the default dialogs of an admission are bound to: the gate, the ordinary attempt owner, the switch the app
    /// admits by, and the dialog itself, which is the only part a test replaces.
    struct ConsentContext {
        var gate: SettingsURIApprovalGate = .shared
        var ordinary: SettingsURIOrdinaryConsent = .shared
        var isEnabled: @MainActor () -> Bool = { SettingsURIHandler.isEnabled() }
        var write: @MainActor (Any, Defaults.Key) -> Void = { Defaults.set($0, forKey: $1) }
        var dialog: DialogRunner = { SettingsURIApprovalAlert.runWithdrawable($0, shouldClose: $1) }

        func promptForAuthorization(sender: SettingsURISender) -> Bool {
            SettingsURIHandler.promptForAuthorization(
                sender: sender, gate: gate, consent: ordinary, isEnabled: isEnabled, write: write, dialog: dialog
            )
        }

        func promptForDeputy(sender: SettingsURISender, route: SettingsURIDeputyRoute, grants: SettingsURIDeputyGrants) -> Bool {
            SettingsURIHandler.promptForDeputy(sender: sender, route: route, gate: gate, grants: grants, dialog: dialog)
        }
    }

    /// Asks the person whether sender may change settings, and on an Allow approves it, pinned to its team or, for code
    /// without one, its code hash. No dialog is raised, and the answer is false, when the gate refuses or another ordinary
    /// dialog still owns the slot. The dialog is withdrawn, and its answer void, once its attempt is withdrawn
    /// (`SettingsURIOrdinaryConsent`) or the switch is off, and stays withdrawn even if the switch comes back on; a
    /// withdrawal or a quit outranks whichever button came back and counts as unanswered. Each write of the approval is
    /// checked the same way first.
    static func promptForAuthorization(
        sender: SettingsURISender,
        gate: SettingsURIApprovalGate = .shared,
        consent: SettingsURIOrdinaryConsent = .shared,
        isEnabled: @escaping @MainActor () -> Bool = { SettingsURIHandler.isEnabled() },
        write: @MainActor (Any, Defaults.Key) -> Void = { Defaults.set($0, forKey: $1) },
        dialog: DialogRunner = { SettingsURIApprovalAlert.runWithdrawable($0, shouldClose: $1) }
    ) -> Bool {
        if case let .refuse(reason) = gate.evaluate(sender: sender) {
            approvalLog.info("Settings URI: approval refused reason=\(gateRefusalLogToken(reason), privacy: .public)")
            diagLog.info("Settings URI: approval outcome=no-dialog reason=\(gateRefusalLogToken(reason))")
            return false
        }
        guard let attempt = consent.begin(target: sender.bundleIdentifier) else {
            diagLog.info("Settings URI: approval outcome=no-dialog reason=another-approval-pending")
            return false
        }
        defer { consent.finish(attempt) }
        // Latched: once seen withdrawn, it stays withdrawn, so a switch turned off and on again outside the app while the
        // dialog is up still voids its answer and records no Deny.
        let withdrawal = SettingsURIOrdinaryConsent.Latch { consent.isLive(attempt) && isEnabled() }
        let isLive: @MainActor () -> Bool = { withdrawal.isLive() }
        gate.dialogWillShow()
        let answered = dialog(approvalDisplay(for: sender), { !isLive() })
        guard settle(answered, withdrawn: !isLive(), gate: gate, sender: sender) else { return false }
        diagLog.info("Settings URI: approval outcome=authorized pinned=\(sender.teamIdentifier != nil ? "team" : "unsigned")")
        return writeApproval(of: sender, isLive: isLive, write: write)
    }

    /// The same dialog with a stand-in that can't be withdrawn while it is up; what happened is still weighed after it.
    static func promptForAuthorization(
        sender: SettingsURISender,
        gate: SettingsURIApprovalGate,
        run: (SettingsURIApprovalAlert.Display) -> Bool
    ) -> Bool {
        promptForAuthorization(sender: sender, gate: gate, dialog: { display, _ in run(display) })
    }

    /// Asks the person, through the gate, whether the sender may press or read other apps' menu bar items. The dialog
    /// names the access and how long a yes lasts. An Allow approves this route only; nothing is added to the list. The
    /// dialog is withdrawn, and its answer void, once grants is cleared while it is up: switching off, End Menu Bar
    /// Access Now, a Privacy edit, Reset or a lock (#415). `admitDeputyForDispatch` still weighs Zen and the epoch after.
    static func promptForDeputy(
        sender: SettingsURISender,
        route: SettingsURIDeputyRoute,
        gate: SettingsURIApprovalGate = .shared,
        grants: SettingsURIDeputyGrants = .shared,
        dialog: DialogRunner = { SettingsURIApprovalAlert.runWithdrawable($0, shouldClose: $1) }
    ) -> Bool {
        var display = approvalDisplay(for: sender)
        display.deputy = route
        if case let .refuse(reason) = gate.evaluate(sender: sender) {
            diagLog.info("Settings URI: approval outcome=no-dialog reason=\(gateRefusalLogToken(reason))")
            return false
        }
        let epoch = grants.epoch
        let withdrawn: @MainActor () -> Bool = { grants.epoch != epoch }
        gate.dialogWillShow()
        let answered = dialog(display, withdrawn)
        guard settle(answered, withdrawn: withdrawn(), gate: gate, sender: sender) else { return false }
        diagLog.info("Settings URI: deputy outcome=granted access=\(route.access.rawValue) lasts=\(route.keepsGrant ? "session" : "once")")
        return true
    }

    /// The deputy dialog with a stand-in that can't be withdrawn while it is up; what happened is still weighed after it.
    static func promptForDeputy(
        sender: SettingsURISender,
        route: SettingsURIDeputyRoute,
        gate: SettingsURIApprovalGate,
        run: (SettingsURIApprovalAlert.Display) -> Bool
    ) -> Bool {
        promptForDeputy(sender: sender, route: route, gate: gate, dialog: { display, _ in run(display) })
    }

    /// Records how a dialog ended, after weighing what happened while it was up, and answers whether it approved. A
    /// withdrawal or a quit outranks the button and counts as unanswered, adding to the backoff with no cooldown.
    private static func settle(_ answered: Bool, withdrawn: Bool, gate: SettingsURIApprovalGate, sender: SettingsURISender) -> Bool {
        let quit = SettingsURIApprovalAlert.endedByQuit
        let approved = answered && !withdrawn && !quit
        let answer: SettingsURIApprovalGate.Answer = approved ? .allow : (withdrawn || quit ? .closedUnanswered : .deny)
        gate.dialogDidEnd(answer, sender: sender)
        if withdrawn {
            diagLog.info("Settings URI: approval outcome=withdrawn")
        } else if !approved {
            diagLog.info("Settings URI: approval outcome=\(quit ? "unanswered-quitting" : "denied")")
        }
        return approved
    }

    /// Writes an ordinary approval one key at a time, each prepared from what is stored when it runs and only while the
    /// attempt is live: a write's observers may turn the switch off, reset every setting or remove the row in between.
    /// What was written before a withdrawal is the withdrawing action's to handle. False once withdrawn.
    private static func writeApproval(
        of sender: SettingsURISender,
        isLive: @MainActor () -> Bool,
        write: @MainActor (Any, Defaults.Key) -> Void
    ) -> Bool {
        let bundleId = sender.bundleIdentifier
        let team = sender.teamIdentifier
        let hash = team == nil ? sender.codeHash : nil
        guard isLive() else { return false }
        let isListed = getWhitelist().contains(bundleId)
        // Already listed with nothing to pin: nothing to write.
        guard !isListed || team != nil || hash != nil else { return true }
        if !isListed {
            write(getWhitelist() + [bundleId], .settingsURIWhitelist)
            guard isLive() else { return false }
        }
        var identities = loadIdentityMap(.settingsURISigningIdentities)
        identities[bundleId] = team
        write(encodedIdentityMap(identities), .settingsURISigningIdentities)
        guard isLive() else { return false }
        var codeHashes = loadIdentityMap(.settingsURICodeHashes)
        codeHashes[bundleId] = hash
        write(encodedIdentityMap(codeHashes), .settingsURICodeHashes)
        guard isLive() else { return false }
        diagLog.info("Settings URI: Added sender to whitelist (pinned=\(team != nil ? "team" : (hash != nil ? "hash" : "none")))")
        ApprovalsSettingsLink.notifyListChanged()
        // The notice's observers run in this turn too.
        return isLive()
    }

    private static func encodedIdentityMap(_ map: [String: String]) -> Data {
        // A string map always encodes.
        (try? JSONEncoder().encode(map)) ?? Data()
    }

    /// Admits a request and hands an admitted route to dispatch with any ordinary attempt it answered still owned, so
    /// the handoff is checked against that attempt (#414): it must still be live with the switch on; a route that
    /// registers (a reveal hold, a section hold, a Spaces watch) must still be admitted by the stored approval; and a
    /// plain reveal is turned away if Zen began. An Allow that was saved can still have its route refused here.
    static func admitAndDispatch(
        _ request: SettingsURIRequest,
        identity: SettingsURISender,
        builtInTrust: (SettingsURISender) -> Bool = { isBuiltInTrustedSender($0) },
        isZenModeActive: () -> Bool,
        consent: ConsentContext = ConsentContext(),
        admit: (ConsentContext) -> RouteAdmission,
        dispatch: (DeputyAdmission?) -> Void
    ) -> RouteAdmission {
        consent.ordinary.dispatching {
            let admission = admit(consent)
            guard case let .run(deputy) = admission else { return admission }
            if let attempt = consent.ordinary.answeredInScope {
                guard consent.ordinary.isLive(attempt), consent.isEnabled() else {
                    return .stop("the approval was withdrawn before the request ran", code: .notApproved)
                }
                if request.registersOrdinaryHold, !isWhitelisted(sender: identity, builtInTrust: builtInTrust) {
                    return .stop("not approved", code: .notApproved)
                }
                if turnedAwayForZen(request, isZenModeActive: isZenModeActive) {
                    return .stop(zenRefusal, code: .zenActive)
                }
            }
            dispatch(deputy)
            return admission
        }
    }
}

extension SettingsURIRequest {
    /// A route that registers something for its sender that outlasts the request: a reveal hold, a section hold or a
    /// Spaces watch.
    var registersOrdinaryHold: Bool {
        switch route {
        case .revealItem(_, _, hold: true), .revealSection(hold: true), .watchSpaces: true
        default: false
        }
    }
}
