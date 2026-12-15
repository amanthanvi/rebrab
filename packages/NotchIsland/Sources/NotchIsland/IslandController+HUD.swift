//
//  IslandController+HUD.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI

/// What the HUD admission reads besides each unit: the Surfaces' generation, and whether a
/// visibility recheck is still to come.
struct IslandHUDState {
    /// Bumped whenever the Surfaces change: a screen came or went, or changed kind.
    var generation = 0
    /// True from a recheck's start until its last read (at 1.2 s): visibility is unknown meanwhile.
    var recheckPending = false
}

public extension IslandController {
    /// Whether a HUD would be seen now on `displayID`, read from each source rather than from what
    /// the Island last drew (S10 plan §4). Nil, or a display with no Island, has no target. It
    /// re-reads the bar's visibility as `refreshVisibility()` does, so a full-screen Space that
    /// came without a signal is caught here.
    func hudAdmission(on displayID: CGDirectDisplayID?) -> HUDAdmission {
        guard let displayID, let unit = units[displayID] else { return .refused(.noTarget) }
        guard !hudState.recheckPending else { return .unknown }
        unit.refreshVisibility()
        // The read may have stopped the controller or removed this Island.
        guard isRunning, units[displayID] === unit else { return .refused(.noTarget) }
        guard unit.visibility == .shown else { return .refused(.notShown) }
        // Open, closing or opening all count as open.
        if unit.machine.phase != .closed { return .refused(.trayOpen) }
        if isOpeningBlocked() { return .refused(.blocked) }
        if unit.screen.isCapsule, !unit.tracking.isVisible { return .refused(.pillHidden) }
        return .admitted(surface: unit.screen.surfaceID, generation: hudState.generation)
    }

    /// The earliest raw Space or screen signal, before any debounce: visibility is unknown to the HUDs
    /// at once, and stays unknown until the rechecks this starts have read the bar (S10 plan §4).
    func markVisibilityUnknown() {
        scheduleVisibilityRechecks()
    }

    /// The Surfaces' generation, for a HUD admitted earlier to be checked against.
    var hudGeneration: Int {
        hudState.generation
    }
}

extension IslandController {
    /// A unit's tray phase changed: the HUDs' admission reads it (S10).
    func trayPhaseChanged() {
        onTrayPhaseChange?()
    }
}
