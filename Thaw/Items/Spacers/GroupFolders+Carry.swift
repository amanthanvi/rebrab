//
//  GroupFolders+Carry.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// A member a group edit takes from folder F into a group that's already a folder G keeps where it was before F (#337):
/// G's note for it becomes {F's before, its section now}, while it's still in the section F placed it in. It runs right
/// after each routed edit lands (`route`, `grant`), never through a Folder on: that group isn't a folder yet when its
/// edit lands, and its notes start afresh.
@MainActor
extension GroupFolders {
    /// What the carry reads from before an edit: which groups were folders and their notes. Taken in `grant` before the
    /// restore drops a dissolved folder's notes and turns it off.
    struct CarrySource {
        let folders: Set<UUID>
        let notes: FolderPriorSections
    }

    func carrySource(of groups: MenuBarItemGroupSet) -> CarrySource {
        CarrySource(folders: Set(groups.groups.map(\.id).filter { isFolder(.user($0)) }), notes: priorSections)
    }

    /// Carries the notes of members the edit took from one folder into another. before: the groups just before the edit.
    /// Returns the keys whose notes it wrote, by folder.
    @discardableResult
    func carry(from before: MenuBarItemGroupSet, source: CarrySource, on manager: MenuBarItemGroupManager) -> [UUID: Set<String>] {
        guard canWrite else { return [:] }
        let live = liveByKey()
        var written: [UUID: Set<String>] = [:]
        for group in manager.groupSet.groups where isFolder(.user(group.id)) && priorSections.entry(for: group.id) != nil {
            let carried = FolderPriorSections.carried(
                members: memberKeys(of: group),
                into: group.id,
                holder: { before.group(containing: $0)?.id },
                entries: { source.folders.contains($0) ? source.notes.entry(for: $0) : nil },
                current: { self.sectionNow($0, live: live) }
            )
            guard !carried.isEmpty else { continue }
            priorSections.overwrite(carried, in: group.id)
            written[group.id] = Set(carried.map(\.key))
        }
        if !written.isEmpty {
            diagLog.info("Carried folder notes into another folder for members it took (#337)")
            savePriorSections()
        }
        return written
    }

    /// After a routed edit lands (`route`, `grant`): the carry (#337), then, for an Add to (joining), each folder's notes
    /// from an earlier membership for keys this edit put in it (#364). Forgotten, never dropped: the folder keeps its
    /// entry, even emptied, so its Folder off never takes it for one made before notes were kept. `join` then
    /// notes them afresh. Only the edit's own joins count, not the app items taken along: a current member's note stays.
    func settleNotes(from before: MenuBarItemGroupSet, source: CarrySource, on manager: MenuBarItemGroupManager, joining: Bool) {
        guard canWrite else { return }
        let carried = carry(from: before, source: source, on: manager)
        guard joining else { return }
        var changed = false
        for group in manager.groupSet.groups where isFolder(.user(group.id)) {
            guard let entry = priorSections.entry(for: group.id), let was = before.group(id: group.id) else { continue }
            let joined = Set(memberKeys(of: group)).subtracting(memberKeys(of: was))
            let stale = FolderPriorSections.stale(joined: joined, carried: carried[group.id] ?? [], entry: entry)
            guard !stale.isEmpty else { continue }
            priorSections.forget(stale, in: group.id)
            changed = true
        }
        if changed {
            diagLog.info("Forgot folder notes from an earlier membership for members that joined again (#364)")
            savePriorSections()
        }
    }

    /// Before a profile with no item order lands its groups (#364): each folder forgets its notes for keys that aren't
    /// its members now, keeping the entry, so a member the profile puts back has no stale note. The apply has just
    /// cleared the layout undo (MenuBarItemManager+LayoutReset), so no undo's restore needs them.
    func forgetNonMemberNotes() {
        guard let appState, canWrite else { return }
        var changed = false
        for group in appState.itemGroupManager.groupSet.groups where isFolder(.user(group.id)) {
            guard let entry = priorSections.entry(for: group.id) else { continue }
            let gone = FolderPriorSections.nonMembers(of: entry, members: Set(memberKeys(of: group)))
            guard !gone.isEmpty else { continue }
            priorSections.forget(gone, in: group.id)
            changed = true
        }
        if changed {
            diagLog.info("Forgot folder notes for keys that aren't members before a profile's groups land (#364)")
            savePriorSections()
        }
    }
}
