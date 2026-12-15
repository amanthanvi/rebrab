//
//  GroupFolders+PriorSections.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// A folder's notes of where its members were (FolderPriorSections, #291): taken at Folder on and when items join,
/// saved afresh when the whole layout is replaced, and used at Folder off, and when an edit dissolves the folder's
/// group (GroupFolders+Dissolve, #300), to put each member back.
@MainActor
extension GroupFolders {
    /// What turning Folder off does, for its switch, the Groups list's menu and Layout's menu (GRP-002).
    static var folderOffHelp: String {
        String(
            localized: "Turning it off puts each item back in the section it was in before, unless you've moved it since.",
            comment: "Help for a group's Folder setting: what turning it off does"
        )
    }

    /// A folder's notes, for a dissolve's undo to put back.
    func priorSectionsEntry(for id: UUID) -> FolderPriorSections.Entry? {
        priorSections.entry(for: id)
    }

    /// Marks a group a folder again after an undone dissolve, with the notes it had; its items are back in Hidden.
    func restoreFolder(_ id: UUID, priorSections entry: FolderPriorSections.Entry?) {
        guard canWrite else { return }
        priorSections.replace(entry, for: id)
        savePriorSections()
        markFolder(id, true)
    }

    /// A reset, a profile apply, an import or a backup restore named every item's section: each folder's notes become
    /// where its members are now, so Folder off undoes none of it.
    func resavePriorSections() {
        guard let appState, canWrite else { return }
        let live = liveByKey()
        for group in appState.itemGroupManager.groupSet.groups where isFolder(.user(group.id)) {
            let notes = memberKeys(of: group).map { key in
                let section = sectionNow(key, live: live)
                return (key, FolderPriorSections.Note(before: section, placed: section))
            }
            priorSections.replace(Dictionary(notes) { first, _ in first }, for: group.id)
        }
        savePriorSections()
    }

    /// Drops the notes of groups that are gone, as their folder flags and styles are.
    func forgetPriorSections(keeping ids: Set<UUID>) {
        guard canWrite else { return }
        let before = priorSections
        priorSections.prune(keeping: ids)
        if priorSections != before { savePriorSections() }
    }

    // MARK: Folder on and joining

    /// Before Folder on moves anything: every stored member and every item it's about to take, noted with where it
    /// is now and Hidden as where the folder puts it. A new folder starts its notes afresh.
    func noteFolderOn(_ id: UUID, group: MenuBarItemGroup, moving: [MenuBarItem]) {
        guard canWrite else { return }
        if !isFolder(.user(id)) { priorSections.begin(id) }
        let live = liveByKey()
        let keys = memberKeys(of: group) + moving.map(\.canonicalIdentifier)
        priorSections.note(keys.map { ($0, FolderPriorSections.Note(before: sectionNow($0, live: live), placed: .hidden)) }, in: id)
        savePriorSections()
    }

    /// Items joining a folder, and their apps' items it takes along to section: noted before they move.
    func noteJoining(_ items: [MenuBarItem], into id: UUID, placedIn section: MenuBarSectionName) {
        guard canWrite else { return }
        let live = liveByKey()
        priorSections.note(
            items.map { ($0.canonicalIdentifier, FolderPriorSections.Note(before: sectionNow($0.canonicalIdentifier, live: live), placed: section)) },
            in: id
        )
        savePriorSections()
    }

    /// The group's live members, found by canonical identifier in live (the items live now unless given), then any given
    /// item not among them.
    func liveMembers(of group: MenuBarItemGroup, adding given: [MenuBarItem], live: [String: MenuBarItem]? = nil) -> [MenuBarItem] {
        let live = live ?? liveByKey()
        var seen = Set<String>()
        return (memberKeys(of: group).compactMap { live[$0] } + given).filter { seen.insert($0.canonicalIdentifier).inserted }
    }

    /// A folder transaction's own move (GroupFolders+Transaction), inside its authorization: commits at once and says
    /// whether it landed. Nothing to move is no refusal (a folder whose apps aren't running). The apps' absent items go
    /// along only once the commit landed (wringer 02#10), under Per-app as the folder's restore reads it. A commit that
    /// skipped a planned item (the lock keeping a key the restore's record changed under it) didn't land: the transaction
    /// takes its edit back rather than report a folder whose apps are split.
    func commitMove(_ items: [MenuBarItem], to section: MenuBarSectionName) -> Bool {
        guard let appState else { return false }
        let assignable = assignable(items, to: section, appState: appState)
        guard !assignable.isEmpty else { return true }
        UserMoveLog.note(assignable.map(\.canonicalIdentifier))
        let landed = ExplicitLayoutEdit.perform {
            appState.itemManager.commitKeepingAppsTogether(assignable, to: section, carrying: isPerAppActive(appState)) {
                appState.menuBarManager.setSection(section, items: assignable) == nil
            }
        }
        refreshCache(appState)
        let controller = appState.menuBarManager.sectionController
        return landed && assignable.allSatisfy { controller.section(for: $0) == section }
    }

    func assignable(_ items: [MenuBarItem], to section: MenuBarSectionName, appState: AppState) -> [MenuBarItem] {
        let systemItemHiding = appState.settings.layout.enableExperimentalSystemItemHiding
        return items.filter {
            MenuBarBackendProvider.current.canAssign($0, to: section, experimentalSystemItemHiding: systemItemHiding)
        }
    }

    // MARK: Folder off

    /// Puts each member back (FolderPriorSections.restore) under one authorization covering every member that moves,
    /// then turns the folder off: a one-folder dissolve that changes no group (GroupFolders+Dissolve). Members already
    /// where they go ask nothing; with none moving, nothing is asked. A cancelled authorization changes nothing: the
    /// folder stays on and keeps its notes. At the grant the moves are worked out again; a folder gone or a swap begun
    /// by then changes nothing. A note goes only once its member is in place; one whose move was refused stays.
    func turnOff(
        _ id: UUID,
        group: MenuBarItemGroup,
        given: [MenuBarItem],
        completion: (([MenuBarItem]) -> Void)?,
        declined: (() -> Void)? = nil
    ) -> [MenuBarItem] {
        guard isFolder(.user(id)) else {
            declined?()
            return []
        }
        let members = liveMembers(of: group, adding: given)
        dissolving([id], keeping: [], change: nil, folderOff: true) { outcome in
            if case .done = outcome { completion?(members) } else { declined?() }
        }
        return members
    }

    /// The restore's writes, inside the grant so the controller's own check (allowsMove) sees it. A move hiding can't
    /// take now, or a live item's section can't, is skipped and keeps its note.
    func write(_ moves: [String: MenuBarSectionName], appState: AppState) {
        let controller = appState.menuBarManager.sectionController
        let live = liveByKey()
        let systemItemHiding = appState.settings.layout.enableExperimentalSystemItemHiding
        let allowed = moves.filter { key, target in
            guard target == .visible || controller.isHidingAvailable else { return false }
            return live[key].map {
                MenuBarBackendProvider.current.canAssign($0, to: target, experimentalSystemItemHiding: systemItemHiding)
            } ?? true
        }
        ExplicitLayoutEdit.perform {
            // Absent members first: under Per-app the live items' carry (AbsentAppSiblings) then has the last word for
            // their apps, which macOS shows or hides whole.
            for (key, target) in allowed.sorted(by: { $0.key < $1.key }) where live[key] == nil {
                controller.setSection(target, identifier: key)
            }
            let liveMoves = Dictionary(grouping: allowed.compactMap { key, target in live[key].map { ($0, target) } }) { $0.1 }
            for target in MenuBarSectionName.allCases {
                guard let items = liveMoves[target]?.map(\.0) else { continue }
                // Only a move that landed takes its app's absent items along (wringer 02#10).
                let landed = items.filter { controller.setSection(target, item: $0) }
                if isPerAppActive(appState), !landed.isEmpty {
                    let liveIdentifiers = Set(appState.itemManager.managedItems.map(\.uniqueIdentifier))
                    _ = AbsentAppSiblings.carry(landed, to: target, in: controller, liveIdentifiers: liveIdentifiers)
                }
            }
        }
    }

    // MARK: Swaps

    /// A swap trades Visible and Hidden, so a member's section during one says nothing about where the folder put it,
    /// and swapping back after Folder off would undo the restore. Folder on and off, their undo and redo included,
    /// wait until it's swapped back.
    func refusesDuringSwap(_ appState: AppState) -> Bool {
        guard isSwapActive(appState) else { return false }
        appState.layoutFeedback.post(LayoutBarFeedbackCenter.Refusal(
            title: String(localized: "Folders can’t change while items are swapped", comment: "Title shown when Folder on or off is refused during a swap"),
            message: String(
                localized: "Swap back first, then turn the folder on or off again.",
                comment: "Explanation shown when Folder on or off is refused during a swap"
            )
        ))
        return true
    }

    /// Whether a swap is on, saved or under way.
    func isSwapActive(_ appState: AppState) -> Bool {
        let manager = appState.menuBarManager
        return SwapMemory.load() != nil || manager.isSwapped || manager.isSwapInFlight
    }

    // MARK: Reading the layout

    func memberKeys(of group: MenuBarItemGroup) -> [String] {
        group.memberIdentifiers.map(SectionLayoutRecord.key)
    }

    /// Live items by canonical identifier: a member whose title changes, such as a clock, is still found.
    func liveByKey() -> [String: MenuBarItem] {
        Dictionary(appState?.itemManager.managedItems.map { ($0.canonicalIdentifier, $0) } ?? []) { first, _ in first }
    }

    /// A key's section now: a live item's own, else its retained snapshot's, else the one it's assigned.
    func sectionNow(_ key: String, live: [String: MenuBarItem]) -> MenuBarSectionName {
        guard let controller = appState?.menuBarManager.sectionController else { return .visible }
        if let item = live[key] {
            return controller.section(for: item)
        }
        if let snapshot = controller.snapshot(for: key) {
            return controller.section(for: snapshot)
        }
        return controller.authoredSection(for: key)
    }

    func isPerAppActive(_ appState: AppState) -> Bool {
        #if DEBUG
            if let perApp = Self.perAppForTesting { return perApp }
        #endif
        return appState.menuBarManager.nativeAppHidingExperiment.isActive
    }

    func savePriorSections() {
        guard canWrite else { return }
        priorSections.save()
    }
}

#if DEBUG
    extension GroupFolders {
        /// Tests: whether Per-app hiding counts as on, which a hosted test can't turn on for real.
        @TaskLocal static var perAppForTesting: Bool?
    }
#endif
