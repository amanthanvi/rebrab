//
//  IntentDeputy.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics

/// Menu Bar Access for App Intents (SET-021, ADR 0017). A shortcut that reads other apps' menu bar items through Rebrab's
/// Accessibility needs the person's yes in this launch, as a URL sender does for `list-items`. Any shortcut can be run by
/// any program running as the person (`shortcuts run`), so the yes is asked at the Mac only, and kept in its own holder
/// (`SettingsURIDeputyGrants.allowsIntents`), apart from every sender's.
@MainActor
enum IntentDeputy {
    /// The intents' place in the approval gate's accounting: one dialog at a time, the gap after one and the backoff.
    ///
    /// It is not a claim about a real program. An intent can't learn its caller, so this constant only lets the gate
    /// count the intents' dialogs with the others. It is never shown, never a grant's key, never in the approvals list
    /// and never pinned. Its identifier has spaces, which no bundle identifier can have, and isn't a Rebrab identifier,
    /// which the gate would refuse as an impersonation. It carries Rebrab's own login session, so the gate's session rule
    /// passes it exactly when Rebrab's session can be read; whether that session is at the console is `Session`'s check.
    static let gateSender: SettingsURISender = {
        var sender = SettingsURISender(bundleIdentifier: "Rebrab App Intents", teamIdentifier: nil, codeHash: nil)
        sender.replyAddress.auditSessionID = SettingsURIApprovalGate.ownAuditSession
        return sender
    }()

    /// What the dialog shows: fixed wording, no program.
    static let display = SettingsURIApprovalAlert.Display(name: "", identifier: "", deputy: .listItems, reader: .intents)

    /// Whether anyone could answer a dialog now. Read before the gate: a locked screen or a session that isn't at the
    /// console gets no dialog and no change to the backoff. Read again while the dialog is up and once it has closed, so
    /// a lock or a user switch during the dialog takes its answer away.
    struct Session {
        /// One read of the session: whether its screen is locked and whether it's at the console, both from the same
        /// session dictionary, so a lock between two reads can't pair an old answer with a new one.
        var read: () -> (isLocked: Bool, isOnConsole: Bool)

        init(read: @escaping () -> (isLocked: Bool, isOnConsole: Bool)) {
            self.read = read
        }

        /// Two answers given apart, for tests.
        init(isLocked: @escaping () -> Bool, isOnConsole: @escaping () -> Bool) {
            read = { (isLocked(), isOnConsole()) }
        }

        /// The session dictionary key, true while this login session is the one at the console. CGSession.h defines
        /// `kCGSessionOnConsoleKey` as this string.
        nonisolated static let onConsoleKey = "kCGSSessionOnConsoleKey"

        static var live: Session {
            live { CGSessionCopyCurrentDictionary() as? [String: Any] }
        }

        /// Each check copies the session dictionary once, through copy (`CGSessionCopyCurrentDictionary`), and takes both
        /// answers from that copy.
        static func live(copy: @escaping () -> [String: Any]?) -> Session {
            Session { state(session: copy()) }
        }

        /// Both answers from one session dictionary.
        nonisolated static func state(session: [String: Any]?) -> (isLocked: Bool, isOnConsole: Bool) {
            (ScreenLock.isLocked(session: session), isOnConsole(session: session))
        }

        /// A missing dictionary or key reads as not at the console, so the check fails closed.
        nonisolated static func isOnConsole(session: [String: Any]?) -> Bool {
            (session?[onConsoleKey] as? NSNumber)?.boolValue ?? false
        }

        /// Whether a dialog could be answered: unlocked, and at the console, from one read.
        var canAsk: Bool {
            let state = read()
            return !state.isLocked && state.isOnConsole
        }
    }

    /// The stop when the session locked or left the console while the dialog was up.
    static let sessionChangedWhileAsking = "the Mac locked or another user came to it while asking"

    /// The reason logged when a session check ends the intents' held yes.
    static let sessionLost = "an App Intents run found the Mac locked or another user at it"

    /// One session check. A session found locked or away from the console ends the intents' held yes then and there, so
    /// a yes can't be used again if the session comes back before the relock's clear does: the next run has to ask.
    static func stillEligible(_ session: Session, grants: SettingsURIDeputyGrants) -> Bool {
        if session.canAsk { return true }
        grants.retireIntents(because: sessionLost)
        return false
    }

    /// Whether the intents may use access now, asking the person if they hold no yes. Called with Accessibility and a
    /// published bar already checked. A yes is kept only if the grants weren't cleared, and the session is still
    /// unlocked and at the console, once the dialog has closed. A check that finds the session locked or away ends the
    /// yes held (`stillEligible`). During Zen Mode nothing is asked: with no yes held the run is refused (MB-REV-016b).
    static func admit(
        _ access: SettingsURIDeputyAccess,
        grants: SettingsURIDeputyGrants = .shared,
        session: Session = .live,
        isZenModeActive: () -> Bool = { false },
        ask: () -> Bool
    ) -> SettingsURIHandler.Admission {
        guard stillEligible(session, grants: grants) else {
            return .stop("the Mac is locked or another user is at it")
        }
        if grants.allowsIntents(access) {
            return .run
        }
        if isZenModeActive() { return .stop(SettingsURIHandler.zenRefusal, code: .zenActive) }
        let epoch = grants.epoch
        let allowed = ask()
        // Zen Mode began while the dialog was up: its answer, whichever it was, is void, and nothing is kept (MB-REV-016b).
        if isZenModeActive() { return .stop(SettingsURIHandler.zenRefusal, code: .zenActive) }
        guard allowed else {
            return .stop("not approved to \(access.rawValue) menu bar items")
        }
        guard grants.epoch == epoch else {
            return .stop(SettingsURIDeputyGrants.withdrawnWhileAsking)
        }
        guard stillEligible(session, grants: grants) else {
            return .stop(sessionChangedWhileAsking)
        }
        grants.giveIntents(access)
        return .run
    }

    /// Asks the person through the gate, in a dialog that closes itself after timeout seconds, or at once if the grants
    /// are cleared, Zen Mode starts, or the session locks or leaves the console while it is up. Only an Allow answers true, and only if
    /// none of that happened by the time the dialog has closed: a withdrawal outranks whichever button came back. A
    /// session seen locked or away while the dialog is up, by this dialog's checks or by another run's
    /// (`SettingsURIDeputyGrants.intentsLossCount`), withdraws it for good, even if the session is back by the time
    /// the dialog closes, and ends the yes held (`stillEligible`). The
    /// gate records a Deny as the person's, and a dialog nobody answered (the bound, a withdrawal or a quit) as
    /// unanswered, which adds to the backoff and sets no cooldown. Each dialog is recorded once.
    static func ask(
        gate: SettingsURIApprovalGate = .shared,
        grants: SettingsURIDeputyGrants = .shared,
        session: Session = .live,
        isZenModeActive: @escaping @MainActor () -> Bool = { thawAppState()?.menuBarManager.isZenModeActive == true },
        timeout: TimeInterval = 60,
        run: DialogRunner = { SettingsURIApprovalAlert.runBounded($0, timeout: $1, shouldClose: $2) }
    ) -> Bool {
        if case let .refuse(reason) = gate.evaluate(sender: gateSender) {
            SettingsURIHandler.diagLog.info("App Intents: no Menu Bar Access dialog: \(reason)")
            return false
        }
        let epoch = grants.epoch
        let losses = grants.intentsLossCount
        let loss = ObservedLoss()
        let withdrawn: @MainActor () -> Bool = {
            // Zen Mode starting closes the dialog too: no Menu Bar Access dialog stays up during Zen (MB-REV-016b).
            if loss.seen || grants.epoch != epoch || grants.intentsLossCount != losses || isZenModeActive() { return true }
            if stillEligible(session, grants: grants) { return false }
            loss.seen = true
            return true
        }
        gate.dialogWillShow()
        let response = run(display, timeout, withdrawn)
        // After the modal returns, before anything is recorded: the grants, the session and a quit decide first.
        let quit = SettingsURIApprovalAlert.endedByQuit
        let outcome = settled(response, withdrawn: withdrawn(), quit: quit)
        gate.dialogDidEnd(Self.answer(outcome, quit: quit), sender: gateSender)
        SettingsURIHandler.diagLog.info("App Intents: Menu Bar Access dialog ended: \(quit ? "Rebrab is quitting" : "\(outcome)")")
        return outcome == .allow
    }

    /// Runs body from a run-loop callout on the main thread, outside the intent's own main-actor job, which waits for it.
    /// A dialog that body raises is then raised as a URL's is, from an Apple Event: while it is up, main-actor work runs,
    /// so Off or End sent from Settings over the link withdraws it before its answer counts (#414). Anything else that
    /// arrives meanwhile, another intent's run or a URL, meets the gate's one dialog at a time and the ordinary slot.
    /// Run inline in the job instead, the dialog would hold the main queue: nothing on the main actor runs until it
    /// closes, and an Allow given meanwhile would be used before the End that came first.
    ///
    /// The guarantee needs the main run loop to pick the block up itself. If a run loop nested inside a main-queue job
    /// picks it up instead (another job in the same drain running `NSAlert.runModal` or a menu synchronously), the
    /// dialog is inside that drain and link delivery waits for it to close: as before this ran from the run loop, never
    /// worse. body throws through to the caller. Task-locals don't reach body, which runs outside the calling task.
    static func onRunLoop<T>(_ body: @escaping @MainActor @Sendable () throws -> T) async throws -> T {
        let ran = RunLoopResult<T>()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            RunLoop.main.perform(inModes: [.common]) {
                MainActor.assumeIsolated {
                    ran.result = Result { try body() }
                    continuation.resume()
                }
            }
        }
        guard let result = ran.result else { preconditionFailure("the run loop block sets its result before resuming") }
        return try result.get()
    }

    /// What `onRunLoop`'s body came to, kept on the main actor so nothing non-Sendable crosses the continuation.
    private final class RunLoopResult<T> {
        var result: Result<T, Error>?
    }

    /// Shows the intents' dialog for at most timeout seconds, closing it early once shouldClose answers true.
    typealias DialogRunner = (
        SettingsURIApprovalAlert.Display, _ timeout: TimeInterval, _ shouldClose: @escaping @MainActor () -> Bool
    ) -> SettingsURIApprovalAlert.Outcome

    /// Whether this dialog's checks have seen the session locked or away. Once seen, it stays seen for the dialog.
    private final class ObservedLoss {
        var seen = false
    }

    /// A dialog's outcome once what happened while it was up is weighed: a withdrawal (grants cleared, a lock, another
    /// user) outranks the button, and a quit is never an Allow.
    static func settled(_ response: SettingsURIApprovalAlert.Outcome, withdrawn: Bool, quit: Bool) -> SettingsURIApprovalAlert.Outcome {
        if withdrawn { return .withdrawn }
        if quit, response == .allow { return .deny }
        return response
    }

    /// What the gate records for a dialog's outcome: only a click on Deny is the person's refusal.
    static func answer(_ outcome: SettingsURIApprovalAlert.Outcome, quit: Bool) -> SettingsURIApprovalGate.Answer {
        switch outcome {
        case .allow: .allow
        case .deny: quit ? .closedUnanswered : .deny
        case .timedOut, .withdrawn: .closedUnanswered
        }
    }
}
