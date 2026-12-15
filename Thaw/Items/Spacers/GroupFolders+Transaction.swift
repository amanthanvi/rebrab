//
//  GroupFolders+Transaction.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// Folder on and Add to a folder, each one transaction (MB-SEC-056, wringer 02#10). Every move it makes is worked out
/// first, on a scratch copy of the groups: the restore of each folder its group edit ends, and its own move of the members
/// and their apps' items. Its group edit is fixed then, over the items live at that moment, so the edit it runs is the one
/// it planned. One authorization covers all of it. Under it, and before anything is written, the plan is worked out again
/// from the state now (`admits`): anything that differs (the folders it ends, what it moves, a restore's destination, the
/// section it moves to) refuses it, as do a swap, changed groups, a key the answer doesn't cover and hiding that can't
/// take the items. So a refusal comes before the first commit: a commit bumps its section's edit revision, which drops the
/// concealed write Organize queued there, and a folder another's edit ended stays ended (`takeBack` can't bring it back).
/// It then runs in the order it always has (the group edit with its restore, the folder's notes and flag, its own move
/// last), so its notes and its apps' absent items see the sections as before. No restore inside it asks again
/// (`inTransaction`). A move refused even so is a race the checks missed: its group edit, notes and flag are taken back.
@MainActor
extension GroupFolders {
    /// What a folder transaction will do, worked out before it asks or writes anything.
    struct FolderPlan {
        /// The groups it was worked out over; changed by the time it runs, it's refused.
        let requested: MenuBarItemGroupSet
        /// The folders its group edit ends.
        let dissolving: Set<UUID>
        /// Its own move: the items section can take.
        let moving: [MenuBarItem]
        let section: MenuBarSectionName
        /// Every move it makes, by identifier, each to any section it may go to: its own, and each restore's.
        let targets: [String: Set<MenuBarSectionName>]
        /// For an Add to, the folder it joins, which must still be one.
        let folder: UUID?

        /// Whether other would make the same moves: the same folders ended, items moved, section and destinations.
        func matches(_ other: FolderPlan) -> Bool {
            dissolving == other.dissolving && section == other.section && targets == other.targets
                && Set(moving.map(\.uniqueIdentifier)) == Set(other.moving.map(\.uniqueIdentifier))
        }
    }

    /// Each key's destinations across restore plans, for one move authorization.
    static func destinations(_ plans: [UUID: [String: MenuBarSectionName]]...) -> [String: Set<MenuBarSectionName>] {
        var destinations: [String: Set<MenuBarSectionName>] = [:]
        for plan in plans {
            for (key, section) in plan.values.joined() {
                destinations[key, default: []].insert(section)
            }
        }
        return destinations
    }

    /// Set while a transaction's checked body runs, and only then (a task it starts doesn't inherit it): a folder restore
    /// inside it that its answer doesn't cover has drifted from the plan, so it's refused rather than asked about again
    /// (GroupFolders+Dissolve).
    static var inTransaction = false

    // MARK: Folder on

    /// What Folder on's group edit made: the folder's group and the live items it moves.
    final class FolderOnEdit {
        var made: (id: UUID, moving: [MenuBarItem])?
    }

    /// Folder on's plan from the state now, with its group edit fixed over the items live now.
    private func folderOnPlan(
        _ origin: MenuBarItemGroupOrigin,
        members: [MenuBarItem],
        on manager: MenuBarItemGroupManager,
        appState: AppState
    ) -> (plan: FolderPlan, edit: GroupEdit, result: FolderOnEdit)? {
        let managed = appState.itemManager.managedItems
        let result = FolderOnEdit()
        let edit: GroupEdit = { [weak self] manager in
            result.made = self?.folderOnJoining(origin, members: members, among: managed, manager: manager)
        }
        let predicted = prediction(of: edit, on: manager)
        guard let made = result.made else { return nil }
        return (makePlan(predicted, moving: made.moving, to: .hidden, folder: nil, on: manager, appState: appState), edit, result)
    }

    /// Folder on (`setFolder(true, …)`): the group edit that makes origin a user group holding its members' apps whole,
    /// then the notes and the flag, then the move to Hidden.
    func turnOn(
        _ origin: MenuBarItemGroupOrigin,
        members: [MenuBarItem],
        completion: (([MenuBarItem], UUID, [DissolvedFolder]) -> Void)?,
        declined: (() -> Void)?
    ) -> [MenuBarItem] {
        guard let appState else {
            declined?()
            return []
        }
        let groupManager = appState.itemGroupManager
        // An automatic group becomes a user group, and its members' apps' items join it. Either can take a member out of
        // another folder, whose members then go back first (#300).
        guard let planned = folderOnPlan(origin, members: members, on: groupManager, appState: appState) else {
            declined?()
            return []
        }
        let replan: @MainActor () -> FolderPlan? = { [weak self] in
            self?.folderOnPlan(origin, members: members, on: groupManager, appState: appState)?.plan
        }
        var result: [MenuBarItem] = []
        let refused: @MainActor () -> Void = { declined?() }
        transact(planned.plan, folderSwitch: true, replan: replan, refused: refused) { [weak self] in
            let before = groupManager.snapshot()
            let notes = self?.priorSections
            planned.result.made = nil
            groupManager.routing(planned.edit) { [weak self] outcome in
                guard let self, case let .done(dissolved) = outcome, let made = planned.result.made,
                      let group = groupManager.groupSet.group(id: made.id)
                else {
                    declined?()
                    return
                }
                let wasFolder = isFolder(.user(made.id))
                noteFolderOn(made.id, group: group, moving: made.moving)
                markFolder(made.id, true)
                guard commitMove(made.moving, to: .hidden) else {
                    takeBack(made.id, wasFolder: wasFolder, groups: before, on: groupManager, notes: notes)
                    declined?()
                    return
                }
                completion?(made.moving, made.id, dissolved)
                result = made.moving
            }
        }
        return result
    }

    // MARK: Add to a folder

    /// Add to's plan from the state now: joining and its apps' other items into folder id, moving to joining's section.
    private func joinPlan(
        _ joining: [MenuBarItem],
        into id: UUID,
        on manager: MenuBarItemGroupManager,
        appState: AppState
    ) -> (plan: FolderPlan, edit: GroupEdit, batch: [MenuBarItem])? {
        guard let first = joining.first else { return nil }
        let controller = appState.menuBarManager.sectionController
        let section = controller.section(for: first)
        let batch = siblingsJoining(joining, into: id)
        let edit: GroupEdit = { [weak self] manager in
            for item in joining {
                manager.add(item, to: id)
            }
            self?.addMissing(batch, to: id, groupManager: manager)
        }
        let outside = batch.filter { controller.section(for: $0) != section }
        return (makePlan(prediction(of: edit, on: manager), moving: outside, to: section, folder: id, on: manager, appState: appState), edit, batch)
    }

    /// Add to on a folder (Layout's Add to, a drop on its row): joining goes into folder id with the other items of its
    /// apps, which then move to the section joining is in, as one undo step named actionName. completion says whether it
    /// landed.
    func join(
        _ joining: [MenuBarItem],
        into id: UUID,
        manager: MenuBarItemGroupManager,
        actionName: @autoclosure @escaping LayoutEditUndo.StepName,
        undoManager: UndoManager?,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        guard let appState, let planned = joinPlan(joining, into: id, on: manager, appState: appState) else { return completion(false) }
        let controller = appState.menuBarManager.sectionController
        let plan = planned.plan, section = plan.section
        let replan: @MainActor () -> FolderPlan? = { [weak self] in self?.joinPlan(joining, into: id, on: manager, appState: appState)?.plan }
        let refused: @MainActor () -> Void = { completion(false) }
        transact(plan, folderSwitch: false, replan: replan, refused: refused) { [weak self] in
            let before = manager.snapshot()
            let notes = self?.priorSections
            // A new membership: a note a folder kept from an earlier one goes (settleNotes), and it's noted afresh (#364).
            manager.routing(planned.edit, joining: true) { [weak self] outcome in
                guard let self, case let .done(dissolved) = outcome else { return completion(false) }
                noteJoining(planned.batch, into: id, placedIn: section)
                let sources = Dictionary(grouping: plan.moving) { controller.section(for: $0) }.mapValues { $0.map(\.tag) }
                guard commitMove(plan.moving, to: section) else {
                    takeBack(id, wasFolder: true, groups: before, on: manager, notes: notes)
                    return completion(false)
                }
                let forward = [section: plan.moving.map(\.tag)]
                // An edit that changed nothing and moved nothing opens no undo group (#346).
                let registers = manager.snapshot() != before || LayoutSectionMoveUndo.plan(back: sources, forward: forward) != nil
                LayoutEditUndo.grouped(undoManager, registering: registers) {
                    LayoutEditUndo.registerGroupEdit(actionName(), restoring: before, reinstating: dissolved, manager: manager, undoManager: undoManager)
                    LayoutSectionMoveUndo.registerMoves(back: sources, forward: forward, appState: appState)
                    // One step, named for the Add, not for the moves it took along.
                    if registers { undoManager?.setActionName(actionName()) }
                    completion(true)
                }
            }
        }
    }

    // MARK: The transaction

    private func makePlan(
        _ predicted: (ids: Set<UUID>, keeping: Set<String>, removed: Set<String>, stolen: Set<UUID>),
        moving items: [MenuBarItem],
        to section: MenuBarSectionName,
        folder: UUID?,
        on manager: MenuBarItemGroupManager,
        appState: AppState
    ) -> FolderPlan {
        let moving = assignable(items, to: section, appState: appState)
        var targets: [String: Set<MenuBarSectionName>] = [:]
        if !predicted.ids.isEmpty {
            let restore = plan(predicted.ids, keeping: predicted.keeping)
            targets = Self.destinations(restore.left, restore.all)
        }
        for item in moving {
            targets[item.uniqueIdentifier, default: []].insert(section)
        }
        return FolderPlan(
            requested: manager.snapshot(), dissolving: predicted.ids, moving: moving, section: section, targets: targets, folder: folder
        )
    }

    /// Runs body under one authorization for every move plan makes: at once when none needs an answer, else once it's
    /// granted. refused runs instead when it isn't, or when `admits` refuses it under the authorization.
    private func transact(
        _ plan: FolderPlan,
        folderSwitch: Bool,
        replan: @escaping @MainActor () -> FolderPlan?,
        refused: @escaping @MainActor () -> Void,
        _ body: @escaping @MainActor () -> Void
    ) {
        guard let appState, !refusesWhileLayoutHeld() else { return refused() }
        appState.menuBarManager.revealGate.authorizingMove(
            movingAny: plan.targets,
            carriesAbsentSiblings: isPerAppActive(appState),
            refused: refused
        ) { [weak self] in
            guard let self, admits(plan, replanned: replan(), folderSwitch: folderSwitch, appState: appState) else { return refused() }
            let outer = Self.inTransaction
            Self.inTransaction = true
            defer { Self.inTransaction = outer }
            body()
        }
    }

    /// Whether a planned transaction may still run, read under its authorization before anything is written: no swap
    /// (any, for a folder switched on; one that would meet a folder's restore, for an Add to), the groups as planned and
    /// their store writable, an Add to's folder still one, no dissolve of the same folders waiting for its own answer, the
    /// plan worked out again (`replanned`) the same, every key it moves covered (none the controller would skip), and
    /// hiding there to take its items.
    private func admits(_ plan: FolderPlan, replanned: FolderPlan?, folderSwitch: Bool, appState: AppState) -> Bool {
        let manager = appState.itemGroupManager
        // The store writable, not readableSnapshot: after a Set Aside that left no groups, that's nil to keep profiles'
        // groups, while every group edit stays allowed (#460).
        guard canWrite, manager.loadState != .unreadable else { return false }
        if folderSwitch {
            if refusesDuringSwap(appState) { return false }
        } else if !plan.dissolving.isEmpty, isSwapActive(appState) {
            refuseForSwap(plan.dissolving, folderOff: false)
            return false
        }
        guard manager.snapshot() == plan.requested, plan.folder.map({ isFolder(.user($0)) }) ?? true else {
            appState.layoutFeedback.post(Self.groupsChangedRefusal)
            return false
        }
        if dissolveWaits.contains(where: { !$0.ids.isDisjoint(with: plan.dissolving) }) {
            diagLog.notice("A folder edit was refused: a folder it ends is still waiting for its own answer")
            return false
        }
        guard let replanned, replanned.matches(plan) else {
            diagLog.notice("A folder edit was refused: what it would do changed while it was asked")
            appState.layoutFeedback.post(Self.groupsChangedRefusal)
            return false
        }
        let gate = appState.menuBarManager.revealGate
        if gate.needsMoveAuthorization(gate.expandedMoveTargets(plan.targets, carriesAbsentSiblings: isPerAppActive(appState))) {
            diagLog.notice("A folder edit was refused: its authorization doesn't cover its moves")
            // Something moved behind another lock while the answer was up: the person who just answered is told.
            appState.layoutFeedback.post(Self.groupsChangedRefusal)
            return false
        }
        if !plan.moving.isEmpty, plan.section != .visible, !appState.menuBarManager.sectionController.isHidingAvailable {
            diagLog.notice("A folder edit was refused: hiding can't take its items")
            return false
        }
        return true
    }

    /// A transaction whose own move was refused after its checks: its flag, folder id's notes and its group edit go back.
    /// A folder its edit ended stays ended, its members where the restore put them, and its group comes back plain, as an
    /// undo that can't reinstate one leaves it (#360). A move the commit only partly made (`commitMove`) counts as
    /// refused too, and what it did move stays where it went. That is why every check comes before the first write.
    private func takeBack(
        _ id: UUID,
        wasFolder: Bool,
        groups: MenuBarItemGroupSet,
        on manager: MenuBarItemGroupManager,
        notes: FolderPriorSections?
    ) {
        diagLog.error("A folder's move was refused after its checks; its group edit was taken back")
        if !wasFolder { markFolder(id, false) }
        if let notes {
            priorSections.replace(notes.entry(for: id), for: id)
            savePriorSections()
        }
        manager.restore(groups)
    }
}
