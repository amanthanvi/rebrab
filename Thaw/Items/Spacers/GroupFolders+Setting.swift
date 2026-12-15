//
//  GroupFolders+Setting.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// Folder on and off, and items joining a folder: the group edits they make go through the folders' restore when they
/// would drop another folder's group (GroupFolders+Dissolve, #300).
@MainActor
extension GroupFolders {
    /// Turns a group into a folder, moving its items to Hidden, or back into a plain group, putting each item back in
    /// the section it was in before (GroupFolders+PriorSections). A new folder also takes the other items of its
    /// members' apps. Refused while a swap is on or under way.
    ///
    /// The members are the group's own, found live by canonical identifier, together with any live item given.
    /// - Parameter completion: called with what it returns, the folder's own group, and the other folders its edit
    ///   dissolved, once the folder setting has changed: at once, or, when putting items back needs a locked section
    ///   opened, once that's granted. Never called for a refusal, a cancel, or a group it can't resolve. A folder is
    ///   always a user group: an automatic group's Folder on makes it one first (`userGroupID`), so its id isn't the
    ///   origin's (#301). Folder off dissolves only its own folder and changes no group, so it passes none (#360).
    /// - Returns: for Folder on, the live members and their apps' items, which it moves to Hidden; for Folder off, the
    ///   live members. Empty when refused or unresolved, and for a Folder on that waits for its authorization.
    /// - Parameter declined: called instead of completion, once, when the setting won't change: a refusal, a cancel, or a
    ///   group it can't resolve (#353).
    @discardableResult
    func setFolder(
        _ isFolder: Bool,
        for origin: MenuBarItemGroupOrigin,
        members: [MenuBarItem],
        completion: (([MenuBarItem], UUID, [DissolvedFolder]) -> Void)? = nil,
        declined: (() -> Void)? = nil
    ) -> [MenuBarItem] {
        guard canWrite, let appState, !refusesDuringSwap(appState) else {
            declined?()
            return []
        }
        let groupManager = appState.itemGroupManager
        guard isFolder else {
            guard let id = groupManager.userGroupID(for: origin, members: members),
                  let group = groupManager.groupSet.group(id: id)
            else {
                declined?()
                return []
            }
            return turnOff(id, group: group, given: members, completion: completion.map { done in { done($0, id, []) } }, declined: declined)
        }
        // Folder on is one transaction: refused before its first write, or done whole (GroupFolders+Transaction).
        return turnOn(origin, members: members, completion: completion, declined: declined)
    }

    /// Folder on's group edit on manager: the group origin names, made a user group if it's automatic, with every item
    /// of its members' apps in it, since macOS hides an app as a whole and an app left partly outside the folder would
    /// show in two places. Returns the group and the live items Folder on moves to Hidden.
    /// managed is the live items the edit runs over: Folder on fixes them when it plans (GroupFolders+Transaction), so the
    /// edit it runs once granted is the one it planned.
    func folderOnJoining(
        _ origin: MenuBarItemGroupOrigin,
        members: [MenuBarItem],
        among managed: [MenuBarItem],
        manager: MenuBarItemGroupManager
    ) -> (id: UUID, moving: [MenuBarItem])? {
        guard let id = manager.userGroupID(for: origin, members: AppSiblingSections.withAppSiblings(members, among: managed)),
              let group = manager.groupSet.group(id: id)
        else { return nil }
        let live = Dictionary(managed.map { ($0.canonicalIdentifier, $0) }) { first, _ in first }
        let moving = AppSiblingSections.withAppSiblings(liveMembers(of: group, adding: members, live: live), among: managed)
        addMissing(moving, to: id, groupManager: manager)
        return (id, moving)
    }

    /// The joined items with, when group id is a folder, the other items of their apps, which it takes in too.
    func siblingsJoining(_ joined: [MenuBarItem], into id: UUID) -> [MenuBarItem] {
        guard let appState, isFolder(.user(id)) else { return joined }
        return AppSiblingSections.withAppSiblings(joined, among: appState.itemManager.managedItems)
    }

    /// Adds the items group id lacks to it, on manager: a member added again would move to the group's end.
    func addMissing(_ items: [MenuBarItem], to id: UUID, groupManager: MenuBarItemGroupManager) {
        guard let group = groupManager.groupSet.groups.first(where: { $0.id == id }) else { return }
        for item in items where !group.contains(item.uniqueIdentifier) {
            groupManager.add(item, to: id)
        }
    }
}
