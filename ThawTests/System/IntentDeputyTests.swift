//
//  IntentDeputyTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// Menu Bar Access for App Intents (SET-021, `IntentDeputy`): List Menu Bar Items needs the person's yes at the Mac in this
/// launch, held apart from every URL sender's. No dialog is shown: `run` and `ask` are stand-ins.
@MainActor
@Suite("Menu Bar Access for App Intents", .serialized, .scratchDefaults)
struct IntentDeputyTests {
    typealias Clock = SettingsURIApprovalGateTests.Clock

    /// The dialog's stand-in: counts the runs and answers, after running whileUp.
    @MainActor
    private final class Dialog {
        var runs = 0
        var outcome = SettingsURIApprovalAlert.Outcome.allow
        var whileUp: (_ shouldClose: @MainActor () -> Bool) -> Void = { _ in }
        func run(_: SettingsURIApprovalAlert.Display, _: TimeInterval, _ shouldClose: @escaping @MainActor () -> Bool) -> SettingsURIApprovalAlert.Outcome {
            runs += 1
            // As the real dialog does when it shows: a quit flag another test left set doesn't carry into this one.
            SettingsURIApprovalAlert.endedByQuit = false
            whileUp(shouldClose)
            return outcome
        }
    }

    private let clock = Clock()
    private let appState = AppState()

    init() {
        // One item published, so the bar counts as read.
        var cache = MenuBarItemCache(displayID: listingDisplay)
        cache[.visible] = [listingTile("a", x: 100)]
        appState.itemManager.itemCache = cache
    }

    /// The real gate, in Rebrab's own login session, which the intents' gate sender carries.
    private func gate() throws -> SettingsURIApprovalGate {
        let session = try #require(SettingsURIApprovalGate.ownAuditSession)
        return SettingsURIApprovalGateTests.gate(clock, session: session)
    }

    /// Lists through the real gate with dialog as the only stand-in. Nil when the action threw allowAtTheMac.
    private func list(
        _ grants: SettingsURIDeputyGrants, _ gate: SettingsURIApprovalGate, _ dialog: Dialog, session: IntentDeputy.Session = .open, trusted: Bool = true
    ) throws -> [MenuBarItemEntity]? {
        try ThawIntentError.$trustOverride.withValue(trusted) {
            try withIntentAppStateNow(appState) {
                do {
                    return try ListMenuBarItemsIntent.list(only: nil, grants: grants, session: session) {
                        IntentDeputy.ask(gate: gate, grants: grants, session: session, run: dialog.run)
                    }
                } catch ThawIntentError.allowAtTheMac {
                    return nil
                }
            }
        }
    }

    // MARK: T2, Accessibility off

    @Test("Without Accessibility the action throws before any dialog, grant or gate change, and a held grant doesn't get past it (T2)")
    func accessibilityOff() throws {
        let grants = SettingsURIDeputyGrants()
        let gate = try gate()
        let dialog = Dialog()
        for held in [false, true] {
            if held { grants.giveIntents(.read) }
            #expect(throws: ThawIntentError.accessibilityOff) { _ = try list(grants, gate, dialog, trusted: false) }
            #expect(dialog.runs == 0)
            #expect(grants.intentsCount == (held ? 1 : 0), "nothing given")
            #expect(!gate.isDialogUp && gate.refusalsInARow == 0 && gate.cooldownCount == 0, "the gate untouched")
        }
    }

    // MARK: T5, the S path

    @Test("Through the real gate: the first run asks once and keeps the yes; the next asks nothing (T5)")
    func firstRunAsksOnce() throws {
        let grants = SettingsURIDeputyGrants()
        let gate = try gate()
        let dialog = Dialog()
        #expect(try list(grants, gate, dialog)?.map(\.id) == ["com.a:A"])
        #expect(dialog.runs == 1)
        #expect(!gate.isDialogUp)
        #expect(grants.intentsCount == 1)
        #expect(try list(grants, gate, dialog) != nil)
        #expect(dialog.runs == 1, "the kept yes")
    }

    @Test("A locked screen or a session away from the console gets no dialog and no gate change, even with a yes held (T5)")
    func lockedOrAway() throws {
        let away = [
            IntentDeputy.Session(isLocked: { true }, isOnConsole: { true }),
            IntentDeputy.Session(isLocked: { false }, isOnConsole: { false }),
        ]
        for session in away {
            for held in [false, true] {
                let grants = SettingsURIDeputyGrants()
                let gate = try gate()
                let dialog = Dialog()
                if held { grants.giveIntents(.read) }
                #expect(try list(grants, gate, dialog, session: session) == nil)
                #expect(dialog.runs == 0)
                #expect(!gate.isDialogUp && gate.refusalsInARow == 0 && gate.cooldownCount == 0)
            }
        }
    }

    @Test("The console read fails closed: no dictionary or no key is away from the console")
    func consoleReadFailsClosed() {
        #expect(!IntentDeputy.Session.isOnConsole(session: nil))
        #expect(!IntentDeputy.Session.isOnConsole(session: [:]))
        #expect(!IntentDeputy.Session.isOnConsole(session: [IntentDeputy.Session.onConsoleKey: false]))
        #expect(IntentDeputy.Session.isOnConsole(session: [IntentDeputy.Session.onConsoleKey: true]))
    }

    @Test("Unanswered for the bound: recorded as unanswered, nothing granted, and the action throws (T5)")
    func timeout() throws {
        let grants = SettingsURIDeputyGrants()
        let gate = try gate()
        let dialog = Dialog()
        dialog.outcome = .timedOut
        #expect(try list(grants, gate, dialog) == nil)
        #expect(grants.intentsCount == 0)
        #expect(gate.refusalsInARow == 1, "it counts toward the backoff")
        #expect(gate.cooldownCount == 0, "and isn't the person's Deny")
    }

    @Test("A Deny throws and grants nothing; it is the person's refusal (T5)")
    func deny() throws {
        let grants = SettingsURIDeputyGrants()
        let gate = try gate()
        let dialog = Dialog()
        dialog.outcome = .deny
        #expect(try list(grants, gate, dialog) == nil)
        #expect(grants.intentsCount == 0)
        #expect(gate.cooldownCount == 1)
    }

    @Test("The gate's refusals raise no dialog and grant nothing: one already up, and too soon after one (T5)")
    func gateRefusals() throws {
        let grants = SettingsURIDeputyGrants()
        let gate = try gate()
        let dialog = Dialog()
        gate.dialogWillShow()
        #expect(try list(grants, gate, dialog) == nil, "dialog up")
        #expect(dialog.runs == 0)
        gate.dialogDidEnd(.closedUnanswered, sender: IntentDeputy.gateSender)
        #expect(try list(grants, gate, dialog) == nil, "too soon")
        #expect(dialog.runs == 0)
        #expect(grants.intentsCount == 0)
        clock.advance(60)
        #expect(try list(grants, gate, dialog) != nil, "after the gap it asks")
        #expect(dialog.runs == 1)
    }

    @Test("Grants cleared while the dialog is up close it: unanswered, no grant and no cooldown (lead's ruling on r2)")
    func clearedWhileUp() throws {
        let grants = SettingsURIDeputyGrants()
        let gate = try gate()
        let dialog = Dialog()
        var closesWhenAsked: [Bool] = []
        dialog.whileUp = { shouldClose in
            closesWhenAsked.append(shouldClose())
            grants.clear(because: "a relock under the dialog")
            closesWhenAsked.append(shouldClose())
        }
        dialog.outcome = .withdrawn
        #expect(try list(grants, gate, dialog) == nil)
        #expect(closesWhenAsked == [false, true], "it closes once the grants clear")
        #expect(grants.intentsCount == 0)
        #expect(gate.refusalsInARow == 1)
        #expect(gate.cooldownCount == 0)
    }

    @Test("What the gate records: only a click on Deny is a refusal, a quit's Deny isn't")
    func gateAnswers() {
        #expect(IntentDeputy.answer(.allow, quit: false) == .allow)
        #expect(IntentDeputy.answer(.deny, quit: false) == .deny)
        #expect(IntentDeputy.answer(.deny, quit: true) == .closedUnanswered)
        #expect(IntentDeputy.answer(.timedOut, quit: false) == .closedUnanswered)
        #expect(IntentDeputy.answer(.withdrawn, quit: false) == .closedUnanswered)
        #expect(SettingsURIApprovalAlert.outcome(of: SettingsURIApprovalAlert.allowResponse) == .allow)
        #expect(SettingsURIApprovalAlert.outcome(of: SettingsURIApprovalAlert.denyResponse) == .deny)
        #expect(SettingsURIApprovalAlert.outcome(of: .abort) == .deny)
    }

    // MARK: Review of #396: the answer's boundary

    /// A session the test changes while the dialog is up.
    @MainActor
    private final class LiveSession {
        var isLocked = false
        var isOnConsole = true
        var session: IntentDeputy.Session {
            IntentDeputy.Session(isLocked: { self.isLocked }, isOnConsole: { self.isOnConsole })
        }
    }

    @Test("A lock or a user switch while the dialog is up, with the grants untouched, takes an Allow away: unanswered, nothing granted", arguments: ["locked", "away"])
    func sessionChangeWhileUp(change: String) throws {
        let grants = SettingsURIDeputyGrants()
        let gate = try gate()
        let dialog = Dialog()
        let live = LiveSession()
        var closesWhenAsked: [Bool] = []
        dialog.whileUp = { shouldClose in
            closesWhenAsked.append(shouldClose())
            if change == "locked" { live.isLocked = true } else { live.isOnConsole = false }
            closesWhenAsked.append(shouldClose())
        }
        dialog.outcome = .allow
        let epoch = grants.epoch
        #expect(try list(grants, gate, dialog, session: live.session) == nil)
        #expect(grants.epoch == epoch, "the grants weren't cleared")
        #expect(closesWhenAsked == [false, true], "the dialog closes once the session changes")
        #expect(grants.intentsCount == 0)
        #expect(gate.refusalsInARow == 1, "unanswered")
        #expect(gate.cooldownCount == 0)
    }

    @Test("A session change after the dialog's answer is recorded still grants nothing")
    func sessionChangeAtTheAnswer() {
        let grants = SettingsURIDeputyGrants()
        let live = LiveSession()
        let ask = {
            live.isLocked = true
            return true
        }
        #expect(IntentDeputy.admit(.read, grants: grants, session: live.session, ask: ask) == .stop(IntentDeputy.sessionChangedWhileAsking))
        #expect(grants.intentsCount == 0)
    }

    @Test("A session seen away while the dialog is up withdraws it for good: back before the answer, with no clear, an Allow is refused and nothing kept (#435 review)")
    func lossSticks() throws {
        let grants = SettingsURIDeputyGrants()
        let gate = try gate()
        let dialog = Dialog()
        let live = LiveSession()
        var closesWhenAsked: [Bool] = []
        dialog.whileUp = { shouldClose in
            live.isOnConsole = false
            closesWhenAsked.append(shouldClose())
            live.isOnConsole = true
            closesWhenAsked.append(shouldClose())
        }
        dialog.outcome = .allow
        let epoch = grants.epoch
        #expect(try list(grants, gate, dialog, session: live.session) == nil, "the Allow is refused")
        #expect(grants.epoch == epoch, "no clear came")
        #expect(closesWhenAsked == [true, true], "once seen away, it stays withdrawn")
        #expect(grants.intentsCount == 0, "admit kept nothing")
        #expect(gate.refusalsInARow == 1 && gate.cooldownCount == 0, "unanswered")
    }

    @Test("A loss another run sees while the dialog is up withdraws it: back before any clear, the first Allow is unanswered and lists nothing (#435 review)")
    func lossSeenByAnotherRun() throws {
        let grants = SettingsURIDeputyGrants()
        let gate = try gate()
        let dialog = Dialog()
        let live = LiveSession()
        var second: SettingsURIHandler.Admission?
        var closesWhenAsked: [Bool] = []
        dialog.whileUp = { shouldClose in
            // The first dialog's own checks never see the session away: only the second run does.
            live.isOnConsole = false
            second = IntentDeputy.admit(.read, grants: grants, session: live.session) {
                Issue.record("the second run asked")
                return false
            }
            live.isOnConsole = true
            closesWhenAsked.append(shouldClose())
        }
        dialog.outcome = .allow
        let epoch = grants.epoch
        #expect(try list(grants, gate, dialog, session: live.session) == nil, "the first Allow lists nothing")
        #expect(second == .stop("the Mac is locked or another user is at it"), "the second run was refused")
        #expect(grants.epoch == epoch, "no clear came")
        #expect(closesWhenAsked == [true], "the other run's loss withdraws the dialog")
        #expect(grants.intentsCount == 0, "admit kept nothing")
        #expect(gate.refusalsInARow == 1 && gate.cooldownCount == 0, "unanswered")
    }

    @Test("A run refused because the session is locked ends the intents' yes: unlocked before any clear, the next run has to ask (#435 review)")
    func refusalRetiresTheYes() throws {
        let grants = SettingsURIDeputyGrants()
        let gate = try gate()
        let dialog = Dialog()
        let live = LiveSession()
        let sender = SettingsURIApprovalGateTests.sender("com.example.reader", team: nil, hash: nil)
        grants.give(sender, .read)
        grants.giveIntents(.read)
        #expect(try list(grants, gate, dialog, session: live.session) != nil, "the yes held lists")
        #expect(dialog.runs == 0)
        let epoch = grants.epoch
        live.isLocked = true
        #expect(try list(grants, gate, dialog, session: live.session) == nil, "refused while locked")
        #expect(grants.intentsCount == 0, "the intents' yes ended")
        #expect(grants.allows(sender, .read), "a sender's grant is not the intents' to end")
        live.isLocked = false
        #expect(grants.epoch == epoch, "no clear came")
        dialog.outcome = .deny
        #expect(try list(grants, gate, dialog, session: live.session) == nil, "no listing without a new yes")
        #expect(dialog.runs == 1, "it asked")
    }

    @Test("A withdrawal outranks the button that came back: an Allow or a Deny after a clear is unanswered, with no cooldown and no reset", arguments: [SettingsURIApprovalAlert.Outcome.allow, .deny])
    func withdrawalOutranksTheButton(button: SettingsURIApprovalAlert.Outcome) throws {
        let grants = SettingsURIDeputyGrants()
        let gate = try gate()
        let dialog = Dialog()
        dialog.outcome = .timedOut
        #expect(try list(grants, gate, dialog) == nil)
        #expect(gate.refusalsInARow == 1, "one unanswered dialog before")
        clock.advance(600)
        dialog.whileUp = { _ in grants.clear(because: "Privacy cleared the grants under the dialog") }
        dialog.outcome = button
        #expect(try list(grants, gate, dialog) == nil)
        #expect(dialog.runs == 2)
        #expect(grants.intentsCount == 0)
        #expect(gate.refusalsInARow == 2, "recorded once, as unanswered, and not reset")
        #expect(gate.cooldownCount == 0, "not the person's Deny")
    }

    @Test("A quit is never an Allow, and a withdrawal outranks every button")
    func settledOutcomes() {
        for response in [SettingsURIApprovalAlert.Outcome.allow, .deny, .timedOut, .withdrawn] {
            #expect(IntentDeputy.settled(response, withdrawn: true, quit: false) == .withdrawn)
            #expect(IntentDeputy.settled(response, withdrawn: false, quit: false) == response)
        }
        #expect(IntentDeputy.settled(.allow, withdrawn: false, quit: true) == .deny)
        #expect(IntentDeputy.answer(IntentDeputy.settled(.allow, withdrawn: false, quit: true), quit: true) == .closedUnanswered)
    }

    /// A clock the test moves inside the modal's stand-in.
    @MainActor
    private final class FakeNow {
        var instant = ContinuousClock.now
    }

    @Test("An Allow that comes back after the bound, before any timer fired, is timed out and recorded unanswered")
    func lateAllow() {
        let now = FakeNow()
        let start = now.instant
        let late = SettingsURIApprovalAlert.runBounded(IntentDeputy.display, timeout: 60, now: { now.instant }, modal: { _ in
            now.instant = start + .seconds(61)
            return SettingsURIApprovalAlert.allowResponse
        }, shouldClose: { false })
        #expect(late == .timedOut)
        #expect(IntentDeputy.answer(late, quit: false) == .closedUnanswered)
        let inTime = SettingsURIApprovalAlert.runBounded(IntentDeputy.display, timeout: 60, now: { now.instant }, modal: { _ in
            now.instant += .seconds(59)
            return SettingsURIApprovalAlert.allowResponse
        }, shouldClose: { false })
        #expect(inTime == .allow)
    }

    @Test("Either button just before the bound counts; at or after it, it is unanswered", arguments: [true, false])
    func buttonAtTheBound(allow: Bool) {
        let response = allow ? SettingsURIApprovalAlert.allowResponse : SettingsURIApprovalAlert.denyResponse
        let bound = Duration.seconds(60)
        let button = SettingsURIApprovalAlert.outcome(of: response)
        #expect(SettingsURIApprovalAlert.boundedOutcome(of: response, elapsed: bound - .milliseconds(1), bound: bound) == button)
        #expect(SettingsURIApprovalAlert.boundedOutcome(of: response, elapsed: bound, bound: bound) == .timedOut)
        #expect(SettingsURIApprovalAlert.boundedOutcome(of: response, elapsed: .seconds(90), bound: bound) == .timedOut)
    }

    @Test("A Deny that comes back after the bound is unanswered: no cooldown, and the next run can ask")
    func lateDeny() throws {
        let grants = SettingsURIDeputyGrants()
        let gate = try gate()
        let now = FakeNow()
        let lateDeny: (SettingsURIApprovalAlert.Display, TimeInterval, @escaping @MainActor () -> Bool) -> SettingsURIApprovalAlert.Outcome = { display, timeout, shouldClose in
            SettingsURIApprovalAlert.endedByQuit = false
            return SettingsURIApprovalAlert.runBounded(display, timeout: timeout, now: { now.instant }, modal: { _ in
                now.instant += .seconds(61)
                return SettingsURIApprovalAlert.denyResponse
            }, shouldClose: shouldClose)
        }
        #expect(!IntentDeputy.ask(gate: gate, grants: grants, session: .open, run: lateDeny))
        #expect(gate.cooldownCount == 0, "not the person's Deny")
        #expect(gate.refusalsInARow == 1, "unanswered, which counts toward the backoff")
        clock.advance(600)
        let dialog = Dialog()
        #expect(IntentDeputy.ask(gate: gate, grants: grants, session: .open, run: dialog.run))
        #expect(dialog.runs == 1, "the next run asks")
    }

    @Test("ask reads the quit flag the dialog left: an Allow from a dialog a quit closed grants nothing, and is unanswered")
    func askPassesTheQuit() throws {
        let grants = SettingsURIDeputyGrants()
        let gate = try gate()
        defer { SettingsURIApprovalAlert.endedByQuit = false }
        let quitting: (SettingsURIApprovalAlert.Display, TimeInterval, @escaping @MainActor () -> Bool) -> SettingsURIApprovalAlert.Outcome = { _, _, _ in
            SettingsURIApprovalAlert.endedByQuit = true
            return .allow
        }
        #expect(!IntentDeputy.ask(gate: gate, grants: grants, session: .open, run: quitting))
        #expect(gate.cooldownCount == 0, "not the person's Deny")
        #expect(gate.refusalsInARow == 1, "unanswered")
    }

    @Test("A second ask from inside the first dialog raises nothing: the slot is the first's")
    func nestedAsk() throws {
        let grants = SettingsURIDeputyGrants()
        let gate = try gate()
        let dialog = Dialog()
        var nested: Bool?
        var tried = false
        dialog.whileUp = { _ in
            // Once only: were the slot not reserved, the nested dialog would ask again from inside itself.
            guard !tried else { return }
            tried = true
            nested = IntentDeputy.ask(gate: gate, grants: grants, session: .open, run: dialog.run)
        }
        #expect(IntentDeputy.ask(gate: gate, grants: grants, session: .open, run: dialog.run))
        #expect(nested == false)
        #expect(dialog.runs == 1, "the nested ask showed no dialog")
    }

    @Test("Both of the session's answers come from one dictionary")
    func oneSessionRead() {
        let key = ScreenLock.sessionKey
        let console = IntentDeputy.Session.onConsoleKey
        let unlocked = IntentDeputy.Session.state(session: [key: false, console: true])
        #expect(!unlocked.isLocked && unlocked.isOnConsole)
        let locked = IntentDeputy.Session.state(session: [key: true, console: true])
        #expect(locked.isLocked && locked.isOnConsole)
        let missing = IntentDeputy.Session.state(session: nil)
        #expect(!missing.isLocked && !missing.isOnConsole, "no dictionary: away, so it fails closed")
        let live = LiveSession()
        var reads = 0
        let session = IntentDeputy.Session {
            reads += 1
            return (live.isLocked, live.isOnConsole)
        }
        #expect(session.canAsk)
        #expect(reads == 1, "one read per check")
        var copies = 0
        let copied = IntentDeputy.Session.live {
            copies += 1
            return [key: false, console: true]
        }
        #expect(copied.canAsk)
        #expect(copies == 1, "the live session copies the dictionary once per check, for both answers")
    }

    // MARK: T6, the holder

    @Test("A sender's read grant never admits the intents, and the intents' grant admits no sender (T6)")
    func holdersApart() throws {
        let senders = [
            SettingsURIApprovalGateTests.sender("app-intents", team: nil, hash: nil),
            SettingsURIApprovalGateTests.sender("com.apple.shortcuts", team: "APPLE", hash: nil),
            IntentDeputy.gateSender,
        ]
        for sender in senders {
            let grants = SettingsURIDeputyGrants()
            grants.give(sender, .read)
            #expect(!grants.allowsIntents(.read), "\(sender.bundleIdentifier)'s grant")
            let dialog = Dialog()
            dialog.outcome = .deny
            #expect(try list(grants, gate(), dialog) == nil)
            #expect(dialog.runs == 1, "it asks")

            let intents = SettingsURIDeputyGrants()
            intents.giveIntents(.read)
            #expect(!intents.allows(sender, .read), "the intents' grant")
            let senderGrants = intents.count
            #expect(senderGrants == 0, "no sender holds anything")
        }
    }

    // MARK: T7, the epoch

    @Test("A yes across a clear gives nothing and the next run asks again (T7)")
    func yesAcrossAClear() throws {
        let grants = SettingsURIDeputyGrants()
        var asks = 0
        let ask = {
            asks += 1
            grants.clear(because: "a relock under the dialog")
            return true
        }
        #expect(IntentDeputy.admit(.read, grants: grants, session: .open, ask: ask) == .stop(SettingsURIDeputyGrants.withdrawnWhileAsking))
        #expect(grants.intentsCount == 0)
        let plainYes = {
            asks += 1
            return true
        }
        #expect(IntentDeputy.admit(.read, grants: grants, session: .open, ask: plainYes) == .run)
        #expect(asks == 2)
        #expect(grants.intentsCount == 1)
    }

    @Test("A confirmed Privacy edit withdraws an open Intent prompt even if Allow races it")
    func privacyCommitRevokesIntentDuringPrompt() throws {
        let grants = SettingsURIDeputyGrants()
        let gate = try gate()
        let dialog = Dialog()
        let feature = ApprovalsSettingsLink.app(gate: gate, deputyGrants: grants)
        let handle = try #require(feature.immediateRequests[ApprovalsSettingsLink.edit])
        let edit = ApprovalsSettingsLink.Edit.remove(bundleID: "com.example.removed")
        let payload = try #require(SettingsLinkPayload.encode(edit))
        dialog.whileUp = { shouldClose in
            #expect(gate.isDialogUp && !shouldClose())
            // A Remove needs the row stored, a live registration, a live grant of its family, or its orphan pins (#416, #425); this one has none.
            Defaults.set(["com.example.removed"], forKey: .settingsURIWhitelist)
            do {
                let reply = try handle(payload)
                #expect(SettingsLinkPayload.decode(ApprovalsSettingsLink.Outcome.self, from: reply) == .committed(.init(rows: [], isEnabled: SettingsURIHandler.isEnabled())))
            } catch {
                Issue.record("Privacy removal failed: \(error)")
            }
            #expect(gate.isDialogUp && shouldClose())
        }
        #expect(try list(grants, gate, dialog) == nil)
        #expect(dialog.runs == 1)
        #expect(grants.intentsCount == 0 && grants.epoch == 1)
    }

    @Test("A relock and a Privacy edit end the intents' grant through their real call sites (T7)", .scratchDefaults)
    func realClearsEndIt() throws {
        let grants = SettingsURIDeputyGrants()
        let reveal = try RevealGate(
            evaluator: RevealLockScript().evaluator,
            defaults: RevealLockFixture.defaults(),
            clocks: RevealLockClock().clocks,
            observesSystem: false,
            deputyGrants: grants
        )
        grants.giveIntents(.read)
        reveal.relockAndHide()
        #expect(grants.intentsCount == 0)
        grants.giveIntents(.read)
        let feature = ApprovalsSettingsLink.app(gate: SettingsURIApprovalGateTests.gate(Clock()), deputyGrants: grants)
        let handle = try #require(feature.immediateRequests[ApprovalsSettingsLink.edit])
        let edit = ApprovalsSettingsLink.Edit.remove(bundleID: "com.example.no-longer-approved")
        let payload = try #require(SettingsLinkPayload.encode(edit))
        // A Remove needs the row stored, a live registration, a live grant of its family, or its orphan pins (#416, #425); this one has none.
        Defaults.set(["com.example.no-longer-approved"], forKey: .settingsURIWhitelist)
        _ = try handle(payload)
        #expect(grants.intentsCount == 0)
    }

    // MARK: T11, the dialog's text

    @Test("The intents' dialog names no program and no signature, and says any shortcut can read once allowed (T11)")
    func dialogText() {
        let alert = SettingsURIApprovalAlert.make(IntentDeputy.display)
        #expect(alert.messageText == SettingsURIApprovalAlert.deputyWording(.listItems).title)
        #expect(alert.informativeText.contains("starts with the shortcuts command"))
        #expect(alert.informativeText.contains("If you didn’t just run such a shortcut, click Deny."))
        #expect(!alert.informativeText.contains("not signed"))
        #expect(!alert.informativeText.contains("Signed by"))
        #expect(alert.accessoryView == nil, "no Program or Identifier rows")
        #expect(alert.buttons.map(\.title) == ["Deny", "Allow"])
        #expect(alert.buttons.last?.isEnabled == false, "Allow waits")
    }

    @Test("The gate sender is no Rebrab identifier, no bundle identifier and no interpreter, and it is never shown")
    func gateSender() {
        let sender = IntentDeputy.gateSender
        #expect(!SettingsURIApprovalGate.claimsToBeRebrab(sender.bundleIdentifier, ownBundleIdentifier: Bundle.main.bundleIdentifier))
        #expect(sender.bundleIdentifier.contains(" "))
        #expect(!sender.isUnapprovable)
        #expect(IntentDeputy.display.name.isEmpty && IntentDeputy.display.identifier.isEmpty)
        #expect(IntentDeputy.display.reader == .intents)
    }
}
