//
//  MenuBarLayoutGroupsSection.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel
import SwiftUI
import ThawUI

/// Manages item groups from Settings, the keyboard and VoiceOver path to what
/// the layout bar's right-click menu does. Lists user groups only: automatic
/// same-bundle clusters have no stored record until the user touches one.
struct MenuBarLayoutGroupsSection: View {
    @Environment(AppState.self) private var appState
    /// Set in the Layout window, where a group selects its members and takes dropped items.
    var navigation: LayoutGroupNavigation?
    /// The group a drag is over.
    @State private var dropTargetID: UUID?
    @State private var editingNames = [UUID: String]()
    /// Indexed once per membership change, since every keystroke in the name
    /// fields re-runs body and a scan per row would be quadratic.
    @State private var liveItemsByID = [String: MenuBarItem]()

    private var groups: [MenuBarItemGroup] {
        appState.itemGroupManager.groupSet.groups
    }

    var body: some View {
        ThawSection("Item groups") {
            if groups.isEmpty {
                // A compact row, not a tall empty state: the bar above matters more.
                Text("No item groups. Right-click an item in the bars above to group it with another.")
                    .font(ThawType.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(groups) { group in
                    navigableRow(group)
                        .contextMenu {
                            Button(appState.groupFolders.isFolder(.user(group.id)) ? "Stop Showing as Folder" : "Show as Folder") {
                                toggleFolder(group)
                            }
                            .help(GroupFolders.folderOffHelp)
                            Divider()
                            Button("Ungroup", role: .destructive) {
                                UngroupUndo.ungroup(.user(group.id), name: appState.groupFolders.folderName(for: group), manager: appState.itemGroupManager, undoManager: appState.layoutUndo)
                            }
                            .help(appState.groupFolders.isFolder(.user(group.id)) ? GroupFolders.folderOffHelp : "")
                        }
                    if group.id != groups.last?.id {
                        Divider()
                    }
                }
                Text(navigation == nil
                    ? "Groups always move and hide together. Drag any member in the bars above to move the whole group."
                    : "Groups always move and hide together. Select a group to select its items, or drop items on a group to add them.")
                    .font(ThawType.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        // Keyed on tags, not the cache, so a quitting app still updates its
        // member but an AX walk nudging bounds does not rebuild the index.
        .onChange(of: appState.itemManager.managedItemTags, initial: true) {
            rebuildLiveItems()
        }
    }

    /// The folder icon: its symbol, text or picture, and its color (GroupFolderIconRow).
    private func folderStyleRow(_ group: MenuBarItemGroup) -> some View {
        GroupFolderIconRow(groupID: group.id, folders: appState.groupFolders)
    }

    private func toggleFolder(_ group: MenuBarItemGroup) {
        let members = group.memberIdentifiers.compactMap(liveItem)
        appState.groupFolders.setFolder(
            !appState.groupFolders.isFolder(.user(group.id)),
            for: .user(group.id),
            members: members
        )
    }

    /// The row, plus selecting and dropping when this list is the Layout window's navigator.
    @ViewBuilder
    private func navigableRow(_ group: MenuBarItemGroup) -> some View {
        if let navigation {
            groupRow(group)
                .modifier(SearchRowBackground(selected: dropTargetID == group.id || navigation.isSelected(group)))
                .overlay {
                    LayoutGroupDropTarget(
                        isTargeted: Binding(
                            get: { dropTargetID == group.id },
                            set: { dropTargetID = GroupDropTarget.after($0, on: group.id, current: dropTargetID) }
                        ),
                        selection: navigation.selection,
                        refusesDrop: { navigation.refusesDropWhileLayoutHeld(on: group) },
                        perform: { ids in
                            navigation.add(ids, to: group)
                        }
                    )
                }
        } else {
            groupRow(group)
        }
    }

    /// Select (in the Layout window), Folder and Ungroup for one group.
    @ViewBuilder
    private func groupActions(_ group: MenuBarItemGroup) -> some View {
        if let navigation {
            Button("Select") { navigation.select(group) }
                .buttonStyle(.settingsGlass)
                .help("Select this group’s items in the list and the bars")
                .accessibilityLabel("Select the items in \(appState.groupFolders.folderName(for: group))")
        }
        Toggle("Folder", isOn: Binding(
            get: { appState.groupFolders.isFolder(.user(group.id)) },
            set: { _ in toggleFolder(group) }
        ))
        .help(
            String(localized: "Keeps the group's items in Hidden and puts a folder icon in the menu bar that opens them.")
                + " " + GroupFolders.folderOffHelp
        )
        Button("Ungroup", role: .destructive) {
            UngroupUndo.ungroup(.user(group.id), name: appState.groupFolders.folderName(for: group), manager: appState.itemGroupManager, undoManager: appState.layoutUndo)
        }
        .buttonStyle(.settingsGlass)
        .help(appState.groupFolders.isFolder(.user(group.id)) ? GroupFolders.folderOffHelp : "")
    }

    private func groupRow(_ group: MenuBarItemGroup) -> some View {
        VStack(alignment: .leading, spacing: ThawSpacing.base) {
            HStack {
                TextField(
                    "Group name",
                    text: Binding(
                        get: { editingNames[group.id] ?? group.name ?? "" },
                        set: { editingNames[group.id] = $0 }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .onSubmit { commitName(for: group) }

                Spacer()

                groupActions(group)
            }

            if appState.groupFolders.isFolder(.user(group.id)) {
                folderStyleRow(group)
            }

            ForEach(group.memberIdentifiers, id: \.self) { identifier in
                // A screened row says nothing of its item, whether its app runs included (MB-SEC-056, 02#2). Read in the
                // body, so a lock or a move behind one redraws it (`lockedSections` reads the screening revision).
                let isAbsent = Self.showsNotRunning(identifier, live: liveItem(identifier) != nil, gate: appState.menuBarManager.revealGate)
                HStack(spacing: ThawSpacing.base) {
                    Text(memberName(identifier))
                        .font(ThawType.detail)
                        .foregroundStyle(isAbsent ? .secondary : .primary)
                    if isAbsent {
                        // A quit app keeps its membership, so say why it looks inactive.
                        ThawBadge("not running")
                    }
                    Spacer()
                    Button {
                        removeMember(identifier)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                    .help("Remove from group")
                    .accessibilityLabel("Remove \(memberName(identifier)) from group")
                }
                .padding(.leading, ThawSpacing.inset)
                .contextMenu {
                    Button("Remove from Group", role: .destructive) {
                        removeMember(identifier)
                    }
                }
            }
        }
        .padding(.vertical, ThawSpacing.tight)
    }

    // MARK: Helpers

    /// Whether a member's row says its app isn't running: never for one behind a lock now, whose row names nothing.
    static func showsNotRunning(_ identifier: String, live: Bool, gate: RevealGate) -> Bool {
        !live && !gate.isScreened(identifier)
    }

    private func rebuildLiveItems() {
        let items = MenuBarSection.Name.allCases.flatMap {
            appState.itemManager.managedItems(for: $0)
        }
        // First occurrence wins, matching a search over the flattened array.
        liveItemsByID = Dictionary(items.map { ($0.uniqueIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func liveItem(_ identifier: String) -> MenuBarItem? {
        liveItemsByID[identifier]
    }

    private func memberName(_ identifier: String) -> String {
        // A locked section's item isn't named, saved IDs of quit apps included (MB-SEC-056).
        if appState.menuBarManager.revealGate.isScreened(identifier) {
            return String(localized: "An item in a locked section")
        }
        guard let item = liveItem(identifier) else {
            return identifier
        }
        // item.displayName hits Defaults and NSRunningApplication per read, and
        // synchronous NSWorkspace lookups for quit apps; this path is memoized.
        return MenuBarItemDisplayName.displayName(for: item)
    }

    private func commitName(for group: MenuBarItemGroup) {
        let name = editingNames[group.id] ?? ""
        Self.rename(group.id, to: name, manager: appState.itemGroupManager, undoManager: appState.layoutUndo)
        editingNames.removeValue(forKey: group.id)
    }

    /// A rename as one undo step, as the Layout editor registers its edits. It changes no membership, so it never
    /// dissolves a folder. A name that is the one it has (Return in the field with no edit) registers nothing: an edit
    /// that changes nothing still leaves its empty undo group, which would enable Undo for a step that does nothing.
    static func rename(_ id: UUID, to name: String, manager: MenuBarItemGroupManager, undoManager: UndoManager?) {
        guard name.trimmingCharacters(in: .whitespacesAndNewlines) != (manager.groupSet.group(id: id)?.name ?? "") else { return }
        LayoutEditUndo.editGroups(String(localized: "Rename Group"), manager: manager, undoManager: undoManager) { manager in
            manager.rename(.user(id), to: name, members: [])
        }
    }

    /// Removes a member. A folder left with one member goes, putting that member back first (#300); the removed one stays
    /// where it is.
    private func removeMember(_ identifier: String) {
        Self.removeMember(identifier, item: liveItem(identifier), manager: appState.itemGroupManager, undoManager: appState.layoutUndo)
    }

    /// The removal as one undo step, as the Layout tile menu's is (#340): its undo puts the groups back and reinstates a
    /// folder the removal dissolved, and registering it clears the redo stack of an edit on a group that is gone.
    /// Without a live item the store is edited by identifier, rebuilding the group without that member.
    static func removeMember(_ identifier: String, item: MenuBarItem?, manager: MenuBarItemGroupManager, undoManager: UndoManager?) {
        LayoutEditUndo.editGroups(String(localized: "Remove from Group"), manager: manager, undoManager: undoManager, taking: [identifier]) { manager in
            if let item {
                manager.removeMember(item)
            } else {
                manager.removeMemberIdentifier(identifier)
            }
        }
    }
}

/// Which group row is the drop target once a row gains or loses the pointer.
nonisolated enum GroupDropTarget {
    /// The row itself when it gains the pointer. When it loses it, nothing if it was the target;
    /// another row that took over in the meantime stays.
    static func after(_ isTargeted: Bool, on group: UUID, current: UUID?) -> UUID? {
        if isTargeted {
            return group
        }
        return current == group ? nil : current
    }
}
