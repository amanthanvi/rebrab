//
//  GroupFolders+Labels.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// What a folder is called where anyone can read it: its icon's tooltip and VoiceOver label, the saved names its
/// `MenuBarItem` reads back, notices and the Groups tab (MB-SEC-056, 02#2).
extension GroupFolders {
    /// Names each folder's icon (its tooltip and VoiceOver label) and saves the names a folder's `MenuBarItem` reads back
    /// (`label(for:)`), each from `folderName(for:)`. Writes only what changed; the saved names only when folder edits are on.
    func refreshFolderLabels() {
        guard let appState, appState.itemGroupManager.loadState != .unreadable else { return }
        var labels: [String: String] = [:]
        for group in appState.itemGroupManager.groupSet.groups where folderIDs.contains(group.id) {
            let name = folderName(for: group)
            if let button = statusItems[group.id]?.button {
                if button.toolTip != name { button.toolTip = name }
                if button.accessibilityLabel() != name { button.setAccessibilityLabel(name) }
            }
            labels[Self.autosaveName(for: group.id)] = name
        }
        guard canWrite, Defaults.store.dictionary(forKey: Self.labelsKey) as? [String: String] != labels else { return }
        Defaults.store.set(labels, forKey: Self.labelsKey)
    }

    /// A folder's label: its group's name, or up to three of its members' names. A member behind a lock now isn't named,
    /// by the global answer, since the label is global (its icon, the saved names, notices): MB-SEC-056, 02#2.
    func folderName(for group: MenuBarItemGroup) -> String {
        let gate = appState?.menuBarManager.revealGate
        return Self.name(of: group, among: appState?.itemManager.managedItems ?? []) { gate?.isScreened($0) == true }
    }

    /// The same, from items, without the members isScreened leaves out; with none left, "Folder".
    static func name(of group: MenuBarItemGroup, among items: [MenuBarItem], isScreened: (String) -> Bool) -> String {
        if let name = group.name {
            return name
        }
        let names = group.memberIdentifiers.filter { !isScreened($0) }.compactMap { identifier in
            items.first { $0.canonicalIdentifier == identifier }?.displayName
        }
        return names.isEmpty
            ? String(localized: "Folder")
            : ListFormatter.localizedString(byJoining: Array(names.prefix(3)))
    }

    /// The name a folder icon shows where Layout draws it (its tile, list row, inspector and icon picker), worked out from its
    /// group as it is drawn by the lock now, never the saved label: the app writes that a turn after a screening change, and
    /// the settings process reads it later still (02#2). Nil for anything else, and for a folder the person named.
    static func shownName(of item: MenuBarItem, appState: AppState?) -> String? {
        guard let id = folderID(of: item.tag),
              let appState,
              let group = appState.itemGroupManager.groupSet.group(id: id),
              item.customName?.trimmingCharacters(in: .whitespaces).isEmpty != false
        else { return nil }
        let gate = appState.menuBarManager.revealGate
        return name(of: group, among: appState.itemManager.managedItems) { gate.isScreened($0) }
    }

    /// The group whose folder icon tag is, if it is one.
    static func folderID(of tag: MenuBarItemTag) -> UUID? {
        guard tag.isThawOwnedNamespace, tag.title.hasPrefix(autosavePrefix) else { return nil }
        return UUID(uuidString: String(tag.title.dropFirst(autosavePrefix.count)))
    }
}
