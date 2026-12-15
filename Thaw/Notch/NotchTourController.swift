//
//  NotchTourController.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import Observation

/// Runs the first-run tour of the notch (NS-SURF-017): once, after "Use the notch" is first
/// turned on, when nothing is in the way; skipped, finished or ended by the Island hiding, it is
/// marked seen and never comes back on its own. Settings can replay it.
@MainActor
@Observable
final class NotchTourController {
    /// The steps showing, empty while the tour isn't.
    private(set) var steps: [NotchTour.Step] = []
    private(set) var index = 0
    /// Why the last replay couldn't start, for Settings.
    private(set) var replayMessage: String?
    /// Waiting to start, from a turn-on of the suite until the conditions hold.
    @ObservationIgnored private(set) var isPending = false

    @ObservationIgnored let store: UserDefaults
    /// The conditions now; the app reads the Island, the screen, onboarding, Quiet and input.
    @ObservationIgnored var conditions: () -> NotchTour.Conditions = {
        NotchTour.Conditions(barShown: false, screenLocked: true, onboardingDone: false, somethingAbove: false, quiet: false, idleSeconds: 0)
    }
    /// The steps that apply now.
    @ObservationIgnored var applicableSteps: () -> [NotchTour.Step] = { NotchTour.steps(previewsOn: false, shelfOn: false, hasCapsule: false) }
    /// Shows a step's callout, or hides it for nil; the app's draws a non-activating panel.
    @ObservationIgnored var present: (NotchTour.Step?) -> Void = { _ in }
    /// Reads VoiceOver an announcement; the app's posts one.
    @ObservationIgnored var announce: (String) -> Void = { _ in }
    /// The wait's first sleep between looks at the conditions; each look that can't start the tour
    /// doubles it, up to `longestPoll`, so a tour kept waiting costs a wakeup a minute at most.
    @ObservationIgnored var firstPoll: Duration = .seconds(2)
    @ObservationIgnored var longestPoll: Duration = .seconds(60)
    /// How long the wait lasts before it gives up, leaving the tour unseen for the next turn-on.
    @ObservationIgnored var longestWait: Duration = .seconds(3600)
    /// The sleep between looks while the tour shows, for the Island hiding.
    @ObservationIgnored var showingPoll: Duration = .seconds(2)
    @ObservationIgnored private var lastEnabled: Bool?
    /// The displays whose tray is open now.
    @ObservationIgnored private var openTrays: Set<CGDirectDisplayID> = []
    /// How long a replay from Quick Search waits for the search panel to go, and how often it looks.
    @ObservationIgnored var searchCloseWait: Duration = .seconds(1)
    @ObservationIgnored var searchCloseLook: Duration = .milliseconds(50)
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    /// Debug's `-RebrabNotchTourOnStart`: the suite's first start waits for the tour, seen or not.
    @ObservationIgnored private var startsWithSuite: Bool

    static let seenKey = "NotchTourVersionSeen"

    init(store: UserDefaults = Defaults.store, startsWithSuite: Bool = false) {
        self.store = store
        self.startsWithSuite = startsWithSuite
    }

    var isShowing: Bool {
        !steps.isEmpty
    }

    var step: NotchTour.Step? {
        steps.indices.contains(index) ? steps[index] : nil
    }

    var hasSeen: Bool {
        store.integer(forKey: Self.seenKey) >= NotchTour.version
    }

    /// Follows "Use the notch". The first value is the launch's, never a turn-on, so a launch
    /// with the suite on starts nothing; a later turn-on starts the wait if the tour is unseen.
    /// Turning the suite off ends a tour that shows and drops one that waits.
    func suiteEnabled(_ enabled: Bool) {
        defer { lastEnabled = enabled }
        if enabled, startsWithSuite {
            startsWithSuite = false
            waitToStart()
            return
        }
        guard let lastEnabled, lastEnabled != enabled else { return }
        if enabled, !hasSeen {
            waitToStart()
        } else if !enabled {
            end()
        }
    }

    /// Waits until the tour may start, then starts it, backing off as it waits and giving up after
    /// `longestWait`; while it shows, ends it if the Island hides.
    func waitToStart() {
        isPending = true
        watch()
    }

    /// Settings' replay: starts now if the Island can show it, else says why.
    func replay() {
        if let reason = NotchTour.replayBlocked(conditions()) {
            replayMessage = reason
            return
        }
        replayMessage = nil
        start()
        watch()
    }

    /// Quick Search's "Show Notch Tour": waits for the search panel to close, then replays as
    /// Settings does. Returns why it can't show, or nil when it showed.
    func replayAfterSearchCloses() async -> String? {
        let deadline = ContinuousClock.now + searchCloseWait
        while conditions().somethingAbove, ContinuousClock.now < deadline {
            try? await Task.sleep(for: searchCloseLook)
        }
        replay()
        return replayMessage
    }

    /// Follows each display's tray. Closing the tray ends a tour that shows and marks it seen,
    /// as the plan says (§1.3): the tour never opens the tray, so a close is the user's.
    func islandState(on display: CGDirectDisplayID, isTrayOpen: Bool) {
        let wasOpen = !openTrays.isEmpty
        if isTrayOpen {
            openTrays.insert(display)
        } else {
            openTrays.remove(display)
        }
        if wasOpen, openTrays.isEmpty, isShowing {
            end()
        }
    }

    func next() {
        if index + 1 < steps.count {
            index += 1
            showStep()
        } else {
            end()
        }
    }

    func back() {
        guard index > 0 else { return }
        index -= 1
        showStep()
    }

    /// Ends it: a tour that showed is marked seen; one only waiting stays unseen.
    func end() {
        isPending = false
        watchTask?.cancel()
        watchTask = nil
        guard isShowing else { return }
        store.set(NotchTour.version, forKey: Self.seenKey)
        steps = []
        index = 0
        present(nil)
    }

    private func start() {
        isPending = false
        steps = applicableSteps()
        index = 0
        showStep()
    }

    /// Looks at the conditions until there's nothing to wait for. The task holds the controller
    /// only for each look, never through a sleep.
    private func watch() {
        watchTask?.cancel()
        watchTask = Task { [weak self] in
            var delay = self?.firstPoll ?? .seconds(2)
            var waited = Duration.zero
            while !Task.isCancelled, let next = self?.look(delay: &delay, waited: waited) {
                try? await Task.sleep(for: next, tolerance: next / 2)
                waited += next
            }
        }
    }

    /// One look: starts or ends the tour, or gives up waiting. Returns how long to sleep before
    /// the next look, or nil when there's nothing left to watch.
    private func look(delay: inout Duration, waited: Duration) -> Duration? {
        let now = conditions()
        if isShowing {
            if NotchTour.endsShowing(now) {
                end()
                return nil
            }
            return showingPoll
        }
        guard isPending else { return nil }
        if NotchTour.mayStart(now) {
            start()
            return showingPoll
        }
        guard waited < longestWait else {
            // As at the end of a session: unseen, so the next turn-on tries again.
            isPending = false
            return nil
        }
        let next = delay
        delay = min(delay * 2, longestPoll)
        return next
    }

    private func showStep() {
        present(step)
        if let heading {
            announce(heading)
        }
    }

    /// "Step 2 of 5: The ears", the callout's heading and its announcement.
    var heading: String? {
        step.map { NotchTour.heading(for: $0, at: index, of: steps.count) }
    }
}
