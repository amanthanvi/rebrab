//
//  MenuBarSection+ZenRestore.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

extension MenuBarSection {
    /// Zen's end restoring this section's Rebrab Bar panel (#416, r3 §4.2): through the reveal lock as any automatic reveal,
    /// then into the panel with stillCurrent fencing its install and order-front. Nothing happens once the restore is stale.
    func restoreInRebrabBar(stillCurrent: @escaping @MainActor () -> Bool) {
        guard let menuBarManager, isEnabled, isHidden, !isRevealUnavailable, let screen = screenForThawBar else { return }
        guard passesRevealLock(.automatic, triggeredByHotkey: nil, forcingInline: false, on: screen), stillCurrent() else { return }
        menuBarManager.rehideController?.revealed()
        // The panel comes back because it was open before Zen, not for the fit: the fit's log line isn't this one's.
        diagLog.info("show: restoring the section panel that was open before Zen")
        presentInRebrabBar(on: screen, fit: RevealFit(prefersRebrabBar: true), triggeredByHotkey: nil, in: menuBarManager, restore: stillCurrent)
    }

    /// The person, or Rebrab's own policy, asked for a reveal that a hold's inline Hidden already shows: once that ask
    /// passes the reveal lock as a reveal would, the reveal is theirs, and the hold's last release leaves it (#416). An ask
    /// the lock refuses, or one made by a hold, takes nothing.
    func takeOverHeldReveal(_ origin: RevealOrigin, triggeredByHotkey: SectionShortcut?, on eventScreen: NSScreen?) {
        guard let menuBarManager, name != .alwaysHidden, !menuBarManager.revealAttribution.isInModuleHoldCall,
              menuBarManager.holdOwnsHiddenReveal
        else { return }
        let episode = menuBarManager.revealAttribution.episode
        guard passesRevealLock(origin, triggeredByHotkey: triggeredByHotkey, forcingInline: false, on: eventScreen) else { return }
        menuBarManager.revealAttribution.takeOwnership(of: episode)
    }
}
