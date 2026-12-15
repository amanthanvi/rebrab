//
//  LayoutSelectionActions.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Algorithms
import AppKit
import MenuBarModel
import ThawUI

/// What can be done with several selected Layout items, from the bars or the Layout window's list:
/// one path for the moves, their refusals and their undo.
@MainActor
struct LayoutSelectionActions {
    let selection: LayoutSelectionModel
    let appState: AppState

    /// The sections the whole selection can move to.
    func moveTargets() -> [MenuBarSectionName] {
        selection.moveTargets(in: LayoutBatchMoveExecutor.snapshot(appState: appState))
    }

    /// The menu for several selected items: a count, then a move per section that takes them all.
    func menu() -> NSMenu? {
        guard selection.count > 1 else { return nil }
        let count = selection.count
        let menu = NSMenu()
        let header = NSMenuItem(
            title: String(localized: "\(count) Items Selected", comment: "Header of the menu for several selected Layout items"),
            action: nil,
            keyEquivalent: ""
        )
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        for target in moveTargets() {
            let title = String(
                localized: "Move \(count) Items to \(target.localizedName)",
                comment: "Menu entry that moves every selected Layout item to a section"
            )
            menu.addItem(ClosureMenuItem(title: title) { move(to: target, placement: .end) })
        }
        if let grouping = LayoutSelectionGrouping.make(selection: selection, appState: appState) {
            menu.addItem(.separator())
            addGroupingEntries(to: menu, grouping: grouping)
        }
        menu.addItem(.separator())
        menu.addItem(alertRevealEntry())
        return menu
    }

    /// Group Selected, Add to Group and Make Folder, or one line saying why grouping isn't offered.
    func addGroupingEntries(to menu: NSMenu, grouping: LayoutSelectionGrouping) {
        if let refusal = grouping.refusal {
            menu.addItem(ClosureMenuItem(title: LayoutSelectionGrouping.explanation(for: refusal), isEnabled: false) {
                // A note, not a command: the item is disabled and never runs this.
            })
            return
        }
        // Each entry's state is given as it's made: ClosureMenuItem answers AppKit's validation with it (#502).
        menu.addItem(ClosureMenuItem(
            title: String(localized: "Group \(grouping.items.count) Items", comment: "Menu entry that makes one group of the selected Layout items"),
            isEnabled: grouping.mayGroup
        ) { grouping.group() })

        let joinable = grouping.joinableGroups
        if !joinable.isEmpty {
            let submenu = NSMenu()
            for group in joinable {
                submenu.addItem(ClosureMenuItem(title: grouping.name(of: group), isEnabled: grouping.mayAdd(to: group)) { grouping.add(to: group) })
            }
            let entry = NSMenuItem(title: String(localized: "Add to Group"), action: nil, keyEquivalent: "")
            entry.submenu = submenu
            menu.addItem(entry)
        }

        let folders = appState.groupFolders
        let folderEntry = ClosureMenuItem(
            title: String(localized: "Make Folder", comment: "Menu entry that shows the selected Layout items as a folder"),
            isEnabled: grouping.mayMakeFolder(folders)
        ) { grouping.makeFolder(folders: folders) }
        folderEntry.state = grouping.isFolder(folders) ? .on : .off
        menu.addItem(folderEntry)
    }

    /// The single-item menu's Show When Its Icon Changes, for every selected item at once.
    private func alertRevealEntry() -> NSMenuItem {
        let identifiers = LayoutSelectionActions.alertRevealIdentifiers(selection.orderedItemIDs, items: appState.itemManager.managedItems)
        let isEnabled = !identifiers.isEmpty && identifiers.allSatisfy(MenuBarItemAlertReveals.contains)
        let entry = ClosureMenuItem(
            title: String(localized: "Show When Their Icons Change", comment: "Menu entry that reveals every selected Layout item when its icon changes"),
            isEnabled: !identifiers.isEmpty
        ) {
            for identifier in identifiers {
                MenuBarItemAlertReveals.setEnabled(!isEnabled, for: identifier)
            }
        }
        entry.state = isEnabled ? .on : .off
        return entry
    }

    /// The alert-reveal identifiers of the selected items, skipping Thaw's own.
    static func alertRevealIdentifiers(_ itemIDs: [String], items: [MenuBarItem]) -> [String] {
        let selected = Set(itemIDs)
        return Array(
            items.filter { selected.contains($0.uniqueIdentifier) && !$0.isControlItem }
                .map(\.tag.tagIdentifier)
                .uniqued()
        )
    }

    /// One batch through the move path rebrab://move-item uses, counted as a user edit and undoable.
    /// A move that lands is spoken to VoiceOver; keepsSelection selects the moved items again once their bar shows them.
    /// A move that was refused or changed nothing gets its selection back.
    /// onMoved gets the moved items only when the move lands. itemIDs, such as a drag's own items, moves those instead.
    func move(
        _ itemIDs: [String]? = nil,
        to target: MenuBarSectionName,
        placement: LayoutBatchMove.Placement,
        keepsSelection: Bool = false,
        onMoved: @escaping @MainActor ([String]) -> Void = { _ in /* Nothing more to do by default. */ }
    ) {
        let itemIDs = itemIDs ?? selection.orderedItemIDs
        guard !itemIDs.isEmpty else { return }
        let command = LayoutBatchMove(itemIDs: itemIDs, section: target, placement: placement)
        let restoring = selection.restoringMoves(of: itemIDs)
        ExplicitLayoutEdit.task {
            await performMove(command, restoring: restoring, keepsSelection: keepsSelection, onMoved: onMoved, using: selection.makeMover(appState))
        }
    }

    /// Applies the move, then reports and registers undo for that same command.
    func performMove(
        _ command: LayoutBatchMove,
        restoring: [LayoutBatchMove],
        keepsSelection: Bool,
        onMoved: @MainActor ([String]) -> Void,
        using mover: LayoutSelectionModel.Mover
    ) async {
        // Before the selection clears, the mover runs or an undo step is made (#474).
        guard !LayoutHeldRefusal.refuses(appState) else { return }
        // In the selection's own Layout host, whose Unlock the move check counts (06#8).
        let result = await RevealLockPresentationScope.$activeID.withValue(selection.presentationID) {
            await selection.moveRestoringUnmoved(command, using: mover)
        }
        let target = command.section
        Self.recordMoveUndo(outcome: result.outcome, forward: command, restoring: restoring, appState: appState)
        if case .moved = result.outcome {
            AccessibilityAnnouncements.post(LayoutSelectionModel.movedAnnouncement(count: command.itemIDs.count, to: target))
            if keepsSelection {
                selection.reselect(command.itemIDs, in: target)
            }
            onMoved(command.itemIDs)
        }
        if let refusal = LayoutSelectionModel.refusal(
            for: result.outcome, section: target, selectionRestored: result.restored, itemName: { [selection] in Self.displayName(ofItem: $0, in: appState, for: selection.presentationID) }
        ) {
            appState.layoutFeedback.post(refusal)
        }
    }

    /// Registers undo for a batch move that landed. It runs after the move's awaits, outside the event that asked (#320).
    static func recordMoveUndo(outcome: LayoutBatchMoveOutcome?, forward: LayoutBatchMove?, restoring: [LayoutBatchMove], appState: AppState) {
        guard LayoutBatchMoveUndo.records(outcome), let forward else { return }
        LayoutDeferredUndo.batchMove(forward: forward, restoring: restoring, appState: appState)
    }

    /// Nil for an item behind a lock for the host now, whose refusal then names no item (MB-SEC-056).
    private static func displayName(ofItem id: String, in appState: AppState, for presentationID: UUID?) -> String? {
        guard !appState.menuBarManager.revealGate.isScreened(id, for: presentationID) else { return nil }
        return appState.itemManager.managedItems.first { $0.uniqueIdentifier == id }?.displayName
    }
}
