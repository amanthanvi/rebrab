//
//  OrganizeRun+UndoStep.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension OrganizeRun {
    /// One undo step for one Organize. Redo, registered while the undo runs so it lands on the redo stack, organizes
    /// again.
    /// - The step has a group of its own outside an undo or redo: Organize registers from a task, where no event closes
    ///   one, and without it nothing tells Layout's Undo button there is a step (seen live, #141 round 1).
    /// - An undo manager doesn't retain targets: each handler holds the token (a freed one crashed the app, live).
    /// - The undo's write runs in a task, since it waits for the lane: a second ⌘Z meanwhile runs the step beneath it,
    ///   which the lane then orders after this one.
    /// - A kept refusal puts the step back only while its redo is still the top of the redo stack: a newer step since
    ///   has cleared it, and the old step never goes back above a newer one. A dropped refusal lets it go.
    static func registerUndo(
        _ written: OrganizeNow.Written,
        token: OrganizeUndoToken,
        undoManager: UndoManager,
        undo: @escaping @MainActor (OrganizeNow.Written) async -> UndoResult,
        redo: @escaping @MainActor () -> Void,
        notify: @escaping @MainActor (String) -> Void
    ) {
        let grouped = !undoManager.isUndoing && !undoManager.isRedoing
        if grouped { undoManager.beginUndoGrouping() }
        defer { if grouped { undoManager.endUndoGrouping() } }
        undoManager.registerUndo(withTarget: token) { [weak undoManager, token] _ in
            guard let undoManager else { return }
            undoManager.registerUndo(withTarget: token) { [token] _ in
                _ = token
                Task { @MainActor in redo() }
            }
            undoManager.setActionName(OrganizeNow.undoActionName)
            Task { @MainActor in
                switch await undo(written) {
                case .done:
                    break
                case let .kept(reason, retry):
                    // Is this step's redo still on top? Read first, then take this step's actions off either way, so its
                    // own stale redo isn't left behind (Opus, #141 round 3). The check is by name: two Organize steps undone
                    // in quick succession share it, a limit recorded in MENUBAR_CONTROL_BOUNDARY.md.
                    let mineOnTop = undoManager.canRedo && undoManager.redoActionName == OrganizeNow.undoActionName
                    undoManager.removeAllActions(withTarget: token)
                    guard mineOnTop else {
                        notify(OrganizeNow.undoSuperseded)
                        postStackChanged(undoManager)
                        return
                    }
                    notify(reason)
                    registerUndo(retry ?? written, token: token, undoManager: undoManager, undo: undo, redo: redo, notify: notify)
                case let .dropped(reason):
                    notify(reason)
                    undoManager.removeAllActions(withTarget: token)
                    postStackChanged(undoManager)
                }
            }
        }
        undoManager.setActionName(OrganizeNow.undoActionName)
    }

    /// Posted after Organize takes its step off the stack: removeAllActions(withTarget:) posts none of the notifications
    /// LayoutUndoState follows, so its Redo button would stay on (Opus, #141 round 3).
    nonisolated static let undoStackChanged = Notification.Name("RebrabOrganizeUndoStackChanged")

    static func postStackChanged(_ undoManager: UndoManager) {
        NotificationCenter.default.post(name: undoStackChanged, object: undoManager)
    }
}
