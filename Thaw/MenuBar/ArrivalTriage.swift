//
//  ArrivalTriage.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Observation

/// MB-SEC-042: with "Ask me" on, a new app's first icon waits for the user to say where its app's
/// icons belong.
/// - While it waits, the icon is where MB-SEC-041 put it: the New Items marker's section, at the marker when the user set
///   one. A dot on Rebrab's icon says something waits; the first click on the icon after a new question opens the prompt
///   (ArrivalPrompt.clickAction), and so does "New icons waiting…" in the icon's menu. It never opens on its own.
/// - The app's icons that arrive while its question waits go with the answer (ArrivalInbox.Question.later).
/// - An answer is the user's edit. It authorizes like any user move (a reveal lock asks first), assigns the app's icons,
///   explicit, then places the first as MB-SEC-041 does: at the marker if the user set one in that section, else at the
///   section's end (answerPlacement). It writes that icon's key alone, through the guarded writer.
/// - The user's own moves win: an icon moved since it was asked about isn't assigned or moved, a move during the placement
///   stops it, and a question kept from before a relaunch (whose moves this launch can't know) is answered by assigning
///   only.
/// - A question no one answers lapses, and an app that quits takes its question with it once the launch's grace is over;
///   either way its icon stays where it is. The marker setting, and "Show Rebrab icon" off, ask nothing.
@MainActor
@Observable
final class ArrivalTriage {
    /// What an answer came to, for the prompt's row.
    enum AnswerOutcome: Equatable {
        /// Assigned, and placed at the marker or the section's end.
        case placed
        /// Assigned, and left where it is, with why.
        case assigned(String)
        /// Assigned; placing it was refused, with why. Layout says so too.
        case refused(String)
        /// Nothing changed, with why (a reveal lock, Always Hidden off); the question waits again.
        case notAssigned(String)
        /// The app's icon is gone: the question was dropped.
        case gone
        /// Rebrab no longer asks about it (it lapsed, its app quit, Reset Settings): nothing changed.
        case noLongerAsked
    }

    /// The instants an answer's placement counts the user's moves from: the question's arrival and the answer's own.
    struct AnswerContext {
        let askedAt: Date
        let answeredAt: ContinuousClock.Instant
    }

    /// What the triage reads and does: the live app's (ArrivalTriage+Live), or a test's.
    struct Environment {
        var mode: @MainActor () -> NewAppArrival
        var now: @MainActor () -> Date = { Date() }
        /// How long a question waits (shortened in a Debug build by -RebrabArrivalLapseSeconds).
        var lifetime: @MainActor () -> TimeInterval = { ArrivalInbox.lifetime }
        /// The bundle identifiers of the apps running now.
        var running: @MainActor () -> Set<String>
        /// Whether the item cache still lists the icon.
        var isListed: @MainActor (String) -> Bool
        /// Whether the user moved the icon since then (UserMoveLog).
        var movedByUser: @MainActor (String, Date) -> Bool
        /// Whether Rebrab's icon is on the bar ("Show Rebrab icon"): without it there is no dot and no way to answer.
        var showsIcon: @MainActor () -> Bool = { true }
        /// Whether Always Hidden is on, checked again as the answer lands.
        var alwaysHiddenEnabled: @MainActor () -> Bool = { true }
        /// The answer's assignment of the app's icons, as the user's edit: nil once the record holds them in the section,
        /// else why not (a reveal lock refused it), with nothing assigned.
        var assign: @MainActor ([String], MenuBarSectionName) async -> String?
        /// The answer's placement of the first icon (ArrivalPlacement): nil when none was tried.
        var place: @MainActor (String, MenuBarSectionName, AnswerContext) async -> ArrivalPlacement.Outcome?
        var defaults: UserDefaults
        /// The waiting state changed: Rebrab's icon redraws its dot.
        var didChange: @MainActor () -> Void = { /* Nothing to redraw in a test. */ }
        /// No question waits any more after a reset: the prompt closes.
        var hidePrompt: @MainActor () -> Void = { /* No prompt in a test. */ }
        var sleep: @MainActor (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
        /// Calls back when the running apps change, until the token it returns goes.
        var watchQuits: @MainActor (@escaping @MainActor () -> Void) -> AnyObject? = { _ in nil }
        /// Whether the saved layout is held (#474): no dot shows and no question's clock runs, since none can be answered.
        var layoutHeld: @MainActor () -> Bool = { false }
    }

    /// How long after start an app that isn't running keeps its question: an app kept from before a login may start later.
    static let launchGrace: TimeInterval = 60

    private(set) var inbox = ArrivalInbox()
    /// The prompt was dismissed since the last new question: the icon's clicks are its own again until another arrives.
    private(set) var handedBack = false
    @ObservationIgnored private var environment: Environment?
    @ObservationIgnored private var lapseTask: Task<Void, Never>?
    @ObservationIgnored private var quitWatch: AnyObject?
    /// Until when an app that isn't running keeps its question.
    @ObservationIgnored private var graceEnds: Date?
    /// The apps whose questions were kept from before this launch: their icons' moves since then aren't known.
    @ObservationIgnored private var keptFromBefore: Set<String> = []
    /// Bumped by Reset Settings: an answer still in flight from before places nothing.
    @ObservationIgnored private var generation = 0
    /// Where the time the saved layout was first seen held is kept (#474): the questions' clocks stand still from then.
    static let clockHeldSinceKey = "RebrabArrivalClockHeldSince"

    /// Whether a question waits: the dot on Rebrab's icon, and what the prompt lists. None while the saved layout is held
    /// (#474), when no answer could be saved.
    var isWaiting: Bool {
        guard let environment else { return false }
        return environment.mode() == .ask && !inbox.isEmpty && !environment.layoutHeld()
    }

    /// Loads the questions kept from before, then drops the lapsed ones (and, with the marker setting, all of them).
    func start(_ environment: Environment) {
        stop()
        self.environment = environment
        let now = environment.now()
        graceEnds = now.addingTimeInterval(Self.launchGrace)
        inbox = ArrivalInbox.load(from: environment.defaults, now: now)
        keptFromBefore = Set(inbox.questions.map(\.app))
        if environment.layoutHeld() { holdClock(at: now) } else { resumeClock(at: now) }
        handedBack = false
        quitWatch = environment.watchQuits { [weak self] in self?.tidy() }
        tidy()
        // The dot after a relaunch.
        if !inbox.isEmpty { environment.didChange() }
    }

    func stop() {
        lapseTask?.cancel()
        lapseTask = nil
        quitWatch = nil
        environment = nil
    }

    /// An icon MB-SEC-041 has just put in its section. A new app's first icon is asked about, when "Ask me" is on and
    /// Rebrab's icon is there to ask from; an icon of an app whose question waits goes with the answer.
    func arrived(_ placement: NewIconArrivals.Placement) {
        guard let environment, environment.mode() == .ask, environment.showsIcon() else { return }
        if placement.isNewApp {
            guard inbox.ask(about: placement.identifier, at: environment.now()) else { return }
            Self.diagLog.info("\(placement.identifier) waits for the user to say where its app's icons go")
            handedBack = false
        } else {
            guard inbox.noteLater(placement.identifier) else { return }
            Self.diagLog.info("\(placement.identifier) goes with its app's question")
        }
        changed()
    }

    /// Drops the questions that lapsed and, past the launch's grace, those of apps that quit; with the marker setting, all
    /// of them. Their icons stay where they are.
    func tidy() {
        guard let environment else { return }
        guard environment.mode() == .ask else {
            let dropped = inbox.dropAll()
            if !dropped.isEmpty {
                Self.diagLog.info("the New Items marker setting is on: \(dropped.count) question(s) dropped")
                changed()
            }
            return
        }
        let now = environment.now()
        // While the saved layout is held no question can be answered, so none lapses (#474).
        let lapsed = environment.layoutHeld() ? [] : inbox.lapse(at: now, lifetime: environment.lifetime())
        let pastGrace = graceEnds.map { now >= $0 } ?? true
        let quit = pastGrace ? inbox.dropQuit(running: environment.running()) : []
        for question in lapsed {
            Self.diagLog.info("\(question.identifier): no answer in time; it stays where it is")
        }
        for question in quit {
            Self.diagLog.info("\(question.identifier): its app quit; its question is dropped")
        }
        if lapsed.isEmpty, quit.isEmpty { scheduleLapse() } else { changed() }
    }

    /// The prompt closed, answered or not: the icon's clicks are its own again until a new question arrives.
    func promptClosed() {
        handedBack = true
    }

    /// The user's answer for app's icons.
    func answer(_ app: String, with answer: ArrivalInbox.Answer) async -> AnswerOutcome {
        guard let environment, let question = inbox.take(app) else { return .noLongerAsked }
        let answeredAt = ContinuousClock.now
        let generation = generation
        changed()
        guard environment.isListed(question.identifier) else {
            Self.diagLog.info("\(question.identifier): answered, but its icon is gone; dropped")
            return .gone
        }
        guard answer != .alwaysHide || environment.alwaysHiddenEnabled() else {
            return putBack(question, because: String(localized: "Always Hidden is turned off"))
        }
        // Read before the assignment, which is itself the user's edit.
        let moved = Set(question.identifiers.filter { environment.movedByUser($0, question.arrivedAt) })
        let assigned = question.identifiers.filter { !moved.contains($0) }
        let movedText = String(localized: "You moved it yourself, so it stays where you put it.")
        guard !assigned.isEmpty else {
            Self.diagLog.info("\(question.identifier): the user moved the app's icons since; nothing assigned")
            return .assigned(movedText)
        }
        if let reason = await environment.assign(assigned, answer.section) {
            // A Reset Settings while the lock asked: nothing waits any more, this included.
            guard generation == self.generation else { return .noLongerAsked }
            return putBack(question, because: reason)
        }
        guard !moved.contains(question.identifier) else {
            Self.diagLog.info("\(question.identifier) goes to \(answer.section); the user moved it since, so it isn't moved")
            return .assigned(movedText)
        }
        let context = AnswerContext(askedAt: question.arrivedAt, answeredAt: answeredAt)
        return await place(question, in: answer.section, context: context, generation: generation, environment: environment)
    }

    /// The answer's placement of the app's first icon, once its icons are assigned: none for a question kept from before a
    /// relaunch, or after a Reset Settings that came while it was answered.
    private func place(
        _ question: ArrivalInbox.Question,
        in section: MenuBarSectionName,
        context: AnswerContext,
        generation: Int,
        environment: Environment
    ) async -> AnswerOutcome {
        guard !keptFromBefore.contains(question.app) else {
            Self.diagLog.info("\(question.identifier) goes to \(section); asked before Rebrab restarted, so it isn't moved")
            return .assigned(String(localized: "Rebrab restarted since it asked, so it leaves the icon where it is."))
        }
        guard generation == self.generation else {
            Self.diagLog.info("\(question.identifier): Reset Settings came while it was answered; not placed")
            return .noLongerAsked
        }
        switch await environment.place(question.identifier, section, context) {
        case .placed, .alreadyThere:
            return .placed
        case let .refused(reason):
            return .refused(reason)
        case .notConfirmed, nil:
            return .assigned(String(localized: "It stays where it is in its section."))
        }
    }

    /// The saved layout was set aside (#474): the questions kept from before count down again from where they stood, and
    /// the dot shows. The new icons that waited are placed by NewIconSectionFollower.placeHeldArrivals.
    func layoutReleased() {
        guard let environment else { return }
        resumeClock(at: environment.now())
        changed()
    }

    /// The saved layout is held: the questions' clocks stand still from the first launch that saw it.
    private func holdClock(at now: Date) {
        guard let environment, environment.defaults.object(forKey: Self.clockHeldSinceKey) == nil else { return }
        environment.defaults.set(now, forKey: Self.clockHeldSinceKey)
    }

    /// The hold ended: each question waits as much longer as its clock stood still.
    private func resumeClock(at now: Date) {
        guard let environment, let since = environment.defaults.object(forKey: Self.clockHeldSinceKey) as? Date else { return }
        environment.defaults.removeObject(forKey: Self.clockHeldSinceKey)
        inbox.shiftClocks(by: now.timeIntervalSince(since), now: now)
        inbox.save(to: environment.defaults)
    }

    /// Reset Settings: no question waits, an answer in flight places nothing, and the prompt closes.
    func clear() {
        generation += 1
        environment?.defaults.removeObject(forKey: Self.clockHeldSinceKey)
        environment?.hidePrompt()
        guard !inbox.isEmpty else { return }
        inbox = ArrivalInbox()
        changed()
    }

    /// A refused answer: nothing changed, and the question waits again.
    private func putBack(_ question: ArrivalInbox.Question, because reason: String) -> AnswerOutcome {
        Self.diagLog.info("\(question.identifier): the answer was refused (\(reason)); it waits again")
        inbox.putBack(question)
        changed()
        return .notAssigned(reason)
    }

    private func changed() {
        guard let environment else { return }
        inbox.save(to: environment.defaults)
        environment.didChange()
        scheduleLapse()
    }

    /// Wakes when the oldest question lapses, or when the launch's grace ends while a question waits.
    private func scheduleLapse() {
        lapseTask?.cancel()
        lapseTask = nil
        guard let environment, !inbox.isEmpty else { return }
        let now = environment.now()
        let grace = graceEnds.flatMap { $0 > now ? $0 : nil }
        // No lapse while the saved layout is held (#474); the launch's grace still ends.
        let lapse = environment.layoutHeld() ? nil : inbox.nextLapse(lifetime: environment.lifetime())
        guard let next = [lapse, grace].compactMap(\.self).min() else { return }
        let wait = max(1, next.timeIntervalSince(now))
        lapseTask = Task { [weak self] in
            await environment.sleep(wait)
            guard !Task.isCancelled else { return }
            self?.tidy()
        }
    }

    static let diagLog = DiagLog(category: "ArrivalTriage")
}

extension ArrivalTriage {
    /// Where an answer places its icon (MB-SEC-042), as the index among the section's other items the record takes and,
    /// in Visible, the anchor the bar's one move goes beside:
    /// - the marker the user set in that section, when it resolves: its index and its anchor;
    /// - else the section's end. In Visible that is beside the last item the bar draws there that is neither Apple's nor
    ///   Rebrab's (drawnVisible, the icon left out); with none, nothing: the answer is an assignment.
    static func answerPlacement(
        section: MenuBarSectionName,
        markerIndex: Int?,
        markerBeside: ArrivalPlacement.Beside?,
        drawnVisible: [String],
        identifier: String,
        count: Int
    ) -> (index: Int?, beside: ArrivalPlacement.Beside?) {
        if let markerIndex { return (markerIndex, markerBeside) }
        guard section == .visible else { return (count, nil) }
        let canonical = MenuBarItemTag.canonicalPersistentIdentifier(identifier)
        guard let anchor = drawnVisible.last(where: { MenuBarItemTag.canonicalPersistentIdentifier($0) != canonical }) else { return (nil, nil) }
        return (count, ArrivalPlacement.Beside(anchor: anchor, rightOfAnchor: true))
    }
}

/// Which items the user moved, and when: a Layout edit's moved items, a menu's or the keyboard's move (Move to, undo, redo,
/// Search, folders), and a ⌘-drag's grab (MB-SEC-042's "the user's intent wins"). A grab that couldn't be read counts as
/// moving every item. Kept for this launch only.
@MainActor
enum UserMoveLog {
    private static var moved: [String: Date] = [:]
    private static var unreadGrab: Date?

    static func note(_ identifiers: some Sequence<String>, at date: Date = Date()) {
        for identifier in identifiers {
            moved[MenuBarItemTag.canonicalPersistentIdentifier(identifier)] = date
        }
    }

    static func noteUnreadGrab(at date: Date = Date()) {
        unreadGrab = date
    }

    /// Whether the user moved identifier at or after date.
    static func moved(_ identifier: String, since date: Date) -> Bool {
        let last = [moved[MenuBarItemTag.canonicalPersistentIdentifier(identifier)], unreadGrab].compactMap(\.self).max()
        return last.map { $0 >= date } ?? false
    }

    /// Tests start clean.
    static func reset() {
        moved = [:]
        unreadGrab = nil
    }
}
