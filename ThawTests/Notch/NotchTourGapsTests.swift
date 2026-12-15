//
//  NotchTourGapsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCore
import Testing
@testable import Thaw

/// The notch tour's ear activity, its Quick Search command and its end on a tray close
/// (NS-SURF-017).
@MainActor
@Suite("Notch tour: ear, Quick Search and tray", .serialized, .scratchDefaults)
struct NotchTourGapsTests {
    private let store = UserDefaults(suiteName: "NotchTourGapsTests.\(UUID().uuidString)")!

    private nonisolated static let clear = NotchTour.Conditions(
        barShown: true, screenLocked: false, onboardingDone: true, somethingAbove: false, quiet: false, idleSeconds: 5
    )

    /// Conditions a test changes while the tour reads them.
    private final class Box {
        var conditions = NotchTourGapsTests.clear
    }

    /// A running suite with no module and no screen, its tour wired as the app wires it.
    private func suite() -> NotchSuiteController {
        let settings = NotchSettings(store: store)
        settings.isEnabled = true
        let suite = NotchSuiteController(
            settings: settings,
            safeMode: NotchSafeMode(store: store, launchID: UUID().uuidString),
            modules: [],
            screens: { [] },
            usesSystemPermissions: false,
            focusQuiet: NotchFocusQuiet { false },
            tour: NotchTourController(store: store)
        )
        suite.startForTesting()
        suite.wireTour()
        suite.tour.conditions = { Self.clear }
        suite.tour.applicableSteps = { [.tray, .ears, .previews, .done] }
        return suite
    }

    private func tour(_ conditions: @escaping () -> NotchTour.Conditions = { Self.clear }) -> NotchTourController {
        let tour = NotchTourController(store: store)
        tour.firstPoll = .milliseconds(5)
        tour.longestPoll = .milliseconds(5)
        tour.showingPoll = .milliseconds(5)
        tour.conditions = conditions
        tour.applicableSteps = { [.tray, .ears, .done] }
        return tour
    }

    // MARK: The ear activity

    @Test("Only the ears step shows the tour's ear")
    func onlyTheEarsStepShowsTheEar() {
        for step in NotchTour.Step.allCases {
            #expect(NotchTour.showsEarActivity(for: step) == (step == .ears))
        }
        #expect(!NotchTour.showsEarActivity(for: nil))
    }

    @Test("The tour's ear is published for its step and ends with the step and with the tour")
    func earFollowsTheStep() {
        let suite = suite()
        let ear = NotchTour.earActivity
        suite.tour.replay()
        #expect(suite.store.activities[ear] == nil, "not on the tray step")
        suite.tour.next()
        #expect(suite.store.activities[ear] != nil, "on the ears step")
        suite.tour.next()
        #expect(suite.store.activities[ear] == nil, "ended with its step")
        suite.tour.back()
        #expect(suite.store.activities[ear] != nil)
        suite.tour.end()
        #expect(suite.store.activities[ear] == nil, "ended with the tour")
    }

    @Test("The tour's ear is placed ahead of any module's activity in the right ear")
    func earGoesAheadOfModules() {
        let suite = suite()
        var store = ActivityStore()
        store.setSurfaces([.notch(id: "notch-1", leadingEarAvailable: false)], inputs: suite.arbitrationInputs)
        store.upsert(Activity(id: ActivityID(module: "nowPlaying", key: "track"), priority: 100, createdAt: .distantPast), inputs: suite.arbitrationInputs)
        store.upsert(Activity(id: NotchTour.earActivity, lanes: [.trailing, .center], createdAt: Date()), inputs: suite.arbitrationInputs)
        #expect(store.arbitration.activities(in: .trailing, on: "notch-1").first == NotchTour.earActivity)
    }

    @Test("Only the shell publishes the tour's ear: a module's publish of it is refused, and the shell takes nothing else")
    func onlyTheShellPublishesTheEar() {
        let suite = suite()
        suite.publish(Activity(id: NotchTour.earActivity, createdAt: Date()))
        #expect(suite.store.activities[NotchTour.earActivity] == nil, "no module runs as the tour")
        suite.publishShell(Activity(id: ActivityID(module: "nowPlaying", key: "fake"), createdAt: Date()))
        #expect(suite.store.activities.isEmpty, "the shell's path takes only the tour's ear")
        suite.publishShell(Activity(id: NotchTour.earActivity, createdAt: Date()))
        #expect(suite.store.activities[NotchTour.earActivity] != nil)
    }

    @Test("The tour's ear draws from the shell, with no module running")
    func earDrawsFromTheShell() {
        let suite = suite()
        #expect(suite.compactView(for: NotchTour.earActivity, lane: .trailing) != nil)
        #expect(suite.compactView(for: ActivityID(module: "nowPlaying", key: "track"), lane: .trailing) == nil)
    }

    // MARK: Quick Search

    @Test("Quick Search offers Show Notch Tour among the actions, only while the suite runs")
    func searchOffersTheTour() throws {
        #expect(SearchCommand.notchTourCommands(suiteRuns: false).isEmpty)
        let row = try #require(SearchCommand.notchTourCommands(suiteRuns: true).first)
        #expect(row.kind == .showNotchTour)
        #expect(row.title == "Show Notch Tour")
        #expect(row.group == .actions)
    }

    @Test("From Quick Search the tour waits for the panel to close, then shows")
    func searchReplayWaitsForThePanel() async {
        let box = Box()
        box.conditions.somethingAbove = true
        let tour = tour { box.conditions }
        Task {
            try? await Task.sleep(for: .milliseconds(60))
            box.conditions.somethingAbove = false
        }
        let reason = await tour.replayAfterSearchCloses()
        #expect(reason == nil)
        #expect(tour.isShowing)
    }

    @Test("From Quick Search a tour that can't show says why, as from Settings")
    func searchReplaySaysWhy() async {
        let box = Box()
        box.conditions.somethingAbove = true
        let tour = tour { box.conditions }
        tour.searchCloseWait = .milliseconds(80)
        #expect(await tour.replayAfterSearchCloses()?.contains("Quick Search") == true)
        #expect(!tour.isShowing)
        box.conditions.somethingAbove = false
        box.conditions.quiet = true
        #expect(await tour.replayAfterSearchCloses()?.contains("Focus") == true)
    }

    // MARK: The tray

    @Test("Closing the tray ends a tour that shows and marks it seen, as the plan says")
    func trayCloseEndsTheTour() {
        let tour = tour()
        tour.replay()
        tour.islandState(on: 1, isTrayOpen: true)
        #expect(tour.isShowing, "opening it doesn't")
        tour.islandState(on: 2, isTrayOpen: true)
        tour.islandState(on: 1, isTrayOpen: false)
        #expect(tour.isShowing, "another display's tray is still open")
        tour.islandState(on: 2, isTrayOpen: false)
        #expect(!tour.isShowing)
        #expect(tour.hasSeen)
    }

    @Test("A tray closing while the tour only waits, or with no tray open, changes nothing")
    func trayCloseWithoutATourDoesNothing() {
        let tour = tour { var blocked = Self.clear; blocked.quiet = true; return blocked }
        tour.suiteEnabled(false)
        tour.suiteEnabled(true)
        tour.islandState(on: 1, isTrayOpen: true)
        tour.islandState(on: 1, isTrayOpen: false)
        #expect(tour.isPending)
        #expect(!tour.hasSeen)
        tour.end()
        let shown = self.tour()
        shown.replay()
        shown.islandState(on: 1, isTrayOpen: false)
        #expect(shown.isShowing, "a close with no tray open isn't one")
    }
}
