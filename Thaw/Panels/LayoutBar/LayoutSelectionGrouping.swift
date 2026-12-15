//
//  LayoutSelectionGrouping.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// Grouping for several selected Layout items: a new group, joining a group, or a folder.
/// Like the single-item menu, it groups only items in one section, and only with that section's groups.
/// Under a reveal lock it writes from every item and names, and refuses, for its host (`LayoutGroupEditScreen`).
@MainActor
struct LayoutSelectionGrouping {
    /// Why the selection can't be grouped.
    enum Refusal: Equatable {
        case severalSections
        case tooFewGroupable
    }

    /// The selected items, left to right.
    let items: [MenuBarItem]
    /// Every item in the selection's section, left to right.
    let sectionItems: [MenuBarItem]
    let manager: MenuBarItemGroupManager
    let undoManager: UndoManager?
    /// Takes the other items of a joining app into a folder; nil leaves groups as they are.
    let folders: GroupFolders?
    /// Nil when the selection is in one section.
    let sectionRefusal: Refusal?
    /// The host the grouping is made in: what it names, and the edits it refuses (MB-SEC-056, 02#2).
    let screen: LayoutGroupEditScreen

    init(
        items: [MenuBarItem],
        sectionItems: [MenuBarItem],
        manager: MenuBarItemGroupManager,
        undoManager: UndoManager?,
        folders: GroupFolders? = nil,
        isOneSection: Bool = true,
        screen: LayoutGroupEditScreen
    ) {
        self.items = items
        self.sectionItems = sectionItems
        self.manager = manager
        self.undoManager = undoManager
        self.folders = folders
        self.screen = screen
        sectionRefusal = isOneSection ? nil : .severalSections
    }

    /// The grouping for the selection, or nil when nothing is selected.
    static func make(selection: LayoutSelectionModel, appState: AppState) -> LayoutSelectionGrouping? {
        let ids = selection.orderedItemIDs
        guard !ids.isEmpty else { return nil }
        let sections = selection.sections
        let section = sections.count == 1 ? sections.first : nil
        // Every item, screened or not: an edit writes from them, and the host's screen names and refuses (02#2).
        let sectionItems = section.map { LayoutDisplayedItems.items(in: $0, appState: appState) } ?? []
        let byID = Dictionary(appState.itemManager.managedItems.map { ($0.uniqueIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        return LayoutSelectionGrouping(
            items: ids.compactMap { byID[$0] },
            sectionItems: sectionItems,
            manager: appState.itemGroupManager,
            undoManager: appState.layoutUndo,
            folders: appState.groupFolders,
            isOneSection: section != nil,
            screen: LayoutGroupEditScreen(appState: appState, presentationID: selection.presentationID)
        )
    }

    private var groupable: [MenuBarItem] {
        items.filter { MenuBarItemGrouping.isGroupable($0.tag) }
    }

    private var groups: [ResolvedGroup] {
        manager.resolvedGroups(for: sectionItems)
    }

    private func members(of group: ResolvedGroup) -> [MenuBarItem] {
        group.memberIndices.compactMap { sectionItems.indices.contains($0) ? sectionItems[$0] : nil }
    }

    /// Why a new group can't be made, or nil when it can.
    var refusal: Refusal? {
        if let sectionRefusal {
            return sectionRefusal
        }
        return groupable.count < 2 ? .tooFewGroupable : nil
    }

    /// The group the selection is exactly, when it is one.
    var selectedGroup: ResolvedGroup? {
        let selected = Set(groupable.map(\.uniqueIdentifier))
        return groups.first { Set(members(of: $0).map(\.uniqueIdentifier)) == selected }
    }

    /// Whether Group Selected would make a group the selection isn't already.
    var canGroup: Bool {
        refusal == nil && selectedGroup == nil
    }

    /// The section's groups the selection could join: any not already holding every selected item.
    var joinableGroups: [ResolvedGroup] {
        guard sectionRefusal == nil, !groupable.isEmpty else { return [] }
        let selected = Set(groupable.map(\.uniqueIdentifier))
        return groups.filter { !selected.isSubset(of: Set(members(of: $0).map(\.uniqueIdentifier))) }
    }

    /// The name shown for group in the grouping's host.
    func name(of group: ResolvedGroup) -> String {
        manager.displayName(for: group, in: sectionItems, isScreened: screen.isScreened)
    }

    /// Makes one group of the selection, taking its items out of the groups they were in. A folder left with too few
    /// members puts them back first (#300), which can wait for Touch ID.
    /// - Parameter completion: the group made, or nil, once the edit has landed or was dropped.
    /// - Returns: the group made at once, or nil, as when it waits for Touch ID.
    @discardableResult
    func group(completion: (@MainActor (MenuBarItemGroup?) -> Void)? = nil) -> MenuBarItemGroup? {
        guard canGroup, screen.admits(groupable) else {
            completion?(nil)
            return nil
        }
        let groupable = groupable
        var created: MenuBarItemGroup?
        var result: MenuBarItemGroup?
        LayoutEditUndo.editGroups(
            String(localized: "Group \(groupable.count) Items", comment: "Undo menu action name for grouping several selected Layout items"),
            manager: manager,
            undoManager: undoManager,
            edit: { created = $0.createGroup(name: nil, items: groupable) },
            completion: { landed in
                result = landed ? created : nil
                completion?(result)
            }
        )
        return result
    }

    /// Whether adding to group can go ahead now, for a menu entry that would otherwise only be refused (2.3).
    func mayAdd(to group: ResolvedGroup) -> Bool {
        screen.mayEdit(groupable + members(of: group))
    }

    /// Whether Group Selected would make a group now, admitted as `group()` admits it (2.3, #502).
    var mayGroup: Bool {
        canGroup && screen.mayEdit(groupable)
    }

    /// Whether Make Folder would change anything now: not a folder already, and admitted as `makeFolder` admits it.
    func mayMakeFolder(_ folders: GroupFolders) -> Bool {
        refusal == nil && !isFolder(folders) && screen.mayEdit(groupable + (selectedGroup.map(members(of:)) ?? []))
    }

    /// Adds the selection to group. An automatic cluster becomes a stored group first, as in the single-item menu. A
    /// folder joined takes the joining items' apps whole and moves them to its section, as one transaction asked for
    /// once, before anything is written (GroupFolders+Transaction, wringer 02#10).
    func add(to group: ResolvedGroup, completion: (@MainActor (Bool) -> Void)? = nil) {
        guard joinableGroups.contains(where: { $0.origin == group.origin }), screen.admits(groupable + members(of: group)) else {
            completion?(false)
            return
        }
        let name = name(of: group)
        // Read at each registration, its undo's and redo's included (LayoutEditUndo.StepName).
        let actionName: LayoutEditUndo.StepName = { [folders] in
            LayoutEditUndo.shownName(name, appState: folders?.appState).map { String(localized: "Add to \($0)") } ?? String(localized: "Add to Group")
        }
        let joining = groupable
        let edit: GroupEdit
        switch group.origin {
        case let .user(id):
            if let folders, folders.isFolder(.user(id)) {
                folders.join(joining, into: id, manager: manager, actionName: actionName(), undoManager: undoManager) { completion?($0) }
                return
            }
            edit = { manager in
                for item in joining {
                    manager.add(item, to: id)
                }
            }
        case .automatic:
            let existing = members(of: group)
            let ids = Set(existing.map(\.uniqueIdentifier))
            // No name is stored, as `materialize` stores none: it's derived where shown, screened for each host (N1).
            edit = { _ = $0.createGroup(name: nil, items: existing + joining.filter { !ids.contains($0.uniqueIdentifier) }) }
        }
        // A new membership: a note a folder kept from an earlier one goes (#364).
        LayoutEditUndo.editGroups(actionName(), manager: manager, undoManager: undoManager, joining: folders != nil, edit: edit, completion: { landed in
            completion?(landed)
        })
    }

    /// Shows the selection as a folder, grouping it first when it isn't one group already. One undo step: the group's
    /// registration and the folder's land in one undo group, also when the grouping waits for Touch ID. A Folder on that
    /// waits for Touch ID registers after it, so for a selection that wasn't a group the grouping is a step before it.
    func makeFolder(folders: GroupFolders) {
        guard refusal == nil, screen.admits(groupable + (selectedGroup.map(members(of:)) ?? [])) else { return }
        let actionName = String(localized: "Make Folder", comment: "Undo menu action name for showing selected Layout items as a folder")
        if let existing = selectedGroup {
            // setFolder registers its step itself, with this name, once the folder is on (#348), and none for a group that
            // already is one (#346).
            LayoutEditUndo.setFolder(true, for: existing.origin, members: members(of: existing), name: name(of: existing), manager: manager, folders: folders, undoManager: undoManager, actionName: actionName)
            return
        }
        let members = groupable
        // editGroups calls this inside the undo group it registers the grouping in, so a folder that is on at once joins
        // that step. One that waits for Touch ID registers its own, after the grant.
        group { [manager, undoManager] created in
            guard let created else { return }
            LayoutEditUndo.setFolder(true, for: .user(created.id), members: members, name: folders.folderName(for: created), manager: manager, folders: folders, undoManager: undoManager, actionName: actionName)
        }
    }

    /// Whether the selection's group already shows as a folder.
    func isFolder(_ folders: GroupFolders) -> Bool {
        selectedGroup.map { folders.isFolder($0.origin) } ?? false
    }

    /// What the menus and editor say when the selection can't be grouped.
    static func explanation(for refusal: Refusal) -> String {
        switch refusal {
        case .severalSections:
            String(localized: "Select items in one section to group them", comment: "Shown when the Layout selection spans sections")
        case .tooFewGroupable:
            String(localized: "Select two items that can be grouped", comment: "Shown when fewer than two selected Layout items can be grouped")
        }
    }
}
