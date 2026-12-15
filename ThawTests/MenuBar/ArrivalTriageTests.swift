//
//  ArrivalTriageTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-042: who is asked, the answer as the user's edit, the user's own moves winning, the lapse
/// and quitting, and the setting.
@MainActor
@Suite("New items' prompt", .serialized, .scratchDefaults)
struct ArrivalTriageTests {
    @MainActor
    final class World {
        var mode = NewAppArrival.ask
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var lifetime: TimeInterval = 3600
        var running: Set<String> = ["com.a", "com.b"]
        var listed: Set<String> = ["com.a:A", "com.a:A2", "com.b:B"]
        var moved: Set<String> = []
        var showsIcon = true
        var alwaysHidden = true
        var assigned: [([String], MenuBarSectionName)] = []
        /// Why the assignment is refused, when it is.
        var refusal: String?
        /// Runs in place of the recorded assignment (a test's real gate, or a reset in flight).
        var assignment: (@MainActor ([String], MenuBarSectionName) async -> String?)?
        /// A test's own section record, for the real gate's assignment.
        var record: [String: MenuBarSectionName] = [:]
        var placed: [(String, MenuBarSectionName)] = []
        var contexts: [ArrivalTriage.AnswerContext] = []
        var placement: ArrivalPlacement.Outcome? = .placed
        var changes = 0
        var hides = 0
        var quit: (@MainActor () -> Void)?
        let defaults: UserDefaults
        let name = "ArrivalTriageTests-\(UUID().uuidString)"

        init() {
            defaults = UserDefaults(suiteName: name) ?? .standard
        }

        isolated deinit {
            defaults.removePersistentDomain(forName: name)
        }

        var environment: ArrivalTriage.Environment {
            ArrivalTriage.Environment(
                mode: { self.mode },
                now: { self.now },
                lifetime: { self.lifetime },
                running: { self.running },
                isListed: { self.listed.contains($0) },
                movedByUser: { identifier, _ in self.moved.contains(identifier) },
                showsIcon: { self.showsIcon },
                alwaysHiddenEnabled: { self.alwaysHidden },
                assign: { identifiers, section in
                    if let assignment = self.assignment { return await assignment(identifiers, section) }
                    guard self.refusal == nil else { return self.refusal }
                    self.assigned.append((identifiers, section))
                    return nil
                },
                place: { identifier, section, context in
                    self.placed.append((identifier, section))
                    self.contexts.append(context)
                    return self.placement
                },
                defaults: defaults,
                didChange: { self.changes += 1 },
                hidePrompt: { self.hides += 1 },
                sleep: { _ in try? await Task.sleep(for: .seconds(3600)) },
                watchQuits: { handler in
                    self.quit = handler
                    return NSObject()
                }
            )
        }

        /// Questions saved by an earlier launch.
        func keep(_ identifiers: [String], at date: Date? = nil) {
            var kept = ArrivalInbox()
            for identifier in identifiers {
                kept.ask(about: identifier, at: date ?? now)
            }
            kept.save(to: defaults)
        }
    }

    private func first(_ identifier: String) -> NewIconArrivals.Placement {
        NewIconArrivals.Placement(identifier: identifier, section: .hidden, isNewApp: true)
    }

    private func later(_ identifier: String) -> NewIconArrivals.Placement {
        NewIconArrivals.Placement(identifier: identifier, section: .hidden, isNewApp: false)
    }

    private static let movedText = String(localized: "You moved it yourself, so it stays where you put it.")

    // MARK: Who is asked

    @Test("With Ask me on, only a new app's first icon is asked about; with the marker setting, or Rebrab's icon off, none is")
    func whoIsAsked() {
        let world = World(), triage = ArrivalTriage()
        triage.start(world.environment)
        triage.arrived(later("com.a:A2"))
        #expect(!triage.isWaiting, "a later icon with no question waiting isn't asked about")
        triage.arrived(first("com.a:A"))
        #expect(triage.isWaiting && world.changes == 1, "the dot comes on")
        #expect(ArrivalInbox.load(from: world.defaults, now: world.now).questions.map(\.app) == ["com.a"], "kept for a relaunch")
        world.showsIcon = false
        triage.arrived(first("com.b:B"))
        #expect(triage.inbox.questions.map(\.app) == ["com.a"], "no icon to ask from")
        world.showsIcon = true
        world.mode = .marker
        triage.arrived(first("com.b:B"))
        #expect(!triage.isWaiting, "the marker setting asks nothing")
    }

    @Test("The marker setting drops every question: at start, on its next tidy, and as the setting changes")
    func markerSettingClears() {
        let world = World()
        world.keep(["com.a:A"])
        world.mode = .marker
        let triage = ArrivalTriage()
        triage.start(world.environment)
        #expect(triage.inbox.isEmpty && ArrivalInbox.load(from: world.defaults, now: world.now).isEmpty, "dropped at start")
        world.mode = .ask
        triage.arrived(first("com.a:A"))
        world.mode = .marker
        #expect(!triage.isWaiting, "the dot goes at once")
        let changes = world.changes
        triage.tidy()
        #expect(triage.inbox.isEmpty && world.changes == changes + 1, "and the question with it")
        // The setting's own change tidies the follower's triage.
        let appState = AppState()
        appState.settings.layout.performSetup(with: appState)
        appState.settings.layout.newAppArrival = .ask
        let live = appState.menuBarManager.newIconFollower.triage
        var environment = world.environment
        environment.mode = { [weak appState] in appState?.settings.layout.newAppArrival ?? .marker }
        live.start(environment)
        live.arrived(first("com.b:B"))
        #expect(live.inbox.questions.map(\.app) == ["com.b"])
        appState.settings.layout.newAppArrival = .marker
        #expect(live.inbox.isEmpty, "switching to the marker setting drops it")
        live.stop()
    }

    // MARK: Relaunches and quitting

    @Test("A relaunch keeps the questions and lights the dot; one that lapsed meanwhile is dropped, and a quit app's after the grace")
    func relaunchKeepsWhatStillWaits() {
        let world = World()
        var kept = ArrivalInbox()
        kept.ask(about: "com.b:B", at: world.now - 7200)
        kept.ask(about: "com.a:A", at: world.now)
        kept.ask(about: "com.c:C", at: world.now)
        kept.save(to: world.defaults)
        let triage = ArrivalTriage()
        triage.start(world.environment)
        #expect(triage.inbox.questions.map(\.app) == ["com.a", "com.c"], "B lapsed; C's app hasn't started yet, within the grace")
        #expect(world.changes >= 1, "the dot after a relaunch")
        world.now += ArrivalTriage.launchGrace
        world.quit?()
        #expect(triage.inbox.questions.map(\.app) == ["com.a"], "past the grace C's app still isn't running")
        world.running = []
        world.quit?()
        #expect(!triage.isWaiting, "A's app quit: its question goes with it")
    }

    @Test("The follower hands a waiting app's later icon to its question, on the assignment route")
    func followerHandsLaterIcons() {
        let profiles = FileManager.default.temporaryDirectory.appending(path: "ArrivalTriageTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: profiles) }
        let appState = ProfileManager.$directoryOverride.withValue(profiles) { AppState() }
        let world = World()
        let triage = appState.menuBarManager.newIconFollower.triage
        triage.start(world.environment)
        triage.arrived(first("com.a:A"))
        NewIconSectionFollower.place(
            later("com.a:A2"),
            appState: appState,
            controller: RecordingSectionController(order: [:]),
            enqueue: { _, _ in Issue.record("a later icon isn't placed") },
            slot: { _, _, _ in Issue.record("a later icon takes no slot") }
        )
        #expect(triage.inbox.questions.first?.later == ["com.a:A2"])
        triage.stop()
    }

    @Test("A kept question whose app is absent at start and present 30 s later still waits")
    func launchGrace() {
        let world = World()
        world.keep(["com.c:C"])
        let triage = ArrivalTriage()
        triage.start(world.environment)
        #expect(triage.inbox.questions.map(\.app) == ["com.c"], "not running at start: kept")
        world.now += 30
        world.quit?()
        #expect(triage.isWaiting, "within the grace")
        world.running.insert("com.c")
        world.quit?()
        world.now += 31
        triage.tidy()
        #expect(triage.inbox.questions.map(\.app) == ["com.c"], "its app started in time: it still waits")
    }

    @Test("The quit watch is the running list's observer, live")
    func quitAdapter() {
        let token = ArrivalTriage.watchRunningApps { /* Not called in a test. */ }
        #expect((token as? RunningApplicationsObserver)?.isObserving == true)
        let live = ArrivalTriage.Environment.live(appState: AppState()).watchQuits { /* Not called in a test. */ }
        #expect((live as? RunningApplicationsObserver)?.isObserving == true, "the live environment watches the running list")
        (live as? RunningApplicationsObserver)?.stop()
        (token as? RunningApplicationsObserver)?.stop()
    }

    // MARK: Answers

    @Test("An answer assigns the section as the user's edit, then places the icon; a refusal says why")
    func answerAssignsThenPlaces() async {
        for (placement, expected) in [
            (ArrivalPlacement.Outcome.placed, ArrivalTriage.AnswerOutcome.placed),
            (.refused("placing it would have moved other items"), .refused("placing it would have moved other items")),
            (.notConfirmed, .assigned(String(localized: "It stays where it is in its section."))),
            (nil, .assigned(String(localized: "It stays where it is in its section."))),
        ] {
            let world = World(), triage = ArrivalTriage()
            world.placement = placement
            triage.start(world.environment)
            triage.arrived(first("com.a:A"))
            let before = ContinuousClock.now
            let outcome = await triage.answer("com.a", with: .show)
            #expect(outcome == expected)
            #expect(world.assigned.map(\.1) == [.visible] && world.placed.map(\.1) == [.visible])
            #expect(world.contexts.first?.askedAt == world.now, "the user's moves count from when it was asked")
            #expect(world.contexts.first.map { $0.answeredAt >= before } == true, "and from the answer at the latest")
            #expect(!triage.isWaiting)
            #expect(await triage.answer("com.a", with: .hide) == .noLongerAsked, "a second answer finds nothing to answer")
            #expect(world.assigned.count == 1)
        }
    }

    @Test("The user's move wins: a moved icon isn't assigned or moved; a gone icon is dropped; no question, nothing changed")
    func theUsersMoveWins() async {
        let world = World(), triage = ArrivalTriage()
        triage.start(world.environment)
        triage.arrived(first("com.a:A"))
        triage.arrived(first("com.b:B"))
        world.moved = ["com.a:A"]
        #expect(await triage.answer("com.a", with: .hide) == .assigned(Self.movedText))
        #expect(world.assigned.isEmpty && world.placed.isEmpty, "nothing assigned, nothing placed")
        world.listed = []
        #expect(await triage.answer("com.b", with: .show) == .gone)
        #expect(world.assigned.isEmpty, "nothing assigned for a gone icon")
        #expect(await triage.answer("com.z", with: .show) == .noLongerAsked)
    }

    @Test("An app's later icons go with its answer, minus those the user moved; only the first is placed")
    func iconsStayTogether() async {
        let world = World(), triage = ArrivalTriage()
        triage.start(world.environment)
        triage.arrived(first("com.a:A"))
        triage.arrived(later("com.a:A2"))
        #expect(ArrivalInbox.load(from: world.defaults, now: world.now).questions.first?.later == ["com.a:A2"], "kept with the question")
        #expect(await triage.answer("com.a", with: .hide) == .placed)
        #expect(world.assigned.map(\.0) == [["com.a:A", "com.a:A2"]], "one assignment for the app's icons")
        #expect(world.placed.map(\.0) == ["com.a:A"], "only the first is placed")

        let moved = World(), second = ArrivalTriage()
        second.start(moved.environment)
        second.arrived(first("com.a:A"))
        second.arrived(later("com.a:A2"))
        moved.moved = ["com.a:A"]
        #expect(await second.answer("com.a", with: .show) == .assigned(Self.movedText))
        #expect(moved.assigned.map(\.0) == [["com.a:A2"]] && moved.placed.isEmpty, "the moved first icon stays; its sibling goes")
    }

    @Test("A question kept from before a relaunch is answered by assigning only")
    func keptQuestionAssignsOnly() async {
        let world = World()
        world.keep(["com.a:A"])
        let triage = ArrivalTriage()
        triage.start(world.environment)
        let outcome = await triage.answer("com.a", with: .show)
        #expect(outcome == .assigned(String(localized: "Rebrab restarted since it asked, so it leaves the icon where it is.")))
        #expect(world.assigned.map(\.1) == [.visible] && world.placed.isEmpty)
    }

    @Test("A refused assignment changes nothing and the question waits again; so does Always Hidden switched off since")
    func refusalPutsBack() async {
        let world = World(), triage = ArrivalTriage()
        triage.start(world.environment)
        triage.arrived(first("com.a:A"))
        world.refusal = "Hidden is locked, and it wasn’t unlocked"
        let outcome = await triage.answer("com.a", with: .show)
        #expect(outcome == .notAssigned("Hidden is locked, and it wasn’t unlocked"))
        #expect(world.placed.isEmpty && triage.isWaiting)
        #expect(ArrivalInbox.load(from: world.defaults, now: world.now).questions.map(\.app) == ["com.a"], "kept again")
        world.refusal = nil
        world.alwaysHidden = false
        #expect(await triage.answer("com.a", with: .alwaysHide) == .notAssigned(String(localized: "Always Hidden is turned off")))
        #expect(world.assigned.isEmpty && world.placed.isEmpty && triage.isWaiting)
    }

    @Test("A locked source section: the answer Show asks, isn't unlocked, assigns and places nothing, and the row names the lock")
    func lockRefusal() async throws {
        let script = RevealLockScript(), clock = RevealLockClock()
        let defaults = try RevealLockFixture.defaults()
        RevealLockFixture.assign(["com.a:A": .hidden], in: defaults)
        let gate = RevealLockFixture.gate(script, clock, defaults, locking: [.hidden])
        script.outcomes = [.dismissed]
        let world = World(), triage = ArrivalTriage()
        world.record = ["com.a:A": .hidden]
        world.assignment = { [unowned world] identifiers, section in
            await ArrivalTriage.assign(
                identifiers,
                to: section,
                gate: gate,
                assignSection: { world.record[$0] = section },
                authoredSection: { world.record[$0] }
            )
        }
        triage.start(world.environment)
        triage.arrived(first("com.a:A"))
        let outcome = await triage.answer("com.a", with: .show)
        #expect(script.asked == 1, "it asked, as any move out of a locked section does")
        #expect(world.record == ["com.a:A": .hidden] && world.placed.isEmpty, "nothing assigned, nothing placed")
        #expect(triage.isWaiting, "the question waits again")
        guard case let .notAssigned(reason) = outcome else {
            Issue.record("refused: \(outcome)")
            return
        }
        #expect(ArrivalPromptView.text(for: outcome).contains("\(MenuBarSectionName.hidden.localizedName) is locked"), "\(reason)")
        // Unlocked, it assigns in one explicit edit scoped to the icons, and the grant ends with it.
        script.outcomes = [.granted]
        var scopes: [(Bool, Set<String>)] = []
        let granted = await ArrivalTriage.assign(
            ["com.a:A"],
            to: .visible,
            gate: gate,
            assignSection: {
                scopes.append((ExplicitLayoutEdit.isActive, EditScope.moved))
                world.record[$0] = .visible
            },
            authoredSection: { world.record[$0] }
        )
        #expect(granted == nil && world.record == ["com.a:A": .visible])
        #expect(scopes.map(\.0) == [true] && scopes.map(\.1) == [["com.a:A"]])
        #expect(gate.isLocked(.hidden), "locked again")
        let kept = await ArrivalTriage.assign(["com.a:A"], to: .hidden, gate: gate, assignSection: { _ in }, authoredSection: { world.record[$0] })
        #expect(kept?.contains(MenuBarSectionName.hidden.localizedName) == true, "a record that didn't take it says so")
    }

    @Test("Reset Settings clears the kept questions and closes the prompt; an answer in flight then places nothing")
    func resetClears() async {
        let appState = AppState()
        appState.settings.layout.newAppArrival = .ask
        #expect(Defaults.string(forKey: .newAppArrival) == "ask")
        var kept = ArrivalInbox()
        kept.ask(about: "com.a:A", at: Date())
        kept.save(to: Defaults.store)
        appState.settings.resetLayout()
        #expect(appState.settings.layout.newAppArrival == .marker)
        #expect(Defaults.store.object(forKey: ArrivalInbox.defaultsKey) == nil)
        let world = World(), triage = ArrivalTriage()
        triage.start(world.environment)
        triage.arrived(first("com.a:A"))
        triage.clear()
        #expect(!triage.isWaiting && ArrivalInbox.load(from: world.defaults, now: world.now).isEmpty && world.hides == 1)

        let inFlight = World(), answering = ArrivalTriage()
        answering.start(inFlight.environment)
        answering.arrived(first("com.a:A"))
        inFlight.assignment = { [unowned inFlight] identifiers, section in
            answering.clear()
            inFlight.assigned.append((identifiers, section))
            return nil
        }
        #expect(await answering.answer("com.a", with: .show) == .noLongerAsked)
        #expect(inFlight.placed.isEmpty, "a reset while it was answered: nothing placed")
        answering.arrived(first("com.b:B"))
        inFlight.assignment = { _, _ in
            answering.clear()
            return "Hidden is locked, and it wasn’t unlocked"
        }
        #expect(await answering.answer("com.b", with: .show) == .noLongerAsked)
        #expect(!answering.isWaiting, "a refusal after the reset doesn't bring the question back")
    }

    // MARK: The user's moves

    @Test("The user's moves count from then on; an unread grab counts for every item")
    func userMoveLog() {
        UserMoveLog.reset()
        defer { UserMoveLog.reset() }
        let then = Date(timeIntervalSince1970: 1_800_000_000)
        UserMoveLog.note(["com.a:A"], at: then)
        #expect(UserMoveLog.moved("com.a:A", since: then - 1) && !UserMoveLog.moved("com.a:A", since: then + 1))
        #expect(!UserMoveLog.moved("com.b:B", since: then - 1))
        UserMoveLog.noteUnreadGrab(at: then + 5)
        #expect(UserMoveLog.moved("com.b:B", since: then))
    }

    @Test("A Layout commit and a menu's Move to are the user's moves, read by the live environment")
    func movesReachTheLog() async throws {
        UserMoveLog.reset()
        defer { UserMoveLog.reset() }
        let since = Date()
        let appState = AppState()
        let live = ArrivalTriage.Environment.live(appState: appState)
        SwapController.noteLayoutCommit(moved: ["com.a:A"])
        #expect(live.movedByUser("com.a:A", since) && !live.movedByUser("com.b:B", since))
        // A Move to whose lock isn't opened still counts as the user's: the note comes before the gate, so no move runs here.
        let script = RevealLockScript(), clock = RevealLockClock()
        let defaults = try RevealLockFixture.defaults()
        let alpha = LayoutEditorWorld.item("Alpha")
        RevealLockFixture.assign([alpha.uniqueIdentifier: .hidden], in: defaults)
        appState.menuBarManager.revealGate = RevealLockFixture.gate(script, clock, defaults, locking: [.hidden])
        script.outcomes = [.dismissed]
        try #require(MenuBarBackendProvider.current.canAssign(alpha, to: .visible, experimentalSystemItemHiding: false))
        MenuBarSearchItemActions.move([alpha], to: .visible, appState: appState)
        #expect(live.movedByUser(alpha.canonicalIdentifier, since))
        await RevealLockFixture.yield { script.asked == 1 }
        #expect(script.asked == 1, "it asked, and the move didn't run")
    }

    // MARK: The prompt

    @Test("The answers offered, the lapse a Debug build shortens, and the prompt's words")
    func offersAndWords() throws {
        #expect(ArrivalTriage.answers(alwaysHiddenEnabled: false) == [.show, .hide])
        #expect(ArrivalTriage.answers(alwaysHiddenEnabled: true) == [.show, .hide, .alwaysHide])
        let name = "ArrivalTriageTests-args-\(UUID().uuidString)"
        let arguments = try #require(UserDefaults(suiteName: name))
        defer { arguments.removePersistentDomain(forName: name) }
        #expect(ArrivalTriage.lifetime(arguments: arguments) == ArrivalInbox.lifetime)
        arguments.set(30.0, forKey: "RebrabArrivalLapseSeconds")
        #expect(ArrivalTriage.lifetime(arguments: arguments) == 30, "a Debug build's live checks")
        #expect(ArrivalPromptView.text(for: .refused("placing it would have moved other items")).contains("placing it would have moved other items"))
        #expect(ArrivalPromptView.text(for: .gone).contains("gone"))
        #expect(ArrivalPromptView.text(for: .notAssigned("Always Hidden is turned off")).contains("Always Hidden is turned off"))
        #expect(ArrivalPromptView.text(for: .noLongerAsked) != ArrivalPromptView.text(for: .gone))
        #expect(ArrivalInbox.Answer.allCases.map(ArrivalPromptView.title(for:)) == ["Show", "Hide", "Always Hidden"])
    }

    @Test("The dot: drawn on the icon while a question waits, the icon's size and template kept; nothing when none waits")
    func dot() throws {
        let icon = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { bounds in
            NSBezierPath(rect: bounds.insetBy(dx: 3, dy: 3)).fill()
            return true
        }
        icon.isTemplate = true
        #expect(ArrivalPrompt.dotted(icon, when: false) === icon)
        let dotted = try #require(ArrivalPrompt.dotted(icon, when: true))
        #expect(dotted !== icon && dotted.size == icon.size && dotted.isTemplate)
        #expect(dotted.accessibilityDescription?.isEmpty == false)
        #expect(ArrivalPrompt.dotted(nil, when: true) == nil)
    }

    @Test("The click: the first after a new question opens the prompt; a dismissed prompt hands the clicks back")
    func clickAction() {
        typealias Action = ArrivalPrompt.ClickAction
        func action(
            shown: Bool = false, waiting: Bool = true, handedBack: Bool = false, revealed: Bool = false, bar: Bool = false, dismissed: Bool = false
        ) -> Action {
            ArrivalPrompt.clickAction(
                isShown: shown, isWaiting: waiting, handedBack: handedBack, revealed: revealed, barShown: bar, recentlyDismissed: dismissed
            )
        }
        #expect(action() == .open, "the first click after a new question")
        #expect(action(shown: true) == .close && action(shown: true, waiting: false) == .close, "a click on the icon closes it")
        #expect(action(dismissed: true) == .swallow, "the press that just closed it doesn't reopen it")
        #expect(action(handedBack: true) == .iconsOwn, "dismissed since the last question: the icon's own action")
        #expect(action(waiting: false) == .iconsOwn)
        #expect(action(revealed: true) == .iconsOwn, "never while a section is revealed")
        #expect(action(bar: true) == .iconsOwn, "never while the Rebrab Bar is shown")
    }

    @Test("A closed prompt hands the clicks back until another app's question arrives; a later icon doesn't take them")
    func handBack() {
        let world = World(), triage = ArrivalTriage()
        triage.start(world.environment)
        triage.arrived(first("com.a:A"))
        #expect(!triage.handedBack)
        triage.promptClosed()
        #expect(triage.handedBack)
        triage.arrived(later("com.a:A2"))
        #expect(triage.handedBack, "a later icon goes with its question")
        triage.arrived(first("com.b:B"))
        #expect(!triage.handedBack, "a new question takes the next click")
    }

    @Test("With nothing to open the icon's click is its own; the menu's entry shows only while questions wait")
    func clickAndMenu() {
        let prompt = ArrivalPrompt()
        #expect(!prompt.toggleIfWaiting(anchor: nil), "not set up: the click is the icon's")
        let appState = AppState(), world = World()
        let triage = appState.menuBarManager.newIconFollower.triage
        prompt.performSetup(appState: appState, triage: triage)
        triage.start(world.environment)
        #expect(!prompt.toggleIfWaiting(anchor: nil), "nothing waits")
        let entry = String(localized: "New icons waiting…")
        let controller = ControlItemMenuController(appState: appState)
        #expect(!controller.makeMenu().items.contains { $0.title == entry })
        triage.arrived(first("com.a:A"))
        triage.promptClosed()
        #expect(!prompt.toggleIfWaiting(anchor: nil), "handed back: the click is the icon's")
        #expect(controller.makeMenu().items.contains { $0.title == entry }, "the questions stay reachable")
        world.now += world.lifetime
        #expect(!controller.makeMenu().items.contains { $0.title == entry }, "the menu tidies first: lapsed, nothing waits")
        triage.stop()
    }

    // MARK: Where the answer places

    @Test("The answer's place: the user's marker in that section, else the section's end, beside Visible's last drawn third-party item")
    func answerPlacement() {
        let beside = ArrivalPlacement.Beside(anchor: "com.m:M", rightOfAnchor: false)
        func place(_ section: MenuBarSectionName, marker: Int?, drawn: [String]) -> (Int?, ArrivalPlacement.Beside?) {
            let result = ArrivalTriage.answerPlacement(
                section: section, markerIndex: marker, markerBeside: beside, drawnVisible: drawn, identifier: "com.n:N", count: 3
            )
            return (result.index, result.beside)
        }
        let marked = place(.visible, marker: 1, drawn: ["com.x:X"])
        #expect(marked.0 == 1 && marked.1 == beside, "the user's marker, with its anchor")
        let hidden = place(.hidden, marker: nil, drawn: ["com.x:X"])
        #expect(hidden.0 == 3 && hidden.1 == nil, "a concealed section's end; no anchor without the marker")
        let end = place(.visible, marker: nil, drawn: ["com.x:X", "com.y:Y", "com.n:N"])
        #expect(end.0 == 3 && end.1 == ArrivalPlacement.Beside(anchor: "com.y:Y", rightOfAnchor: true), "beside the last, the icon left out")
        let none = place(.visible, marker: nil, drawn: ["com.n:N"])
        #expect(none.0 == nil && none.1 == nil, "nothing to go beside: an assignment")
    }
}
