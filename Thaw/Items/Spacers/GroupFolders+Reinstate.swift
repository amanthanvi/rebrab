//
//  GroupFolders+Reinstate.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// The undo of an edit that dissolved a folder (#300): the exact inverse of GroupFolders+Dissolve. The groups come back,
/// each member the dissolve moved and that's still where it went goes back to where the folder had it, and the folder
/// comes back with its notes and its icon, under one authorization.
@MainActor
extension GroupFolders {
    /// An undo's or a redo's groups, set, with each folder in dissolved made one again (`reinstate`). Folders on now that
    /// set would drop go off first, through their own restore.
    func reinstate(
        _ dissolved: [DissolvedFolder],
        applying set: MenuBarItemGroupSet,
        completion: @escaping @MainActor (EditOutcome) -> Void
    ) {
        guard canWrite, !refusesWhileLayoutHeld() else { return completion(.refused) }
        guard let appState else { return }
        let manager = appState.itemGroupManager
        let folders = dissolved.compactMap { set.group(id: $0.id) }
        if isSwapActive(appState) {
            appState.layoutFeedback.post(swapRefusal(for: folders))
            return completion(.refused)
        }
        let dropping = MenuBarItemGroupSet.droppedGroupIDs(from: manager.groupSet, to: set).filter { isFolder(.user($0)) }
        guard dropping.isEmpty else {
            dissolving(dropping, keeping: [], change: nil) { [weak self] outcome in
                guard case .done = outcome, let self else { return completion(outcome) }
                reinstate(dissolved, applying: set, completion: completion)
            }
            return
        }
        let requested = manager.snapshot()
        let moves = reinstateMoves(dissolved)
        let keys = moves.keys.sorted()
        let grant: @MainActor () -> Void = { [weak self] in
            self?.land(dissolved, applying: set, requested: requested, keys: Set(keys), folders: folders, completion: completion)
        }
        guard !keys.isEmpty else { return grant() }
        UserMoveLog.note(keys)
        appState.menuBarManager.revealGate.authorizingMove(
            moving: moves,
            carriesAbsentSiblings: isPerAppActive(appState),
            refused: { completion(.cancelled) },
            grant
        )
    }

    /// The swap refusal naming these folders, carrying their members, so a relock screens a name made of them (MB-SEC-056).
    func swapRefusal(for folders: [MenuBarItemGroup]) -> LayoutBarFeedbackCenter.Refusal {
        Self.swapRefusal(names: folders.map { folderName(for: $0) }).naming(groupOf: folders.flatMap(\.memberIdentifiers))
    }

    /// The reinstate, inside its grant: refused if a swap began or the groups changed since it was asked.
    private func land(
        _ dissolved: [DissolvedFolder],
        applying set: MenuBarItemGroupSet,
        requested: MenuBarItemGroupSet,
        keys: Set<String>,
        folders: [MenuBarItemGroup],
        completion: @MainActor (EditOutcome) -> Void
    ) {
        guard let appState else { return }
        let manager = appState.itemGroupManager
        if isSwapActive(appState) {
            appState.layoutFeedback.post(swapRefusal(for: folders))
            return completion(.refused)
        }
        guard manager.snapshot() == requested else {
            appState.layoutFeedback.post(Self.groupsChangedRefusal)
            return completion(.refused)
        }
        manager.restore(set)
        let moves = reinstateMoves(dissolved).filter { keys.contains($0.key) }
        write(moves, appState: appState)
        if !moves.isEmpty { refreshCache(appState) }
        for folder in dissolved where set.group(id: folder.id) != nil {
            restoreFolder(folder.id, priorSections: folder.notes)
            if folder.style != Style() { setStyle(folder.style, for: folder.id) }
        }
        completion(.done([]))
    }

    /// Whether reinstating dissolved over set lands at once, as a Folder on's undo needs (#360): there's a folder to
    /// reinstate, no swap, no folder set would drop (which goes off first, through a dissolve that can wait), and no move
    /// back needs an answer. Read once the Folder off has landed: inside its authorization, a move it covers needs none.
    func reinstatesAtOnce(_ dissolved: [DissolvedFolder], applying set: MenuBarItemGroupSet) -> Bool {
        guard canWrite, !dissolved.isEmpty, let appState, !isSwapActive(appState) else { return false }
        let dropping = MenuBarItemGroupSet.droppedGroupIDs(from: appState.itemGroupManager.groupSet, to: set)
        guard !dropping.contains(where: { isFolder(.user($0)) }) else { return false }
        let gate = appState.menuBarManager.revealGate
        let moves = reinstateMoves(dissolved).mapValues { Set([$0]) }
        return !gate.needsMoveAuthorization(gate.expandedMoveTargets(moves, carriesAbsentSiblings: isPerAppActive(appState)))
    }

    /// Each member the dissolve moved and that's still where it went, back to where the folder had it.
    private func reinstateMoves(_ dissolved: [DissolvedFolder]) -> [String: MenuBarSectionName] {
        let live = liveByKey()
        var moves: [String: MenuBarSectionName] = [:]
        for folder in dissolved {
            for (key, move) in folder.moved where sectionNow(key, live: live) == move.to {
                moves[key] = move.from
            }
        }
        return moves
    }
}

@MainActor
extension MenuBarItemGroupManager {
    /// Runs edit through the folders' restore when it would drop a folder's group (GroupFolders.route); without folders
    /// set up, at once. joining: the edit is an Add to (#364).
    func routing(
        _ edit: @escaping GroupEdit,
        taking: Set<String> = [],
        joining: Bool = false,
        completion: @escaping @MainActor (GroupFolders.EditOutcome) -> Void = { _ in /* Nothing waits on it. */ }
    ) {
        guard loadState != .unreadable else { return completion(.refused) }
        guard let folders, folders.appState != nil else {
            edit(self)
            return completion(.done([]))
        }
        folders.route(edit, on: self, taking: taking, joining: joining, completion: completion)
    }

    /// An undo's or a redo's groups: set put back, each folder in dissolved made one again; a folder set would drop goes
    /// off first.
    func putBack(
        _ set: MenuBarItemGroupSet,
        reinstating dissolved: [GroupFolders.DissolvedFolder],
        completion: @escaping @MainActor (GroupFolders.EditOutcome) -> Void
    ) {
        guard !dissolved.isEmpty, let folders, folders.appState != nil else {
            return routing({ $0.restore(set) }, completion: completion)
        }
        folders.reinstate(dissolved, applying: set, completion: completion)
    }
}
