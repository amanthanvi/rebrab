//
//  RebrabScriptAccess.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

extension RebrabScriptCommand {
    enum Operation: Equatable {
        case read, press, show, prefill, profiles
        case apply(UUID)

        var explanation: String {
            switch self {
            case .read:
                String(localized: "This script wants to read menu bar items. Their names and identifiers can include private information, such as meeting titles.")
            case .press:
                String(localized: "This script wants to click a menu bar item. A click can open a menu or turn something on or off.")
            case .show:
                String(localized: "This script wants to show a menu bar item temporarily without clicking it.")
            case .prefill:
                String(localized: "This script wants to open Search with text it chose. Check the selected result before pressing Return.")
            case .profiles:
                String(localized: "This script wants to read the names and identifiers of your saved profiles and see which profile is active.")
            case let .apply(id):
                String(localized: "This script wants to apply profile \(id.uuidString). Switching profiles can change your settings and layout and run scripts you’ve approved.")
            }
        }
    }

    var operation: Operation? {
        switch self {
        case .section, .settings: nil
        case let .search(text): text.isEmpty ? nil : .prefill
        case .listItems, .identifiers: .read
        case .showItem: .show
        case .press: .press
        case .listProfiles: .profiles
        case let .applyProfile(id): .apply(id)
        }
    }

    var refusesDuringZen: Bool {
        switch self {
        case .section, .settings: false // A section decides at the action, since a toggle can also close it.
        default: true
        }
    }
}

/// Script hosts cannot be approved as programs. A script gets a single decision, never a saved approval,
/// a URL sender's grant or the App Intents grant. Off, End Menu Bar Access and relocking invalidate the decision.
struct RebrabScriptAccess {
    typealias Dialog = @MainActor (
        RebrabScriptCommand.Operation, SettingsURISender, _ withdrawn: @escaping @MainActor () -> Bool
    ) -> SettingsURIApprovalAlert.Outcome

    var gate: SettingsURIApprovalGate = .shared
    var grants: SettingsURIDeputyGrants = .shared
    var ownSession: UInt32? = SettingsURIApprovalGate.ownAuditSession
    var session: IntentDeputy.Session = .live
    var enabled: () -> Bool = { SettingsURIHandler.isEnabled() }
    var zen: () -> Bool
    var endedByQuit: () -> Bool = { SettingsURIApprovalAlert.endedByQuit }

    /// Runs from the event handler, outside a main-queue job, so Privacy can still withdraw a modal question.
    func admit(
        _ command: RebrabScriptCommand,
        sender: SettingsURISender,
        dialog: Dialog = ask
    ) throws -> DeputyAdmission? {
        guard SettingsURIApprovalGate.sessionAllows(senderSession: sender.replyAddress.auditSessionID, ownSession: ownSession),
              !SettingsURIApprovalGate.claimsToBeRebrab(sender.bundleIdentifier, ownBundleIdentifier: Bundle.main.bundleIdentifier)
        else { throw RebrabScriptError.denied }
        let token = DeputyAdmission(grants: grants, epoch: grants.epoch)
        try validate(command, admission: token)
        guard let operation = command.operation else { return nil }

        // Like App Intents, all scripts share one throttle and cooldown. Keep the actual sender's authenticated
        // session. The throttle key never reaches a dialog, a grant or the approvals list.
        var key = SettingsURISender(bundleIdentifier: "Rebrab AppleScript", teamIdentifier: nil, codeHash: nil)
        key.replyAddress.auditSessionID = sender.replyAddress.auditSessionID
        guard gate.evaluate(sender: key) == .raise else { throw RebrabScriptError.denied }

        let latch = SettingsURIOrdinaryConsent.Latch {
            token.isStillValid() && session.canAsk && enabled() && !zen()
        }
        gate.dialogWillShow()
        let response = dialog(operation, sender) { !latch.isLive() }
        let quit = endedByQuit()
        let outcome = IntentDeputy.settled(response, withdrawn: !latch.isLive(), quit: quit)
        gate.dialogDidEnd(IntentDeputy.answer(outcome, quit: quit), sender: key)
        guard outcome == .allow else { throw RebrabScriptError.denied }
        return token
    }

    func validate(_ command: RebrabScriptCommand, admission: DeputyAdmission?) throws {
        guard session.canAsk else { throw RebrabScriptError.denied }
        if command.refusesDuringZen, zen() { throw RebrabScriptError.zenActive }
        guard command.operation != nil else { return }
        guard enabled() else { throw RebrabScriptError.disabled }
        guard admission?.isStillValid() == true else { throw RebrabScriptError.denied }
    }

    private static func ask(
        _ operation: RebrabScriptCommand.Operation, sender: SettingsURISender, withdrawn: @escaping @MainActor () -> Bool
    ) -> SettingsURIApprovalAlert.Outcome {
        let display = SettingsURIHandler.approvalDisplay(for: sender)
        let present: @MainActor (NSAlert) -> NSApplication.ModalResponse = { alert in
            alert.messageText = String(localized: "Allow this AppleScript request once?")
            alert.informativeText = operation.explanation + "\n\n"
                + String(localized: "The program below can run scripts from others. If you didn’t start this request, click Deny.")
            return SettingsURIApprovalAlert.runModal(alert)
        }
        return SettingsURIApprovalAlert.runBounded(display, timeout: 30, modal: present, shouldClose: withdrawn)
    }
}
