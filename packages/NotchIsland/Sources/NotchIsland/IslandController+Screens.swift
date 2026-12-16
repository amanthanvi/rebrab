//
//  IslandController+Screens.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI

extension IslandController {
    /// One pass of refreshScreens(): drops the Islands whose screens went, updates the others,
    /// and makes one for each new screen.
    ///
    /// A callback during the pass (a visibility or menu-frame read) may ask for another pass or stop
    /// the controller. Either way the pass ends at its next step, before drawing anything or
    /// publishing: a unit that loses its screen never shows a panel, and nothing is created after
    /// `stop()`. A unit whose arbitration an ended pass didn't apply gets it in the next one.
    func refreshScreensOnce() {
        let current = screens()
        guard continuesRefresh else { return }
        let ids = Set(current.map(\.displayID))
        for (id, unit) in units where !ids.contains(id) {
            unit.tearDown()
            units[id] = nil
        }
        for screen in current {
            guard continuesRefresh else { return }
            if let unit = units[screen.displayID] {
                unit.update(screen: screen)
            } else {
                let unit = IslandUnit(screen: screen, controller: self)
                units[screen.displayID] = unit
                // Visibility first, so the first state it draws already knows whether the bar is there.
                unit.refreshVisibility()
            }
            // Only a unit still in place, in a pass still wanted, draws.
            guard continuesRefresh else { return }
            if let unit = units[screen.displayID], !unit.hasAppliedArbitration {
                unit.update(arbitration: arbitration)
            }
        }
        guard continuesRefresh else { return }
        refreshVisibility()
        guard continuesRefresh else { return }
        publishExcludedRects()
        publishSurfacesIfChanged()
        guard continuesRefresh else { return }
        // A screen that went may have taken the only open tray with it.
        updateEscapeMonitors()
        updateClickMonitors()
    }

    /// Whether the pass running now should go on: the controller runs and no newer pass was asked for.
    var continuesRefresh: Bool {
        isRunning && !needsAnotherRefresh
    }
}

public extension IslandController {
    /// Only what a visible panel is drawing on a settled screen. Do not count a collapsed
    /// panel, a capsule ordered out for the hidden menu bar, or a placement behind another page.
    func visibleModules(includingCompact: Bool = true) -> [ModuleID] {
        guard isRunning, !hudState.recheckPending else { return [] }
        return units.values.flatMap { unit -> [ModuleID] in
            guard unit.visibility == .shown, unit.panel?.isVisible == true else { return [] }
            guard unit.appliedState == .compact else { return unit.drawnModules(for: unit.appliedState) }
            guard includingCompact else { return [] }
            // A placement can still belong to a module after the space beside the notch
            // has disappeared. Only count lanes with actual room in the applied geometry.
            if unit.screen.isCapsule { return [unit.model.center?.module].compactMap(\.self) }
            let trailing = unit.appliedBody.maxX > unit.screen.metrics.notch.maxX + 0.5
            return [unit.drawsLeftEar ? unit.model.leading?.module : nil, trailing ? unit.model.trailing?.module : nil].compactMap(\.self)
        }
    }

    /// Re-reads whether each screen's bar lets the Island draw.
    func refreshVisibility() {
        // A visibility read can remove Islands or stop the controller; only live ones go on.
        for (id, unit) in units {
            guard isRunning, units[id] === unit else { continue }
            unit.refreshVisibility()
        }
        updateLeftEarRefresh()
    }

    /// Rechecks visibility at 0, 0.4 and 1.2 s, because full-screen transitions change
    /// the bar mid-animation. A newer change replaces the pending rechecks.
    func scheduleVisibilityRechecks() {
        recheckTask?.cancel()
        // A HUD's admission is unknown until the last recheck has read the bar (S10 plan §4).
        hudState.recheckPending = true
        onVisibleContentChange?()
        recheckTask = Task { [weak self] in
            // Sleeps of 0, 400 and 800 ms put the rechecks at 0, 0.4 and 1.2 s.
            for delay in [Duration.zero, .milliseconds(400), .milliseconds(800)] {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                self?.refreshVisibility()
            }
            self?.hudState.recheckPending = false
            self?.onVisibleContentChange?()
        }
    }
}
