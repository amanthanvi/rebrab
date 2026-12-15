//
//  NotchTourTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import Testing
@testable import Thaw

/// The first-run tour of the notch (NS-SURF-017).
@MainActor
@Suite("Notch tour")
struct NotchTourTests {
    private let store = UserDefaults(suiteName: "NotchTourTests.\(UUID().uuidString)")!

    private nonisolated static let clear = NotchTour.Conditions(
        barShown: true, screenLocked: false, onboardingDone: true, somethingAbove: false, quiet: false, idleSeconds: 5
    )

    /// A tour reading `conditions`, recording what it presents and announces.
    private final class Probe {
        var conditions = NotchTourTests.clear
        var presented: [NotchTour.Step?] = []
        var announced: [String] = []
        var looks = 0
    }

    private func tour(_ probe: Probe, startsWithSuite: Bool = false) -> NotchTourController {
        let tour = NotchTourController(store: store, startsWithSuite: startsWithSuite)
        tour.firstPoll = .milliseconds(5)
        tour.longestPoll = .milliseconds(5)
        tour.showingPoll = .milliseconds(5)
        tour.conditions = {
            probe.looks += 1
            return probe.conditions
        }
        tour.applicableSteps = { NotchTour.steps(previewsOn: true, shelfOn: false, hasCapsule: false) }
        tour.present = { probe.presented.append($0) }
        tour.announce = { probe.announced.append($0) }
        return tour
    }

    /// Waits up to a second for `condition`.
    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0 ..< 200 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    // MARK: Steps and conditions

    @Test("Only the steps that apply on this Mac show, in order")
    func stepsFollowWhatIsOn() {
        #expect(NotchTour.steps(previewsOn: false, shelfOn: false, hasCapsule: false) == [.tray, .ears, .done])
        #expect(NotchTour.steps(previewsOn: true, shelfOn: true, hasCapsule: true) == NotchTour.Step.allCases)
        #expect(NotchTour.steps(previewsOn: false, shelfOn: true, hasCapsule: true) == [.tray, .ears, .shelf, .capsule, .done])
        #expect(NotchTour.steps(previewsOn: true, shelfOn: false, hasCapsule: false) == [.tray, .ears, .previews, .done])
    }

    @Test("It starts only with the bar shown, unlocked, set up, nothing above, not quiet and after 2 s idle")
    func mayStartNeedsEveryCondition() {
        #expect(NotchTour.mayStart(Self.clear))
        let blockers: [(inout NotchTour.Conditions) -> Void] = [
            { $0.barShown = false }, { $0.screenLocked = true }, { $0.onboardingDone = false },
            { $0.somethingAbove = true }, { $0.quiet = true }, { $0.idleSeconds = 1.9 },
        ]
        for block in blockers {
            var conditions = Self.clear
            block(&conditions)
            #expect(!NotchTour.mayStart(conditions))
        }
        var exactlyIdle = Self.clear
        exactlyIdle.idleSeconds = NotchTour.idleBeforeStart
        #expect(NotchTour.mayStart(exactlyIdle))
    }

    @Test("A replay says why it can't show, and needs no idle wait")
    func replayBlockedSaysWhy() {
        var busy = Self.clear
        busy.idleSeconds = 0
        #expect(NotchTour.replayBlocked(busy) == nil)
        var hidden = Self.clear
        hidden.barShown = false
        #expect(NotchTour.replayBlocked(hidden)?.contains("hidden") == true)
        var locked = Self.clear
        locked.screenLocked = true
        #expect(NotchTour.replayBlocked(locked)?.contains("hidden") == true)
        var unset = Self.clear
        unset.onboardingDone = false
        #expect(NotchTour.replayBlocked(unset)?.contains("Finish") == true)
        var quiet = Self.clear
        quiet.quiet = true
        #expect(NotchTour.replayBlocked(quiet)?.contains("Focus") == true)
        var above = Self.clear
        above.somethingAbove = true
        #expect(NotchTour.replayBlocked(above)?.contains("Quick Search") == true)
    }

    @Test("Only a hidden Island or a locked screen ends a tour that shows")
    func endsShowingOnHiddenOrLocked() {
        #expect(!NotchTour.endsShowing(Self.clear))
        var hidden = Self.clear
        hidden.barShown = false
        #expect(NotchTour.endsShowing(hidden))
        var locked = Self.clear
        locked.screenLocked = true
        #expect(NotchTour.endsShowing(locked))
        var other = Self.clear
        other.quiet = true
        other.somethingAbove = true
        other.idleSeconds = 0
        #expect(!NotchTour.endsShowing(other))
    }

    @Test("A callout centres under what it points at and stays on the screen")
    func calloutFrameCentresAndClamps() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let notch = CGRect(x: 656, y: 950, width: 200, height: 32)
        let frame = NotchTour.calloutFrame(size: CGSize(width: 320, height: 120), under: notch, screenFrame: screen)
        #expect(frame == CGRect(x: 596, y: 822, width: 320, height: 120))
        let edge = CGRect(x: 1480, y: 950, width: 40, height: 32)
        let clamped = NotchTour.calloutFrame(size: CGSize(width: 320, height: 120), under: edge, screenFrame: screen)
        #expect(clamped.maxX == screen.maxX)
    }

    // MARK: When it starts

    @Test("A launch with the suite on starts nothing, even unseen")
    func launchStartsNothing() async {
        let probe = Probe()
        let tour = tour(probe)
        tour.suiteEnabled(true)
        tour.suiteEnabled(true)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(!tour.isPending)
        #expect(probe.presented.isEmpty)
    }

    @Test("Turning the suite on starts it once the conditions hold, and finishing marks it seen")
    func turnOnStartsAndFinishMarksSeen() async {
        let probe = Probe()
        probe.conditions.idleSeconds = 0
        let tour = tour(probe)
        tour.suiteEnabled(false)
        tour.suiteEnabled(true)
        #expect(tour.isPending)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(probe.presented.isEmpty)
        probe.conditions.idleSeconds = 3
        #expect(await eventually { tour.isShowing })
        #expect(tour.step == .tray)
        #expect(probe.announced == ["Step 1 of 4: The tray"])
        tour.back()
        #expect(tour.index == 0)
        tour.next()
        tour.next()
        tour.back()
        #expect(tour.step == .ears)
        #expect(!tour.hasSeen)
        tour.next()
        tour.next()
        #expect(tour.step == .done)
        tour.next()
        #expect(!tour.isShowing)
        #expect(tour.hasSeen)
        #expect(probe.presented == [.tray, .ears, .previews, .ears, .previews, .done, nil])
    }

    @Test("A seen tour doesn't come back on its own")
    func seenTourStaysAway() async {
        store.set(NotchTour.version, forKey: NotchTourController.seenKey)
        let probe = Probe()
        let tour = tour(probe)
        tour.suiteEnabled(false)
        tour.suiteEnabled(true)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(!tour.isPending)
        #expect(probe.presented.isEmpty)
    }

    @Test("Skip marks it seen; a wait that never started leaves it unseen")
    func skipMarksSeenButWaitingDoesNot() async {
        let probe = Probe()
        probe.conditions.quiet = true
        let tour = tour(probe)
        tour.suiteEnabled(false)
        tour.suiteEnabled(true)
        tour.suiteEnabled(false)
        #expect(!tour.isPending)
        #expect(!tour.hasSeen)
        probe.conditions.quiet = false
        tour.suiteEnabled(true)
        #expect(await eventually { tour.isShowing })
        tour.end()
        #expect(tour.hasSeen)
        #expect(probe.presented.last == .some(nil))
    }

    @Test("The Island hiding, or the suite turning off, ends a tour that shows and marks it seen")
    func hidingOrTurningOffEndsIt() async {
        let probe = Probe()
        let tour = tour(probe)
        tour.suiteEnabled(false)
        tour.suiteEnabled(true)
        #expect(await eventually { tour.isShowing })
        probe.conditions.barShown = false
        #expect(await eventually { !tour.isShowing })
        #expect(tour.hasSeen)

        store.removeObject(forKey: NotchTourController.seenKey)
        probe.conditions.barShown = true
        tour.suiteEnabled(false)
        tour.suiteEnabled(true)
        #expect(await eventually { tour.isShowing })
        tour.suiteEnabled(false)
        #expect(!tour.isShowing)
        #expect(tour.hasSeen)
    }

    @Test("Debug's -RebrabNotchTourOnStart starts it with the suite's first start, seen or not, once")
    func debugStartsWithSuite() async {
        store.set(NotchTour.version, forKey: NotchTourController.seenKey)
        let probe = Probe()
        let tour = tour(probe, startsWithSuite: true)
        tour.suiteEnabled(false)
        #expect(!tour.isPending)
        tour.suiteEnabled(true)
        #expect(await eventually { tour.isShowing })
        tour.end()
        tour.suiteEnabled(false)
        tour.suiteEnabled(true)
        #expect(!tour.isPending)
    }

    @Test("A wait that can't start backs off, then gives up unseen, and the next turn-on tries again")
    func waitBacksOffAndGivesUp() async {
        let probe = Probe()
        probe.conditions.barShown = false
        let tour = tour(probe)
        tour.longestPoll = .milliseconds(40)
        tour.longestWait = .milliseconds(200)
        tour.suiteEnabled(false)
        tour.suiteEnabled(true)
        #expect(await eventually { !tour.isPending })
        // Sleeps of 5, 10, 20, then 40 ms until 200 ms have passed: 9 looks, where a steady
        // 5 ms poll would take 41.
        #expect(probe.looks <= 12)
        #expect(!tour.hasSeen)
        #expect(probe.presented.isEmpty)
        let looks = probe.looks
        try? await Task.sleep(for: .milliseconds(100))
        #expect(probe.looks == looks, "nothing looks once the wait gave up")
        tour.suiteEnabled(false)
        tour.suiteEnabled(true)
        #expect(tour.isPending)
    }

    @Test("A waiting tour's task doesn't keep the controller alive through its sleep")
    func waitHoldsTheControllerOnlyToLook() async {
        let probe = Probe()
        probe.conditions.quiet = true
        var tour: NotchTourController? = tour(probe)
        tour?.firstPoll = .seconds(30)
        tour?.longestPoll = .seconds(30)
        weak let released = tour
        tour?.suiteEnabled(false)
        tour?.suiteEnabled(true)
        #expect(await eventually { probe.looks == 1 })
        tour = nil
        #expect(released == nil)
    }

    // MARK: Replay

    @Test("Replay starts at once when the Island can show it, and otherwise says why")
    func replayStartsOrSaysWhy() async {
        store.set(NotchTour.version, forKey: NotchTourController.seenKey)
        let probe = Probe()
        probe.conditions.somethingAbove = true
        let tour = tour(probe)
        tour.replay()
        #expect(!tour.isShowing)
        #expect(tour.replayMessage != nil)
        #expect(probe.presented.isEmpty)
        probe.conditions.somethingAbove = false
        probe.conditions.idleSeconds = 0
        tour.replay()
        #expect(tour.isShowing)
        #expect(tour.replayMessage == nil)
        #expect(probe.presented == [.tray])
        probe.conditions.screenLocked = true
        #expect(await eventually { !tour.isShowing })
    }

    // MARK: The panel

    @Test("The callout's panel doesn't take the key window, and keeps the frame under its anchor")
    func panelShowsWithoutTakingKeyAndKeepsItsFrame() async throws {
        let probe = Probe()
        let tour = tour(probe)
        tour.replay()
        let offScreen = CGRect(x: -30000, y: -30000, width: 200, height: 32)
        let callout = CGSize(width: NotchTourCallout.width, height: 128)
        let presenter = NotchTourPresenter(tour: tour, measure: { callout }) { _ in
            (offScreen, CGRect(x: -30500, y: -30500, width: 1200, height: 900))
        }
        let keyBefore = NSApp.keyWindow
        presenter.show(.tray)
        let panel = try #require(presenter.window as? NotchTourPanel)
        #expect(panel.isVisible)
        #expect(!panel.isKeyWindow)
        #expect(NSApp.keyWindow === keyBefore)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
        #expect(panel.contentView is PanelContent)
        // Centred under what it points at, 8 pt below it, at the measured size; and nothing but the
        // presenter resizes it, or it grows from the anchor's centre as it did live.
        let placed = CGRect(x: offScreen.midX - callout.width / 2, y: offScreen.minY - 8 - callout.height, width: callout.width, height: callout.height)
        #expect(panel.frame == placed)
        try await Task.sleep(for: .milliseconds(600))
        #expect(panel.frame == placed)
        presenter.show(nil)
        #expect(presenter.window == nil)
    }
}
