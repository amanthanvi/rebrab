//
//  GroupFolders+LayoutHold.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// #474: while the saved section layout is held, no folder edit that moves members or carries their notes runs: Folder
/// on and off, Add to, an ungroup or edit that ends a folder, and an undo's reinstate. Each refuses before its prompt,
/// its group edit or any notes or folder write, and Layout says why, naming nothing. A style or a name still changes.
extension GroupFolders {
    /// Whether the saved layout is held, having said so in Layout when it is.
    func refusesWhileLayoutHeld() -> Bool {
        guard let appState, appState.menuBarManager.layoutHold != nil else { return false }
        diagLog.notice("A folder edit was refused: the saved layout can't be read")
        appState.layoutFeedback.post(HeldLayoutText.folderRefusal)
        return true
    }

    /// Whether edit changes the members of a folder, so its notes would be carried (`carry`).
    func changesFolderMembers(_ edit: GroupEdit, on manager: MenuBarItemGroupManager) -> Bool {
        let scratch = MenuBarItemGroupManager(scratch: manager.groupSet)
        edit(scratch)
        return manager.groupSet.groups.contains { group in
            isFolder(.user(group.id)) && scratch.groupSet.group(id: group.id)?.memberIdentifiers != group.memberIdentifiers
        }
    }
}
