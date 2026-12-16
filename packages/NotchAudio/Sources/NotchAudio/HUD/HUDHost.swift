//
//  HUDHost.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import NotchCoreUI

/// What the app gives the HUDs module, besides its context: the Island's half of admission, the
/// arbiter's placements, Quiet the notch and the strict active display (S10 plan §4). Without a
/// host the module takes no key.
@MainActor
public struct HUDHost {
    /// The Island's answer for a display (`IslandController.hudAdmission(on:)`).
    public var islandAdmission: (CGDirectDisplayID?) -> HUDAdmission
    /// Whether an activity is placed on a Surface now.
    public var isPlaced: (ActivityID, String) -> Bool
    /// Quiet the notch: true quiet, false not, nil unknown (`NotchFocusQuiet.state`).
    public var quietState: () -> Bool?
    /// Starts a confirming read of the Focus; the known state stands while it runs.
    public var confirmQuiet: () -> Void
    /// The display with the active menu bar, or nil when the window server can't say. Never falls
    /// back to the main display. Safe to call from any thread.
    public var activeDisplay: @Sendable () -> CGDirectDisplayID?
    /// Calls the handler whenever one of the app's admission inputs changes, saying what kind of
    /// signal it is, and returns a closure that stops it.
    public var observeAdmissionInputs: (@escaping @MainActor (HUDInputKind) -> Void) -> () -> Void

    public init(
        islandAdmission: @escaping (CGDirectDisplayID?) -> HUDAdmission,
        isPlaced: @escaping (ActivityID, String) -> Bool,
        quietState: @escaping () -> Bool?,
        confirmQuiet: @escaping () -> Void,
        activeDisplay: @escaping @Sendable () -> CGDirectDisplayID?,
        observeAdmissionInputs: @escaping (@escaping @MainActor (HUDInputKind) -> Void) -> () -> Void
    ) {
        self.islandAdmission = islandAdmission
        self.isPlaced = isPlaced
        self.quietState = quietState
        self.confirmQuiet = confirmQuiet
        self.activeDisplay = activeDisplay
        self.observeAdmissionInputs = observeAdmissionInputs
    }
}

/// What an admission input's change means (S10 plan §4).
public enum HUDInputKind: Sendable, Equatable {
    /// A raw Space or screen signal, the tray's phase, Quick Search or the Rebrab Bar, the Focus:
    /// admission is unknown at once, then recomputed.
    case invalidate
    /// The Island's state or Surfaces, which the HUD itself changes: only recomputed.
    case refresh
}

/// Whether S10's live checks have confirmed what interception relies on (S10 plan §6). Each is set
/// by the PR that records its live check. In the absence of blanket verification, only the
/// user's session-specific approval of a measured route can enable replacement.
public enum HUDVerified {
    /// "Play feedback when volume is changed" is `com.apple.sound.beep.feedback`, and its meaning
    /// is confirmed.
    public static let volumeFeedbackSetting = false
    /// The brightness floor and step parity are recorded, and a step sticks with auto-brightness on.
    public static let brightness = false
}
