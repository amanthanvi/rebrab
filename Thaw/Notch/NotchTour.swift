//
//  NotchTour.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCore

/// The first-run tour of the notch (NS-SURF-017):
/// what it shows and when it may start. Pure, so both are tested.
enum NotchTour {
    /// Bumped for a change big enough to show the tour again.
    static let version = 1

    enum Step: String, CaseIterable, Sendable {
        case tray
        case ears
        case previews
        case shelf
        case capsule
        case done

        var title: String {
            switch self {
            case .tray: String(localized: "The tray")
            case .ears: String(localized: "The ears")
            case .previews: String(localized: "Previews")
            case .shelf: String(localized: "The Shelf")
            case .capsule: String(localized: "The Floating Capsule")
            case .done: String(localized: "That's the notch")
            }
        }

        var text: String {
            switch self {
            case .tray:
                String(localized: "Rest the pointer on the notch, or click it, to open the tray. Its pages are the modules you turn on.")
            case .ears:
                String(localized: "Beside the notch, the ears show what's live, such as what's playing or your next meeting.")
            case .previews:
                String(localized: "Rest the pointer on an ear for a larger look below the notch.")
            case .shelf:
                String(localized: "Drop files on the notch to keep them for later, then drag them out where you need them.")
            case .capsule:
                String(localized: "On a display without a notch, a pill in the menu bar does the same.")
            case .done:
                String(localized: "Change any of this in \(Constants.displayName) Settings › Notch, where you can also see this tour again.")
            }
        }
    }

    /// The steps that apply on this Mac, in order.
    static func steps(previewsOn: Bool, shelfOn: Bool, hasCapsule: Bool) -> [Step] {
        Step.allCases.filter { step in
            switch step {
            case .previews: previewsOn
            case .shelf: shelfOn
            case .capsule: hasCapsule
            case .tray, .ears, .done: true
            }
        }
    }

    /// The shell's own module ID for the tour's ear activity. No module has it, and a module's
    /// activity carrying it is refused, since modules publish only while they run.
    static let activityModule: ModuleID = "suite.tour"
    /// The ear the ears step points at, drawn only for that step.
    static let earActivity = ActivityID(module: activityModule, key: "ear")

    /// Whether a step shows the tour's ear activity: only the ears step does.
    static func showsEarActivity(for step: Step?) -> Bool {
        step == .ears
    }

    /// What decides whether the tour may show now.
    struct Conditions: Equatable, Sendable {
        var barShown: Bool
        var screenLocked: Bool
        var onboardingDone: Bool
        /// Quick Search or the Rebrab Bar is up.
        var somethingAbove: Bool
        var quiet: Bool
        /// Seconds since the last keyboard, pointer or trackpad input.
        var idleSeconds: Double
    }

    /// The input-free time before it starts, so a callout never lands under a moving pointer.
    static let idleBeforeStart: Double = 2

    /// Whether the tour may start now: the Island can show it and nothing is in the way.
    static func mayStart(_ conditions: Conditions) -> Bool {
        conditions.barShown && !conditions.screenLocked && conditions.onboardingDone && !conditions.somethingAbove
            && !conditions.quiet && conditions.idleSeconds >= idleBeforeStart
    }

    /// Whether a showing tour ends now: the Island hid, as in full screen or with an auto-hidden
    /// bar, or the screen locked. Quick Search, a Focus or input coming later don't end it.
    static func endsShowing(_ conditions: Conditions) -> Bool {
        !conditions.barShown || conditions.screenLocked
    }

    static func heading(for step: Step, at index: Int, of count: Int) -> String {
        String(localized: "Step \(index + 1) of \(count): \(step.title)")
    }

    /// Where a callout goes, in AppKit coordinates: centred under `anchor` (the notch, an ear or
    /// the Floating Capsule's pill), `gap` below it, kept on the screen.
    static func calloutFrame(size: CGSize, under anchor: CGRect, screenFrame: CGRect, gap: CGFloat = 8) -> CGRect {
        let width = min(size.width, screenFrame.width)
        let minX = min(max(anchor.midX - width / 2, screenFrame.minX), screenFrame.maxX - width)
        return CGRect(x: minX, y: max(anchor.minY - gap - size.height, screenFrame.minY), width: width, height: size.height)
    }

    /// Why a replay can't start now, in words, or nil when it can. A replay is asked for, so the
    /// idle wait doesn't apply.
    static func replayBlocked(_ conditions: Conditions) -> String? {
        if conditions.screenLocked || !conditions.barShown {
            return String(localized: "The notch is hidden now, as in full screen. Try again with the menu bar shown.")
        }
        if !conditions.onboardingDone {
            return String(localized: "Finish setting up \(Constants.displayName) first.")
        }
        if conditions.quiet {
            return String(localized: "A Focus quiets the notch now.")
        }
        if conditions.somethingAbove {
            return String(localized: "Close Quick Search or the \(Constants.displayName) Bar first.")
        }
        return nil
    }
}
