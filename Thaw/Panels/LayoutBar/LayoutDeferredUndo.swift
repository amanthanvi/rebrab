//
//  LayoutDeferredUndo.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// Layout's undo registrations that land after an `await`, a grant or a task, outside the event that asked for the edit.
///
/// `AppState.layoutUndo` groups by event, so a registration outside one opens a group of its own and nothing throws
/// there. An undo manager that doesn't group by event refuses a registration outside a group, which hung the tests that
/// use one (#320). Each runs inside `LayoutEditUndo.grouped`, with its action name, so it lands in a group of its own
/// when none is open, and is left alone when one is: the same steps and names the app had.
///
/// Registrations made synchronously in the event that asked, and ones made while an undo or redo runs, stay as they
/// are: they share the event's group and must not leave it.
@MainActor
enum LayoutDeferredUndo {
    /// A single item's section move, after the menu's move landed (MenuBarSearchItemActions.recordMoveUndo).
    static func sectionMove(of item: MenuBarItem, from source: MenuBarSection.Name, to target: MenuBarSection.Name, appState: AppState) {
        LayoutEditUndo.grouped(appState.layoutUndo, registering: source != target) {
            LayoutSectionMoveUndo.registerUndo(of: item, from: source, to: target, appState: appState, undoManager: appState.layoutUndo)
        }
    }

    /// A group's section move, once it landed.
    static func groupMove(of members: [MenuBarItem], from source: MenuBarSection.Name, to target: MenuBarSection.Name, appState: AppState, marker: LayoutNewItemsMarker? = nil) {
        LayoutEditUndo.grouped(appState.layoutUndo, registering: source != target && !members.isEmpty) {
            LayoutSectionMoveUndo.registerGroupUndo(of: members, from: source, to: target, appState: appState, marker: marker)
        }
    }

    /// Several ungrouped items' move into one section, once it landed.
    static func moves(back restoring: [MenuBarSection.Name: [MenuBarItemTag]], forward: [MenuBarSection.Name: [MenuBarItemTag]], appState: AppState) {
        LayoutEditUndo.grouped(appState.layoutUndo, registering: LayoutSectionMoveUndo.plan(back: restoring, forward: forward) != nil) {
            LayoutSectionMoveUndo.registerMoves(back: restoring, forward: forward, appState: appState)
        }
    }

    /// A multi-selection move, once it landed.
    static func batchMove(forward: LayoutBatchMove, restoring: [LayoutBatchMove], appState: AppState) {
        LayoutEditUndo.grouped(appState.layoutUndo, registering: !restoring.isEmpty) {
            LayoutBatchMoveUndo.register(forward: forward, restoring: restoring, appState: appState)
        }
    }

    /// A same-section reorder, once the move was verified.
    static func reorder(_ order: [MenuBarItem]?, previous: [MenuBarItem]?, of item: MenuBarItem, section: MenuBarSection.Name, appState: AppState, marker: LayoutNewItemsMarker? = nil) {
        LayoutEditUndo.grouped(appState.layoutUndo, registering: order != nil && previous != nil) {
            LayoutReorderUndo.register(order, previous: previous, of: item, section: section, appState: appState, marker: marker)
        }
    }

    /// A reordered group, once its members were placed one after another.
    static func groupReorder(_ reordered: [MenuBarItem], dragStart: [MenuBarItem]?, members: [MenuBarItem]?, section: MenuBarSection.Name, appState: AppState, marker: LayoutNewItemsMarker? = nil) {
        LayoutEditUndo.grouped(appState.layoutUndo, registering: !reordered.isEmpty && LayoutReorderUndo.orderBeforeDrag(dragStart, matching: reordered) != nil) {
            LayoutReorderUndo.registerGroupReorder(reordered, dragStart: dragStart, members: members, section: section, appState: appState, marker: marker)
        }
    }
}
