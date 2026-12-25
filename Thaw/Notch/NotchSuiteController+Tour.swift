//
//  NotchSuiteController+Tour.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCore
import NotchIsland
import SwiftUI

extension NotchSuiteController {
    /// Gives the tour what it reads and where it draws. Nothing runs until the suite turns on.
    func wireTour() {
        tour.conditions = { [weak self] in self?.tourConditions() ?? Self.blockedTourConditions }
        tour.applicableSteps = { [weak self] in
            guard let self else { return [] }
            return NotchTour.steps(
                previewsOn: settings.previewsOnHover,
                shelfOn: running.values.contains { type(of: $0).acceptsDrops },
                hasCapsule: island?.hasCapsule == true
            )
        }
        let presenter = NotchTourPresenter(tour: tour) { [weak self] step in self?.tourAnchor(for: step) }
        tour.present = { [weak self] step in
            presenter.show(step)
            self?.showTourEar(NotchTour.showsEarActivity(for: step))
        }
        tour.announce = NotchTourPresenter.announce
    }

    private static let blockedTourConditions = NotchTour.Conditions(
        barShown: false, screenLocked: false, onboardingDone: false, somethingAbove: false, quiet: false, idleSeconds: 0
    )

    private func tourConditions() -> NotchTour.Conditions {
        let navigation = appState?.navigationState
        return NotchTour.Conditions(
            barShown: island?.states.values.contains { $0 != .hidden } == true,
            screenLocked: Self.isScreenLocked,
            onboardingDone: isOnboardingDone,
            somethingAbove: navigation?.isSearchPresented == true || navigation?.isThawBarPresented == true,
            quiet: focusQuiet.isQuiet,
            idleSeconds: CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: Self.anyInput)
        )
    }

    /// kCGAnyInputEventType: keyboard, pointer or trackpad.
    private static let anyInput = CGEventType(rawValue: ~0) ?? .null

    private static var isScreenLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    private var isOnboardingDone: Bool {
        guard let appState else { return false }
        return OnboardingSequencer.stage(
            hasCompletedFirstLaunch: Defaults.bool(forKey: .hasCompletedFirstLaunch),
            hasSeenOnboarding: Defaults.bool(forKey: .hasSeenOnboarding),
            accessibilityGranted: appState.permissions.permissionsState != .missing,
            seenOnboardingVersion: Defaults.integer(forKey: .onboardingVersion),
            currentOnboardingVersion: Constants.currentOnboardingVersion,
            owesPlacementQuestion: appState.settings.displaySettings.owesPlacementQuestion
        ) == .none
    }

    /// What a step points at: the Floating Capsule's pill for its step, the right ear for the
    /// ears and previews, the notch otherwise; on a shown Island, a notched one first.
    private func tourAnchor(for step: NotchTour.Step) -> (rect: CGRect, screenFrame: CGRect)? {
        guard let island else { return nil }
        let states = island.states
        let shown = island.screens().filter { states[$0.displayID].map { $0 != .hidden } ?? false }
        let wantsCapsule = step == .capsule
        guard let screen = shown.first(where: { ($0.capsuleRoom != nil) == wantsCapsule }) ?? shown.first else { return nil }
        let notch = screen.metrics.notch
        let rect = switch step {
        case .ears, .previews:
            CGRect(x: notch.maxX, y: notch.minY, width: CGFloat(settings.earWidth), height: notch.height)
        case .tray, .shelf, .capsule, .done:
            notch
        }
        return (rect, screen.metrics.screenFrame)
    }

    /// The tour's ear activity, for its ears step: the shell's own, placed ahead of every module
    /// so the step points at something drawn, and ended with the step or the tour.
    func showTourEar(_ shown: Bool) {
        if shown {
            publishShell(Activity(id: NotchTour.earActivity, lanes: [.trailing, .center], createdAt: Date()))
        } else if store.activities[NotchTour.earActivity] != nil {
            end(NotchTour.earActivity)
        }
    }

    /// An activity's compact view: the tour's ear for the shell's activity, else its module's.
    func compactView(for activity: ActivityID, lane: ActivityLane) -> AnyView? {
        activity.module == NotchTour.activityModule ? AnyView(NotchTourEar()) : running[activity.module]?.compactView(for: activity, lane: lane)
    }

    /// Quick Search's "Show Notch Tour": once the panel has gone, the tour shows, or a HUD says
    /// why not, as the Settings button's note does.
    func showTourFromSearch() async {
        guard isRunning, let reason = await tour.replayAfterSearchCloses() else { return }
        RebrabHUD.show(symbol: "exclamationmark.triangle", text: "\(reason)")
    }
}
