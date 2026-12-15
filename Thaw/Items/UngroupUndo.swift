//
//  UngroupUndo.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// Ungroup with an undo that brings the group back, with its name and, if it was one, its folder.
///
/// Ungrouping a folder puts its members back where they were first, under one authorization (GroupFolders.dissolving,
/// #300), so it can land later, or not at all; the undo is registered once it lands. The undo is the exact inverse
/// (GroupFolders.reinstate): the group comes back, each member the ungroup moved and that's still where it went goes back
/// to Hidden, and the folder comes back with its notes and its icon.
@MainActor
enum UngroupUndo {
    /// `pending` is the inverse of an undo or redo that is running this: registered at its start, as the redo or the
    /// undo, and filled in once this lands, which can be after Touch ID (#353). name titles each step registered while no
    /// reveal lock is on (LayoutEditUndo.shownName), read at each registration.
    static func ungroup(
        _ origin: MenuBarItemGroupOrigin,
        name: String?,
        manager: MenuBarItemGroupManager,
        undoManager: UndoManager?,
        inverseOf pending: DeferredInverse? = nil
    ) {
        let previous = manager.snapshot()
        manager.routing({ $0.ungroup(origin) }, completion: { outcome in
            guard case let .done(dissolved) = outcome, let undoManager, manager.groupSet != previous else {
                pending?.discard()
                return
            }
            if let pending {
                pending.fill { [weak undoManager] in
                    undoUngroup(origin, name: name, previous: previous, dissolved: dissolved, manager: manager, undoManager: undoManager)
                }
                return
            }
            LayoutEditUndo.grouped(undoManager) {
                register(origin, name: name, previous: previous, dissolved: dissolved, manager: manager, undoManager: undoManager)
            }
        })
    }

    private static func register(
        _ origin: MenuBarItemGroupOrigin,
        name: String?,
        previous: MenuBarItemGroupSet,
        dissolved: [GroupFolders.DissolvedFolder],
        manager: MenuBarItemGroupManager,
        undoManager: UndoManager
    ) {
        undoManager.registerUndo(withTarget: manager) { [weak undoManager] manager in
            undoUngroup(origin, name: name, previous: previous, dissolved: dissolved, manager: manager, undoManager: undoManager)
        }
        undoManager.setActionName(shownActionName(name, manager: manager))
    }

    /// The undo: the redo is registered at once, while the manager is undoing, and filled in once the put-back has landed.
    private static func undoUngroup(
        _ origin: MenuBarItemGroupOrigin,
        name: String?,
        previous: MenuBarItemGroupSet,
        dissolved: [GroupFolders.DissolvedFolder],
        manager: MenuBarItemGroupManager,
        undoManager: UndoManager?
    ) {
        let redo = undoManager.map { DeferredInverse($0, actionName: shownActionName(name, manager: manager)) }
        manager.putBack(previous, reinstating: dissolved) { [weak undoManager] outcome in
            guard case .done = outcome else {
                redo?.discard()
                return
            }
            redo?.fill { [weak undoManager] in
                // The redo ungroups again, and its own undo is registered the same way.
                let undo = undoManager.map { DeferredInverse($0, actionName: shownActionName(name, manager: manager)) }
                ungroup(origin, name: name, manager: manager, undoManager: undoManager, inverseOf: undo)
            }
        }
    }

    /// actionName for a step registered now: no name while a reveal lock is on.
    private static func shownActionName(_ name: String?, manager: MenuBarItemGroupManager) -> String {
        actionName(name.flatMap { LayoutEditUndo.shownName($0, appState: manager.folders?.appState) })
    }

    /// "Ungroup <name>", or "Ungroup" with no name (LayoutEditUndo.shownName).
    nonisolated static func actionName(_ name: String?) -> String {
        guard let name else { return String(localized: "Ungroup") }
        return String(localized: "Ungroup \(name)", comment: "Undo menu action name for ungrouping a menu bar item group")
    }
}
