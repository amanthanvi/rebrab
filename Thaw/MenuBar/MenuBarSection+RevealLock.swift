//
//  MenuBarSection+RevealLock.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// A shortcut always starts keyboard navigation if the Bar opens. Only the dedicated pointer
/// shortcut overrides both the inline choice and the Bar's placement for this reveal.
nonisolated enum SectionShortcut {
    case section
    case barAtPointer
}

extension MenuBarSection {
    /// Toggles the requested presentation. A click, hotkey or menu command asks to unlock a locked section
    /// (MB-SEC-056). The callback reports whether the presentation changed after any authentication.
    func toggle(
        triggeredByHotkey shortcut: SectionShortcut? = nil,
        origin: RevealOrigin = .request,
        onResolved: (@MainActor (Bool) -> Void)? = nil
    ) {
        if !isPresented(for: shortcut) {
            show(triggeredByHotkey: shortcut, origin: origin, onResolved: onResolved)
        } else {
            hideByHand()
            onResolved?(!isPresented(for: shortcut))
        }
    }

    /// A close by hand (#416): a hold that waits behind this section's panel stays closed until another hold begins.
    /// The wait ends before the close, so a return that the panel's own close queued on the same press finds none.
    func hideByHand() {
        HeldSectionReveals.current?.closedByHand()
        hide()
    }

    /// A close by hand whose hide runs on the next turn, as a click on empty bar space does: the wait ends now.
    func hideByHandOnNextTurn() {
        HeldSectionReveals.current?.closedByHand()
        Task { hide() }
    }

    /// Whether the reveal lock lets this reveal go ahead now. A request to a locked section asks, and
    /// reveals once the person unlocks it.
    func passesRevealLock(
        _ origin: RevealOrigin,
        triggeredByHotkey shortcut: SectionShortcut?,
        forcingInline: Bool,
        on eventScreen: NSScreen?,
        onResolved: (@MainActor (Bool) -> Void)? = nil
    ) -> Bool {
        guard let menuBarManager else { return true }
        return menuBarManager.revealGate.admits(
            revealing: name,
            origin: origin,
            onOutcome: { [weak self] unlocked in
                // If unlock succeeded, retry already ran show(...) and invoked onResolved.
                if !unlocked || self == nil {
                    onResolved?(false)
                }
            },
            retry: { [weak self] in
                guard let self else { return }
                show(
                    triggeredByHotkey: shortcut,
                    forcingInline: forcingInline,
                    on: eventScreen,
                    origin: origin,
                    onResolved: onResolved
                )
                // A hotkey reveal that went through the dialog stays until hidden, as one that didn't (no hover rehide).
                if let shortcut, isPresented(for: shortcut) {
                    self.menuBarManager?.showOnHoverAllowed = false
                }
            }
        )
    }

    /// Closes the Rebrab Bar for an inline reveal of name, which already passed the reveal lock: the close keeps the grants
    /// the reveal needs, so the controller's reveal and the plan agree (MB-SEC-056).
    func closeRebrabBar(handingOver name: Name, in menuBarManager: MenuBarManager) {
        guard let panel = menuBarManager.thawBarPanelIfCreated else { return }
        panel.handsOverRevealOf = RevealGate.sectionsShown(revealing: name)
        panel.close()
    }
}
