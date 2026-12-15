//
//  HIDEventManager+ClickReveal.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

/// What a click on empty menu bar space does to a section, out of HIDEventManager+ShowOnClick.swift, which the lint
/// baseline holds at its size.
extension HIDEventManager {
    /// Whether a click reveals the section: only a hidden one, and never during Zen Mode (MB-REV-016). A click on a
    /// section that is out still puts it away, Zen or not.
    static func clickReveals(sectionIsHidden: Bool, isZenModeActive: Bool) -> Bool {
        sectionIsHidden && !isZenModeActive
    }

    /// Drops a pending smart rehide, so a section the user has just revealed
    /// is not put away by the click that preceded the reveal.
    func cancelSmartRehide() {
        rehideController?.note(.inputReveal)
    }

    /// Reveals section at once, the way a scroll does, or puts it away if
    /// it is already out.
    ///
    /// Not under the reveal mask: the mask waits for a fresh capture, so a
    /// click would pay a cold stream start that a scroll does not.
    func revealSection(_ name: MenuBarSection.Name) {
        guard let appState, let section = appState.menuBarManager.section(withName: name) else { return }
        // During Zen a reveal is refused before it touches the rehide, hover or ownership state.
        let isHidden = section.isHidden
        if isHidden, !Self.clickReveals(sectionIsHidden: isHidden, isZenModeActive: appState.menuBarManager.isZenModeActive) {
            Self.diagLog.debug("click: no reveal of a hidden section during Zen")
            return
        }
        cancelSmartRehide()
        // A click takes the section over from hover, with the full rehide delay.
        isHoverReveal = false
        // Stamped first: a capture prewarm woken by this click must not undo
        // the reveal the user asked for.
        appState.menuBarManager.noteUserRevealOwnership()
        if section.isHidden {
            section.show(origin: .request)
        } else {
            section.hideByHand()
        }
    }
}
