//
//  SettingsURIApprovalAlertTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

/// Approving an app to control Rebrab's settings is the dangerous answer, so a stray Return, or a keystroke
/// meant for another app, must never give it.
@MainActor
@Suite("Settings URI approval dialog", .approvalDialogsOffScreen, .windowsOffDesktop)
struct SettingsURIApprovalAlertTests {
    /// The quit tests run a real dialog, never on the person's screen (B-W).
    init() throws {
        try #require(SettingsURIApprovalAlert.isKeptOffScreen, "the suite's dialogs must stay off every screen")
    }

    private func alert(team: String? = nil) -> NSAlert {
        SettingsURIApprovalAlert.make(SettingsURIApprovalAlert.Display(name: "Example", identifier: "com.example.app", teamIdentifier: team))
    }

    @Test("Deny is the first button and the only one Return reaches")
    func denyIsTheDefault() {
        let alert = alert()
        #expect(alert.buttons.map(\.title) == ["Deny", "Allow"])
        #expect(alert.buttons[0].keyEquivalent == "\r")
        #expect(alert.buttons[1].keyEquivalent.isEmpty)
        #expect(alert.window.initialFirstResponder === alert.buttons[0])
    }

    @Test("Allow starts disabled and the delay is at least a second")
    func allowStartsDisabled() {
        let alert = alert()
        #expect(alert.buttons[0].isEnabled)
        #expect(!alert.buttons[1].isEnabled)
        #expect(SettingsURIApprovalAlert.allowDelay >= 1)
    }

    @Test("Allow becomes clickable once the delay has passed")
    func allowEnablesAfterTheDelay() {
        let alert = alert()
        SettingsURIApprovalAlert.enableAllow(in: alert)
        #expect(alert.buttons[1].isEnabled)
        #expect(alert.buttons[0].isEnabled)
    }

    @Test("Only a click on Allow approves; every other response denies")
    func onlyAllowApproves() {
        #expect(SettingsURIApprovalAlert.isApproval(.alertSecondButtonReturn))
        #expect(!SettingsURIApprovalAlert.isApproval(.alertFirstButtonReturn))
        #expect(!SettingsURIApprovalAlert.isApproval(.alertThirdButtonReturn))
        #expect(!SettingsURIApprovalAlert.isApproval(.cancel))
        #expect(!SettingsURIApprovalAlert.isApproval(.stop))
        #expect(!SettingsURIApprovalAlert.isApproval(.abort))
        #expect(SettingsURIApprovalAlert.denyResponse == .alertFirstButtonReturn)
        #expect(SettingsURIApprovalAlert.allowResponse == .alertSecondButtonReturn)
    }

    @Test("The title is fixed wording and the text says whether the program is signed")
    func titleAndSigning() {
        #expect(alert(team: "TEAM123456").informativeText.contains("Signed by: TEAM123456"))
        #expect(alert().informativeText.contains("not signed by a developer"))
        #expect(!alert().messageText.contains("Example"))
        #expect(alert().messageText == alert(team: "TEAM123456").messageText)
    }

    // MARK: A quit isn't held by the dialog (#128)

    private let display = SettingsURIApprovalAlert.Display(name: "Quit Test", identifier: "com.example.quit", teamIdentifier: nil)

    /// Runs `body` while a modal dialog is up. A timer in the common modes, because a block on the main queue is not run
    /// in the modal run-loop mode (the same reason a quit has to be held). The second timer ends a dialog that is still
    /// up, so a test that fails does not hang the run.
    private func runDialog(callingAfter delay: TimeInterval, _ body: @escaping @MainActor () -> Void) -> Bool {
        let run = Timer(timeInterval: delay, repeats: false) { _ in MainActor.assumeIsolated { body() } }
        let watchdog = Timer(timeInterval: 5, repeats: false) { _ in
            MainActor.assumeIsolated {
                guard SettingsURIApprovalAlert.isShowing else { return }
                Issue.record("the dialog was still up after 5 seconds")
                NSApp.abortModal()
            }
        }
        RunLoop.main.add(run, forMode: .common)
        RunLoop.main.add(watchdog, forMode: .common)
        defer {
            run.invalidate()
            watchdog.invalidate()
        }
        return SettingsURIApprovalAlert.run(display)
    }

    @Test("Asking to close with no dialog up does nothing")
    func cancelWithNoDialog() {
        SettingsURIApprovalAlert.endedByQuit = false
        SettingsURIApprovalAlert.cancelForQuit()
        #expect(!SettingsURIApprovalAlert.isShowing)
        #expect(!SettingsURIApprovalAlert.endedByQuit)
    }

    @Test("A dialog that is up is closed as a decline when the app is asked to quit")
    func quitClosesTheDialog() {
        // The flag outlives the dialog until the next one shows; a stand-in dialog elsewhere would read it as a quit.
        defer { SettingsURIApprovalAlert.endedByQuit = false }
        let approved = runDialog(callingAfter: 0.3) {
            #expect(SettingsURIApprovalAlert.isShowing)
            SettingsURIApprovalAlert.cancelForQuit()
        }
        #expect(!approved, "the request counts as declined")
        #expect(SettingsURIApprovalAlert.endedByQuit)
        #expect(!SettingsURIApprovalAlert.isShowing)
    }

    @Test("The app's own quit request closes the dialog before it schedules the termination")
    func terminationRequestClosesTheDialog() {
        defer { SettingsURIApprovalAlert.endedByQuit = false }
        var scheduled = false
        let approved = runDialog(callingAfter: 0.3) {
            ApplicationTermination.request(schedule: { _ in scheduled = true }, terminate: {})
        }
        #expect(!approved)
        #expect(SettingsURIApprovalAlert.endedByQuit)
        #expect(scheduled, "and the termination is still scheduled")
    }

    @Test("A dialog closed by a quit counts toward the gap and is not the person's Deny", .scratchDefaults)
    func quitIsNotADeny() {
        let gate = SettingsURIApprovalGateTests.gate(SettingsURIApprovalGateTests.Clock())
        let who = SettingsURIApprovalGateTests.sender("com.example.quitter.\(UUID().uuidString)")
        let approved = SettingsURIHandler.promptForAuthorization(sender: who, gate: gate) { _ in
            SettingsURIApprovalAlert.endedByQuit = true
            return false
        }
        #expect(!approved)
        #expect(gate.refusalsInARow == 1)
        #expect(gate.cooldownCount == 0, "no cooldown for a program the person never refused")
        #expect(!SettingsURIHandler.isWhitelisted(sender: who, builtInTrust: { _ in false }))
        SettingsURIApprovalAlert.endedByQuit = false
    }

    // MARK: Menu bar routes (#159)

    private func deputyAlert(_ route: SettingsURIDeputyRoute) -> NSAlert {
        var display = SettingsURIApprovalAlert.Display(name: "Example", identifier: "com.example.app", teamIdentifier: "TEAM123456")
        display.deputy = route
        return SettingsURIApprovalAlert.make(display)
    }

    @Test("The menu bar dialog for a press says what a press does, and that a yes lasts until Rebrab quits or the Mac locks or sleeps")
    func pressDialogNamesItsAccess() {
        for route in [SettingsURIDeputyRoute.activateItem, .proxyPress] {
            let alert = deputyAlert(route)
            let text = alert.informativeText
            #expect(alert.messageText == "Allow a program to press items in your menu bar?")
            #expect(text.contains("does what clicking the item does, which for some items turns something on or off"))
            #expect(text.contains("It can’t choose a command in a menu or type."))
            #expect(!text.contains("This permission stays active"), "nothing is kept in Privacy")
            #expect(text.contains("Signed by: TEAM123456"))
        }
        #expect(deputyAlert(.activateItem).informativeText.contains("This lasts until \(Constants.displayName) quits or your Mac locks or sleeps."))
        #expect(deputyAlert(.proxyPress).informativeText.contains("This allows it this time only."))
        #expect(!deputyAlert(.proxyPress).informativeText.contains("This lasts until"))
    }

    @Test("The menu bar dialog for a read names what is read; a dump says where it is saved and that it's this time only")
    func readDialogNamesItsAccess() {
        let list = deputyAlert(.listItems)
        #expect(list.messageText == "Allow a program to read your menu bar items?")
        #expect(list.informativeText.contains("names and text of every app’s item in your menu bar"))
        #expect(list.informativeText.contains("This lasts until \(Constants.displayName) quits or your Mac locks or sleeps."))
        #expect(!list.informativeText.contains("~/Library/Logs/Rebrab"))
        let dump = deputyAlert(.dumpItems)
        #expect(dump.messageText == list.messageText)
        #expect(dump.informativeText.contains("~/Library/Logs/Rebrab, where any program you run can read it."))
        #expect(dump.informativeText.contains("This allows it this time only."))
    }

    @Test("The settings dialog says nothing about pressing or reading other apps' items, and a tool's line follows the dialog")
    func settingsDialogDoesNotImplyTheDeputy() {
        let settings = alert()
        #expect(settings.messageText == "Allow a program to control \(Constants.displayName) settings?")
        #expect(!settings.informativeText.contains("press") && !settings.informativeText.contains("menu bar items"))
        var tool = SettingsURIApprovalAlert.Display(name: "tool", identifier: "com.example.tool", isCommandLineTool: true)
        #expect(SettingsURIApprovalAlert.make(tool).informativeText.contains("to control \(Constants.displayName)."))
        tool.deputy = .dumpItems
        #expect(SettingsURIApprovalAlert.make(tool).informativeText.contains("Any program you run can use this tool to do the same."))
    }
}
