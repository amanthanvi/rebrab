//
//  LayoutBarItemMenu.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import ThawUI

/// Actions live here, properties in LayoutBarItemInspector; alert-reveal state is shared for direct right-click access.
/// Item views use mouse input for dragging, so groups use right-click; the settings list provides keyboard access.
@MainActor
enum LayoutBarItemMenu {
    enum Subject {
        case item(MenuBarItem)
        case group(ResolvedGroup)
    }

    /// Builds the menu, or returns nil when there is nothing to offer.
    static func menu(
        subject: Subject,
        section: MenuBarSection.Name,
        orderedItems: [MenuBarItem],
        appState: AppState,
        presentationID: UUID? = nil,
        onRename: (@MainActor () -> Void)? = nil
    ) -> NSMenu? {
        let manager = appState.itemGroupManager
        let groups = manager.resolvedGroups(for: orderedItems)
        let menu = NSMenu()
        // orderedItems are every item of the section, screened or not; the host's screen names and refuses (02#2).
        let screen = LayoutGroupEditScreen(appState: appState, presentationID: presentationID)

        // A spacer's own edits come first: they're what its tile is for (GRP-010).
        if case let .item(item) = subject, let spacer = appState.spacerManager.spacerID(for: item) {
            addSpacerEntries(to: menu, spacer: spacer, appState: appState, presentationID: presentationID)
        }

        // Keep item actions first across surfaces for consistent discovery.
        if case let .item(item) = subject, !item.isControlItem {
            addItemEntries(to: menu, item: item, appState: appState, presentationID: presentationID, onRename: onRename)
            menu.addItem(.separator())
        }

        switch subject {
        case let .item(item):
            addGroupingEntries(to: menu, item: item, groups: groups, orderedItems: orderedItems, section: section, appState: appState, screen: screen)
        case let .group(group):
            addGroupEntries(to: menu, group: group, orderedItems: orderedItems, manager: manager, folders: appState.groupFolders, undoManager: appState.layoutUndo, screen: screen)
        }

        if case let .item(item) = subject {
            addAlertRevealEntry(to: menu, item: item)
        }

        return menu.items.isEmpty ? nil : menu
    }

    /// Only the item's group entries, for the Layout window's editor in host presentationID.
    static func groupMenu(for item: MenuBarItem, section: MenuBarSection.Name, orderedItems: [MenuBarItem], appState: AppState, presentationID: UUID?) -> NSMenu? {
        let menu = NSMenu()
        let groups = appState.itemGroupManager.resolvedGroups(for: orderedItems)
        let screen = LayoutGroupEditScreen(appState: appState, presentationID: presentationID)
        addGroupingEntries(to: menu, item: item, groups: groups, orderedItems: orderedItems, section: section, appState: appState, screen: screen)
        return menu.items.isEmpty ? nil : menu
    }

    /// The group the item is in, if any.
    static func group(of item: MenuBarItem, in groups: [ResolvedGroup], orderedItems: [MenuBarItem]) -> ResolvedGroup? {
        groups.first { group in
            group.memberIndices.contains { index in
                orderedItems.indices.contains(index) && orderedItems[index].tag == item.tag
            }
        }
    }

    private static func addGroupingEntries(
        to menu: NSMenu,
        item: MenuBarItem,
        groups: [ResolvedGroup],
        orderedItems: [MenuBarItem],
        section: MenuBarSection.Name,
        appState: AppState,
        screen: LayoutGroupEditScreen
    ) {
        let manager = appState.itemGroupManager
        if let group = group(of: item, in: groups, orderedItems: orderedItems) {
            addMemberEntries(to: menu, item: item, group: group, orderedItems: orderedItems, manager: manager, folders: appState.groupFolders, undoManager: appState.layoutUndo, screen: screen)
        } else {
            addNonMemberEntries(to: menu, item: item, groups: groups, orderedItems: orderedItems, section: section, manager: manager, folders: appState.groupFolders, undoManager: appState.layoutUndo, screen: screen)
        }
    }

    /// Per-item temporary reveal is available on the same backend as this menu.
    private static func addAlertRevealEntry(to menu: NSMenu, item: MenuBarItem) {
        if !menu.items.isEmpty {
            menu.addItem(.separator())
        }
        let identifier = item.tag.tagIdentifier
        let isEnabled = MenuBarItemAlertReveals.contains(identifier)
        let entry = ClosureMenuItem(title: String(localized: "Show When Its Icon Changes")) {
            MenuBarItemAlertReveals.setEnabled(!isEnabled, for: identifier)
        }
        entry.state = isEnabled ? .on : .off
        menu.addItem(entry)
    }

    private static func addItemEntries(
        to menu: NSMenu,
        item: MenuBarItem,
        appState: AppState,
        presentationID: UUID?,
        onRename: (@MainActor () -> Void)?
    ) {
        if let onRename {
            menu.addItem(ClosureMenuItem(title: String(localized: "Rename…"), handler: onRename))
        }
        if let override = appState.itemManager.appWideOverride(for: item, appState: appState) {
            addSplitAppEntries(to: menu, item: item, override: override, appState: appState)
        }
        menu.addItem(moveEntry(for: item, appState: appState))
        menu.addItem(
            ClosureMenuItem(title: String(localized: "Choose Icon…")) {
                ItemIconPicker.present(for: item, appState: appState, presentationID: presentationID)
            }
        )
        menu.addItem(
            ClosureMenuItem(title: String(localized: "Set Shortcut…")) {
                SettingsSearchNavigation.selectSidebarPane(.hotkeys, navigationState: appState.navigationState)
                appState.prepareSettingsPresentation()
                appState.activate(withPolicy: appState.userWindowActivationPolicy)
                appState.openWindow(.settings)
            }
        )
    }

    /// Explain where app-wide hiding puts the item and offer to move all siblings together.
    private static func addSplitAppEntries(
        to menu: NSMenu,
        item: MenuBarItem,
        override: AppWideOverride,
        appState: AppState
    ) {
        let appName = item.sourceApplication?.localizedName ?? item.displayName
        menu.addItem(ClosureMenuItem(title: override.menuNote(appName: appName), isEnabled: false) {
            // A note, not a command: the item is disabled and never runs this.
        })
        let members = appState.itemManager.appItems(for: item)
        for destination in [MenuBarSection.Name.visible, override.concealedSection] {
            let title = String(
                localized: "Move All \(appName) Items to \(destination.localizedName)"
            )
            menu.addItem(
                ClosureMenuItem(title: title) {
                    guard !LayoutHeldRefusal.refuses(appState) else { return }
                    MenuBarSearchItemActions.move(members, to: destination, appState: appState, recordsUndo: true)
                }
            )
        }
        menu.addItem(.separator())
    }

    static func moveEntry(for item: MenuBarItem, appState: AppState) -> NSMenuItem {
        let current = appState.menuBarManager.sectionController.section(for: item)
        let submenu = NSMenu()

        for (index, name) in MenuBarSearchItemActions.moveDestinations(appState: appState).enumerated() {
            guard let name else { continue }
            let entry = ClosureMenuItem(title: name.localizedName) {
                guard !LayoutHeldRefusal.refuses(appState) else { return }
                MenuBarSearchItemActions.move(item, to: name, appState: appState, recordsUndo: true)
            }
            entry.state = name == current ? .on : .off
            entry.keyEquivalent = String(index + 1)
            entry.keyEquivalentModifierMask = .command
            submenu.addItem(entry)
        }

        let entry = NSMenuItem(title: String(localized: "Move to"), action: nil, keyEquivalent: "")
        entry.submenu = submenu
        return entry
    }

    // MARK: Non-member

    private static func addNonMemberEntries(
        to menu: NSMenu,
        item: MenuBarItem,
        groups: [ResolvedGroup],
        orderedItems: [MenuBarItem],
        section _: MenuBarSection.Name,
        manager: MenuBarItemGroupManager,
        folders: GroupFolders,
        undoManager: UndoManager,
        screen: LayoutGroupEditScreen
    ) {
        guard MenuBarItemGrouping.isGroupable(item.tag) else {
            menu.addItem(
                ClosureMenuItem(
                    title: String(localized: "“\(item.displayName)” can’t be grouped"),
                    isEnabled: false
                ) { /* This disabled item only explains why grouping isn't offered. */ }
            )
            return
        }

        // Groups require two members, so creation must offer another loose item.
        let groupedTags = Set(groups.flatMap { group in
            group.memberIndices.filter { orderedItems.indices.contains($0) }.map { orderedItems[$0].tag }
        })
        let partners = orderedItems.filter { candidate in
            candidate.tag != item.tag
                && MenuBarItemGrouping.isGroupable(candidate.tag)
                && !groupedTags.contains(candidate.tag)
                // An item behind a reveal lock isn't offered by name (MB-SEC-056).
                && !screen.isScreened(candidate.uniqueIdentifier)
        }
        if !partners.isEmpty {
            let submenu = NSMenu()
            for partner in partners {
                submenu.addItem(
                    ClosureMenuItem(title: partner.displayName, isEnabled: screen.mayEdit([item, partner])) {
                        guard screen.admits([item, partner]) else { return }
                        LayoutEditUndo.editGroups(String(localized: "Group Items"), manager: manager, undoManager: undoManager) { _ = $0.createGroup(name: nil, items: [item, partner]) }
                    }
                )
            }
            let entry = NSMenuItem(title: String(localized: "Group With"), action: nil, keyEquivalent: "")
            entry.submenu = submenu
            menu.addItem(entry)
        }

        if !groups.isEmpty {
            // The selection's add, so a folder takes the item's app whole here too.
            let grouping = LayoutSelectionGrouping(items: [item], sectionItems: orderedItems, manager: manager, undoManager: undoManager, folders: folders, screen: screen)
            let submenu = NSMenu()
            for group in groups {
                submenu.addItem(ClosureMenuItem(title: grouping.name(of: group), isEnabled: grouping.mayAdd(to: group)) { grouping.add(to: group) })
            }
            let entry = NSMenuItem(title: String(localized: "Add to Group"), action: nil, keyEquivalent: "")
            entry.submenu = submenu
            menu.addItem(entry)
        }
    }
}

// MARK: Member

extension LayoutBarItemMenu {
    private static func addMemberEntries(
        to menu: NSMenu,
        item: MenuBarItem,
        group: ResolvedGroup,
        orderedItems: [MenuBarItem],
        manager: MenuBarItemGroupManager,
        folders: GroupFolders,
        undoManager: UndoManager,
        screen: LayoutGroupEditScreen
    ) {
        addGroupEntries(to: menu, group: group, orderedItems: orderedItems, manager: manager, folders: folders, undoManager: undoManager, screen: screen)
        menu.addItem(.separator())
        let members = groupMembers(of: group, in: orderedItems)
        menu.addItem(
            ClosureMenuItem(title: String(localized: "Remove “\(item.displayName)” from Group"), isEnabled: screen.mayEdit(members)) {
                guard screen.admits(members) else { return }
                LayoutEditUndo.editGroups(String(localized: "Remove from Group"), manager: manager, undoManager: undoManager, taking: [item.uniqueIdentifier]) {
                    $0.removeMember(item)
                }
            }
        )
    }

    private static func addGroupEntries(
        to menu: NSMenu,
        group: ResolvedGroup,
        orderedItems: [MenuBarItem],
        manager: MenuBarItemGroupManager,
        folders: GroupFolders,
        undoManager: UndoManager,
        screen: LayoutGroupEditScreen
    ) {
        let name = manager.displayName(for: group, in: orderedItems, isScreened: screen.isScreened)
        let members = groupMembers(of: group, in: orderedItems)
        // An entry that can only be refused is disabled as the menu is built; choosing one still asks admits (2.3).
        let editable = screen.mayEdit(members)

        let isFolder = folders.isFolder(group.origin)
        let folderEntry = ClosureMenuItem(
            title: isFolder
                ? String(localized: "Stop Showing “\(name)” as a Folder")
                : String(localized: "Show “\(name)” as a Folder"),
            isEnabled: editable
        ) {
            guard screen.admits(members) else { return }
            LayoutEditUndo.setFolder(!isFolder, for: group.origin, members: members, name: name, manager: manager, folders: folders, undoManager: undoManager)
        }
        // The tooltip alone never reaches Accessibility: an item's AXHelp reads empty with only a `toolTip` (#317).
        folderEntry.toolTip = GroupFolders.folderOffHelp
        folderEntry.setAccessibilityHelp(GroupFolders.folderOffHelp)
        menu.addItem(folderEntry)
        let ungroupEntry = ClosureMenuItem(title: String(localized: "Ungroup “\(name)”"), isEnabled: editable) {
            guard screen.admits(members) else { return }
            UngroupUndo.ungroup(group.origin, name: name, manager: manager, undoManager: undoManager)
        }
        if isFolder {
            // Ungrouping a folder turns it off first (#300). The tooltip alone never reaches Accessibility (#317).
            ungroupEntry.toolTip = GroupFolders.folderOffHelp
            ungroupEntry.setAccessibilityHelp(GroupFolders.folderOffHelp)
        }
        menu.addItem(ungroupEntry)
    }

    private static func groupMembers(of group: ResolvedGroup, in orderedItems: [MenuBarItem]) -> [MenuBarItem] {
        group.memberIndices.compactMap { orderedItems.indices.contains($0) ? orderedItems[$0] : nil }
    }
}
