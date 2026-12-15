//
//  HIDEventManager+MenuBarItemDrag.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3
//

import AppKit
import Foundation
import MenuBarModel

/// Immutable press-time origin captured on ⌘-mouse-down for drag admission and synchronous membership handoff (wringer 04#1.9).
nonisolated struct DragPressOrigin: Equatable, Sendable {
    let tag: MenuBarItemTag?
    let location: CGPoint
}

/// Holds the active press-time origin and direct main-actor drag lifecycle callbacks outside `HIDEventManager`.
@MainActor
final class DragOriginBridge {
    var pressOrigin: DragPressOrigin?
    var onStarted: (@MainActor (DragPressOrigin) -> Void)?
    var onEnded: (@MainActor () -> Void)?

    func clearCallbacks() {
        onStarted = nil
        onEnded = nil
    }
}

extension HIDEventManager {
    // MARK: Handle Menu Bar Item Drag Stop

    /// Ends an item drag, and arranges for the cache to catch up with wherever
    /// the user dropped things.
    func handleMenuBarItemDragStop() {
        // Every release forgets the grabbed item and press location, also when no drag started (RC8).
        pressedItemTag = nil
        dragOriginBridge.pressOrigin = nil
        appState?.itemManager.dragMembership.pressLocation = nil
        guard isDraggingMenuBarItem else {
            // A drag a monitoring pause unwound still held Zen's end restore; this release ends it (MB-REV-016b).
            appState?.menuBarManager.finishZenRestoreIfPending()
            return
        }
        isDraggingMenuBarItem = false
        dragOriginBridge.onEnded?()

        guard let appState else {
            return
        }
        // A reveal's room is never made during a drag; its end lets room come back (RebrabSectionController+RevealRoom).
        (appState.menuBarManager.sectionController as? RebrabSectionController)?.dragEnded()
        // The drop's visibility is read before anything below can reveal a section.
        appState.itemManager.noteDragStopped()
        // Zen ended during the drag: what its end reveals comes now that the bar is no longer under the pointer.
        appState.menuBarManager.finishZenRestoreIfPending()
        // Suppresses caching for 1 s and order restoration for 2 s, then
        // recaches to pick up the new positions.
        appState.itemManager.recordExternalMoveOperation()
        Task { [weak appState] in
            try? await Task.sleep(for: .milliseconds(500))
            await appState?.itemManager.cacheItemsRegardless(skipRecentMoveCheck: true)
        }
    }

    #if DEBUG
    /// Tests: the mouse buttons down, instead of the system's.
    @TaskLocal static var pressedButtonsOverride: Int?
    #endif

    /// Monitoring resumed. A pause unwinds a drag (`unwindMenuBarItemDragForSuspension`) but not Zen's end restore it
    /// held, and its release may have come while the monitors were down: with the left button up, the restore runs now.
    func reconcileDragAfterResume() {
        #if DEBUG
        let pressed = Self.pressedButtonsOverride ?? NSEvent.pressedMouseButtons
        #else
        let pressed = NSEvent.pressedMouseButtons
        #endif
        guard Self.heldRestoreMayRun(isDragging: isDraggingMenuBarItem, pressedButtons: pressed) else { return }
        appState?.menuBarManager.finishZenRestoreIfPending()
    }

    /// Whether Zen's held end restore may run: no drag on and the left button up.
    nonisolated static func heldRestoreMayRun(isDragging: Bool, pressedButtons: Int) -> Bool {
        !isDragging && pressedButtons & 1 == 0
    }

    /// Clears any recorded press origin and unwinds an active item drag when event monitors are suspended,
    /// so a mouse-up missed during suspension never leaves a stale press or stuck drag on resume (Sol 6).
    func unwindMenuBarItemDragForSuspension() {
        pressedItemTag = nil
        dragOriginBridge.pressOrigin = nil
        appState?.itemManager.dragMembership.pressLocation = nil
        guard isDraggingMenuBarItem else { return }
        isDraggingMenuBarItem = false
        dragOriginBridge.onEnded?()
        (appState?.menuBarManager.sectionController as? RebrabSectionController)?.dragEnded()
    }

    // MARK: Handle Menu Bar Item Drag Start

    /// Records the press-time location for every left press so drag admission evaluates ONLY the
    /// original press-time point (including Command-after-down), never the live pointer (wringer 04#1.9, Sol 6).
    func notePressForItemDrag(_ event: NSEvent, appState: AppState) {
        guard let location = event.cgEvent?.location else {
            pressedItemTag = nil
            dragOriginBridge.pressOrigin = nil
            appState.itemManager.dragMembership.pressLocation = nil
            return
        }
        let tag = managedItem(appState: appState, at: location)?.tag
        dragOriginBridge.pressOrigin = DragPressOrigin(tag: tag, location: location)
        if event.modifierFlags.contains(.command) {
            pressedItemTag = tag
            // Where it was, so a drag whose item couldn't be named here can be read from there later (a swap's).
            appState.itemManager.dragMembership.pressLocation = location
        } else {
            pressedItemTag = nil
            appState.itemManager.dragMembership.pressLocation = nil
        }
    }

    /// Whether a drag event can start an item move, decided before anything asks the window server.
    ///
    /// Holding command is what makes a drag in the menu bar a move of the item
    /// rather than a drag inside whichever app owns it.
    nonisolated static func dragMayMoveItem(modifiers: NSEvent.ModifierFlags, isDragging: Bool) -> Bool {
        !isDragging && modifiers.contains(.command)
    }

    /// Notices the start of an item drag. Requires a recorded press-time origin; never falls back to the live pointer (Sol 6).
    func handleMenuBarItemDragStart(with event: NSEvent, appState: AppState) {
        guard
            Self.dragMayMoveItem(modifiers: event.modifierFlags, isDragging: isDraggingMenuBarItem),
            let origin = dragOriginBridge.pressOrigin,
            isPointInsideMenuBarItem(origin.location, appState: appState)
        else {
            return
        }

        pressedItemTag = origin.tag
        appState.itemManager.dragMembership.pressLocation = origin.location
        isDraggingMenuBarItem = true
        dragOriginBridge.onStarted?(origin)
        appState.itemManager.repairs.interruptAutomaticWork(by: .userDragStarted)
        // Revoked at once, active or pending, before the drag can use the bar (#132 round 1, item 7).
        (appState.menuBarManager.sectionController as? RebrabSectionController)?.dragStarted()

        // Optionally bring every section out for the duration of the drag, so
        // the user can drop an item into one that is currently put away.
        guard Self.dragRevealsSections(
            enabled: configuration.showAllSectionsOnUserDrag,
            nativeHidingActive: appState.menuBarManager.nativeAppHidingExperiment.isActive,
            draggedTag: pressedItemTag,
            isZenModeActive: appState.menuBarManager.isZenModeActive
        ) else {
            return
        }
        // Reveal through the section itself, inline: redrawing the dividers
        // alone leaves the items put away and the dividers side by side. An
        // open Rebrab Bar panel showing the section closes for the inline reveal.
        let enabled = Set(appState.menuBarManager.sections.filter(\.isEnabled).map(\.name))
        if let name = Self.sectionRevealedForDrag(enabled: enabled) {
            appState.menuBarManager.section(withName: name)?.show(forcingInline: true)
        }
        for section in appState.menuBarManager.sections {
            section.controlItem.state = .showSection
        }
    }

    /// Only hideable items the cache holds open the sections, so indicators and
    /// control items don't. With native hiding a reveal would rebuild the bar under the drag.
    /// During Zen Mode the drag moves the item and opens nothing (MB-REV-016).
    static nonisolated func dragRevealsSections(
        enabled: Bool,
        nativeHidingActive: Bool,
        draggedTag: MenuBarItemTag?,
        isZenModeActive: Bool = false
    ) -> Bool {
        guard enabled, !nativeHidingActive, !isZenModeActive, let draggedTag else { return false }
        return draggedTag.canBeHidden
    }

    /// The deepest section a drag opens, so every section is a drop target.
    static nonisolated func sectionRevealedForDrag(enabled: Set<MenuBarSection.Name>) -> MenuBarSection.Name? {
        [.alwaysHidden, .hidden].first(where: enabled.contains)
    }
}
