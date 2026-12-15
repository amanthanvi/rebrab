//
//  MenuBarManager+HeldHidden.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

/// The hidden section as a module's hold shows it (#416, r3 §4): which reveal the hold owns, when a section panel
/// keeps it parked, and how its last release closes only what it opened.
extension MenuBarManager {
    /// Whether the reveal of Hidden on the bar now is the holds' own: one a hold opened and nobody has taken since. Hidden
    /// seen through an open Always Hidden, or one the person or Rebrab opened, is not.
    var holdOwnsHiddenReveal: Bool {
        revealAttribution.holdOwnsReveal && sectionController.revealedSection == .hidden
    }

    /// Whether an independent presentation takes precedence over an inline hold, which then stays registered and
    /// shows nothing: Zen's end restoring one, a section panel of Hidden or Always Hidden up now, or an open folder, which
    /// an inline reveal would close (r3 §2).
    var independentPanelTakesPrecedence: Bool {
        if zenRestore.pendingPanel != nil { return true }
        guard let panel = thawBarPanelIfCreated, panel.isVisible else { return false }
        if panel.presentation == .folder { return true }
        return panel.currentSection == .hidden || panel.currentSection == .alwaysHidden
    }

    /// The last holder let go: closes the holds' own inline Hidden and nothing else. Not `MenuBarSection.hide`, which
    /// relocks and closes the Rebrab Bar: Always Hidden, a Bar panel, its rehide and every grant stay as they are.
    func withdrawHoldOwnedHidden() {
        guard holdOwnsHiddenReveal else { return }
        rehideController?.hidden(.hidden, closingPresentation: false)
        // As a hide does: Always Show keeps what it shows.
        if shouldAlwaysShowHiddenItems {
            synchronizeAlwaysShowHiddenItems(closingSections: true)
        } else {
            sectionController.hideRevealedSections()
        }
        for section in sections {
            section.desiredState = .hideSection
            section.updateControlItemState(for: nil)
        }
    }

    /// A Rebrab Bar panel closed (#416, r3 §4.2): a hold that waits behind it (`waitsBehindPanel`) shows Hidden again
    /// through its own gates; any other hold, such as one the person closed by hand, stays as it is. On the next turn, so the close, and the hide it may run inside, have finished first; then
    /// `revealAgainIfHeld` reads again whether a holder is left (a Privacy withdrawal leaves none), whether Zen keeps
    /// reveals back, and whether another panel now takes precedence.
    func reconcileParkedHold() {
        guard let holds = HeldSectionReveals.current, holds.isHeld, holds.waitsBehindPanel else { return }
        Task { @MainActor [weak holds] in
            // Only a hold still waiting: a hand close since, or the hold's end, cleared it.
            guard let holds, holds.waitsBehindPanel else { return }
            _ = HeldSectionReveals.revealAgainIfHeld(.hidden, holds: holds)
        }
    }

    /// The section names Zen's end will show again, for logs and tests.
    var sectionsRevealedBeforeZenMode: Set<MenuBarSection.Name> {
        zenRestore.sections
    }
}
