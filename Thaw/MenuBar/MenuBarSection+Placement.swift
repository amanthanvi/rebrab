//
//  MenuBarSection+Placement.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarModel

// Where a reveal opens and whether it has anything to do, kept apart from MenuBarSection.swift, which needs a live
// ControlItem, AppState and NSScreen.

extension AppSettings {
    /// Whether section opens in the Rebrab Bar on displayID. Only settings decide, never what fits or what macOS has
    /// folded at that moment, so the same gesture always opens the same place.
    ///
    /// Layout's automatic hiding counts as choosing the Bar: the items it moves out of the way are listed nowhere else.
    func opensInRebrabBar(_ section: MenuBarSectionName, on displayID: CGDirectDisplayID) -> Bool {
        displaySettings.useThawBar(for: displayID, section: section) || layout.hidesItemsThatDoNotFit
    }
}

extension MenuBarSection {
    /// Whether show has anything to do: the section is hidden, or the reveal must be on the bar and the
    /// section is still hidden there, as it is while the Rebrab Bar panel shows it.
    static nonisolated func shouldReveal(isHidden: Bool, forcingInline: Bool, isHiddenInline: Bool) -> Bool {
        isHidden || (forcingInline && isHiddenInline)
    }
}

#if DEBUG
    extension MenuBarSection {
        /// Tests of show() (MenuBarSectionShowTests): the Rebrab Bar's opening observed rather than drawn.
        @TaskLocal static var rebrabBarForTesting: (@MainActor @Sendable (Name) -> Void)?
    }
#endif
