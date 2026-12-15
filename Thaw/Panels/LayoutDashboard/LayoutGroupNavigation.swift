//
//  LayoutGroupNavigation.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import SwiftUI

/// The Layout window's Groups tab as a navigator: a group selects its members in the list and bars,
/// and items dropped on a group join it.
@MainActor
struct LayoutGroupNavigation {
    let selection: LayoutSelectionModel
    let appState: AppState

    /// Selects the group's members the bars show.
    func select(_ group: MenuBarItemGroup) {
        selection.select(group.memberIdentifiers)
    }

    /// Whether the selection is exactly the group's members the bars show.
    func isSelected(_ group: MenuBarItemGroup) -> Bool {
        let selected = Set(selection.orderedItemIDs)
        guard !selected.isEmpty else { return false }
        let members = Set(group.memberIdentifiers)
        return selected.isSubset(of: members) && selected.count == members.intersection(shownItemIDs).count
    }

    private var shownItemIDs: Set<String> {
        Set(MenuBarSectionName.allCases.flatMap { selection.units(in: $0).flatMap(\.memberIDs) })
    }

    /// Adds the items to group. Items from another section are refused, as the single-item menu
    /// only offers a section's own groups. Returns whether anything was added.
    @discardableResult
    func add(_ itemIDs: [String], to group: MenuBarItemGroup) -> Bool {
        let outcome = Self.add(
            itemIDs,
            to: group,
            manager: appState.itemGroupManager,
            undoManager: appState.layoutUndo,
            folders: appState.groupFolders,
            sectionItems: { LayoutDisplayedItems.items(in: $0, appState: appState) }
        )
        if case let .refused(section) = outcome {
            appState.layoutFeedback.post(Self.refusal(section: section, groupName: appState.groupFolders.folderName(for: group)).naming(groupOf: group.memberIdentifiers))
        }
        return outcome == .added
    }

    /// #474: a drop on a folder moves the joining items' apps to its section, so while the saved layout is held it's
    /// refused before the drag's token is taken, with the folders' own text. A plain group's drop moves no item and lands.
    func refusesDropWhileLayoutHeld(on group: MenuBarItemGroup) -> Bool {
        appState.groupFolders.isFolder(.user(group.id)) && appState.groupFolders.refusesWhileLayoutHeld()
    }

    /// What the pane says when items from another section are dropped on a group in section.
    static func refusal(section: MenuBarSectionName, groupName: String) -> LayoutBarFeedbackCenter.Refusal {
        LayoutBarFeedbackCenter.Refusal(
            title: String(
                localized: "Only items in \(section.localizedName) can join “\(groupName)”",
                comment: "Title shown when items from another section are dropped on a Layout group"
            ),
            message: String(
                localized: "Move the items to \(section.localizedName) first, then drop them on the group again.",
                comment: "Explanation shown when items from another section are dropped on a Layout group"
            )
        )
    }

    enum AddOutcome: Equatable {
        case added
        /// Nothing new to add: the items are members already, can't be grouped, or the group isn't shown.
        case unchanged
        /// Some items sit outside the group's section, named here.
        case refused(MenuBarSectionName)
        /// The add takes an item out of a folder, whose members go back first once Touch ID allows (#300); the
        /// completion gives the outcome.
        case pending
    }

    /// The add, given each section's items left to right.
    static func add(
        _ itemIDs: [String],
        to group: MenuBarItemGroup,
        manager: MenuBarItemGroupManager,
        undoManager: UndoManager?,
        folders: GroupFolders? = nil,
        sectionItems: (MenuBarSectionName) -> [MenuBarItem],
        completion: (@MainActor (AddOutcome) -> Void)? = nil
    ) -> AddOutcome {
        let members = Set(group.memberIdentifiers)
        let layout = MenuBarSectionName.allCases.map { ($0, sectionItems($0)) }
        guard let (section, items) = layout.first(where: { $0.1.contains { members.contains($0.uniqueIdentifier) } }) else {
            return .unchanged
        }
        let dropped = Set(itemIDs)
        let outside = layout.contains { other in
            other.0 != section && other.1.contains { dropped.contains($0.uniqueIdentifier) }
        }
        if outside {
            return .refused(section)
        }
        let joining = items.filter { dropped.contains($0.uniqueIdentifier) }
        // Unscreened: it adds only the items a bar drew to a stored group, and its undo name and refusal are screened (02#2).
        let grouping = LayoutSelectionGrouping(items: joining, sectionItems: items, manager: manager, undoManager: undoManager, folders: folders, screen: .open)
        guard let resolved = grouping.joinableGroups.first(where: { $0.origin == .user(group.id) }) else {
            return .unchanged
        }
        let before = manager.snapshot()
        var outcome = AddOutcome.pending
        grouping.add(to: resolved) { landed in
            outcome = landed && manager.snapshot() != before ? .added : .unchanged
            completion?(outcome)
        }
        return outcome
    }
}

extension NSPasteboard.PasteboardType {
    /// The drags a Layout group takes: a bar glyph, the bars' selection, or rows from the list.
    static let layoutGroupDropTypes: [Self] = [.layoutBarItem, .layoutBarSelection]
}

/// Takes bar and list drags for one group row. It never ends the drag as a move, so the bars put
/// the dragged items back where they were, now members of the group.
struct LayoutGroupDropTarget: NSViewRepresentable {
    @Binding var isTargeted: Bool
    let selection: LayoutSelectionModel
    /// Asked at the drop, before the drag's token is taken: true refuses it (#474).
    let refusesDrop: @MainActor () -> Bool
    let perform: @MainActor ([String]) -> Void

    func makeNSView(context _: Context) -> DropView {
        let view = DropView()
        view.registerForDraggedTypes(NSPasteboard.PasteboardType.layoutGroupDropTypes)
        update(view)
        return view
    }

    func updateNSView(_ view: DropView, context _: Context) {
        update(view)
    }

    private func update(_ view: DropView) {
        view.selection = selection
        view.refusesDrop = refusesDrop
        view.perform = perform
        view.setTargeted = { isTargeted = $0 }
    }

    /// The items a drag adds (06#4, Q4=A): the one tile dragged from a bar of this selection, or a Layout drag's own
    /// items, from its token, when this selection started it, its items and groups are as they were, and a bar's token
    /// comes from that bar. Nil for anything else, such as a drag from another Layout host or another app, or a token
    /// already used. The source is checked before the pasteboard is read. consuming takes a token's items, once.
    @MainActor
    static func itemIDs(
        pasteboard: NSPasteboard,
        source: Any?,
        selection: LayoutSelectionModel,
        sessions: LayoutDragSessionRegistry = .shared,
        consuming: Bool
    ) -> [String]? {
        if let tile = source as? LayoutBarItemView {
            return tile.dragSourceSelection === selection ? [tile.item.uniqueIdentifier] : nil
        }
        if let bar = source as? LayoutBarScrollView, bar.selection !== selection {
            return nil
        }
        guard let payload = pasteboard.data(forType: .layoutBarSelection) else { return nil }
        return consuming
            ? sessions.consume(payload, into: selection, source: .seen(source))
            : sessions.peek(payload, into: selection, source: .seen(source))
    }

    final class DropView: NSView {
        var selection: LayoutSelectionModel?
        var refusesDrop: (@MainActor () -> Bool)?
        var perform: (@MainActor ([String]) -> Void)?
        var setTargeted: ((Bool) -> Void)?
        /// Where Layout drags keep their tokens; tests give a row its own.
        var dragSessions = LayoutDragSessionRegistry.shared
        /// Whether the drag over the row would add anything, read as it enters.
        private var takesDrag = false

        /// Clicks go to the row's controls; drags still find this view by its registered types.
        override func hitTest(_: NSPoint) -> NSView? {
            nil
        }

        /// Only a drag that would add items lights the row; any other gets the no-drop cursor.
        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            takesDrag = draggedIDs(sender, consuming: false) != nil
            if takesDrag {
                setTargeted?(true)
            }
            return draggingUpdated(sender)
        }

        override func draggingUpdated(_: NSDraggingInfo) -> NSDragOperation {
            takesDrag ? .move : []
        }

        override func draggingExited(_: NSDraggingInfo?) {
            takesDrag = false
            setTargeted?(false)
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            setTargeted?(false)
            takesDrag = false
            // Checked again at the drop, which takes the drag's own items, unless the drop is refused first (#474), which
            // leaves the token unused. It joins them in the selection's own host, whose Unlock a folder it un-parks counts (06#8).
            if let selection, refusesDrop?() != true, let ids = draggedIDs(sender, consuming: true) {
                RevealLockPresentationScope.$activeID.withValue(selection.presentationID) { perform?(ids) }
            }
            // Not a move: the bars slide their items home and thaw, which they do only for a drag that didn't land.
            return false
        }

        private func draggedIDs(_ sender: NSDraggingInfo, consuming: Bool) -> [String]? {
            guard let selection else { return nil }
            return LayoutGroupDropTarget.itemIDs(
                pasteboard: sender.draggingPasteboard,
                source: sender.draggingSource,
                selection: selection,
                sessions: dragSessions,
                consuming: consuming
            )
        }
    }
}
