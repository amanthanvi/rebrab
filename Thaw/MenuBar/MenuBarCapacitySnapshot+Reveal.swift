//
//  MenuBarCapacitySnapshot+Reveal.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControlCore

extension MenuBarCapacitySnapshot {
    /// The room a reveal on screen has, from cached geometry only (M2 S3): the item cache, the section controller's
    /// cached overflow answer and the cached application menu frame. A reveal makes no Accessibility query.
    @MainActor
    static func forReveal(on screen: NSScreen, appState: AppState) -> Self {
        capture(
            on: screen,
            items: appState.itemManager.managedItems,
            overflowControlBounds: appState.menuBarManager.sectionController.nativeOverflowControlBounds(on: screen.displayID),
            reservedBounds: appState.notchSuite.reservedBounds(on: screen.displayID),
            cachedGeometryOnly: true
        )
    }

    /// Whether a reveal's items would overflow inline on screen (MenuBarSection.overflowsInline), from forReveal's
    /// cached geometry. With no usable capacity and no answer yet about macOS's overflow there (a cold reveal), it counts
    /// as overflowing, so an ordinary reveal opens the Rebrab Bar while the observation resolves; an explicit inline
    /// reveal still goes inline (MenuBarSection.presentsInRebrabBar).
    @MainActor
    static func revealOverflowsInline(on screen: NSScreen, appState: AppState, totalItemsWidth: CGFloat, allowHidingApplicationMenus: Bool) -> Bool {
        let capacity = forReveal(on: screen, appState: appState)
        let width = capacity.availableWidth(applicationMenus: allowHidingApplicationMenus ? .hidden : .visible)
        let answer = width == nil ? (appState.menuBarManager.sectionController as? RebrabSectionController)?.filteredOverflowState(on: screen.displayID) : nil
        return revealOverflows(totalItemsWidth: totalItemsWidth, availableWidth: width, answer: answer)
    }

    /// The decision: more items than room overflow; with no known room, only an unknown overflow answer (a cold reveal)
    /// does, so the Rebrab Bar opens while the observation resolves. No answer at all keeps the old default, inline.
    nonisolated static func revealOverflows(totalItemsWidth: CGFloat, availableWidth: CGFloat?, answer: NativeOverflow.State?) -> Bool {
        guard let availableWidth else { return answer == .unknown }
        return totalItemsWidth > availableWidth
    }
}
