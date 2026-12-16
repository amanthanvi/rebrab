//
//  LayoutSectionMoveUndo.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// Undo for dragging an item into another section, matching the keyboard move, which could already be undone.
///
/// An undo or redo out of a locked section asks first and runs under that move's capability (MB-SEC-056, wringer
/// 01#10), so it can land after the undo manager stopped undoing. Each registers its inverse at once, as a
/// `DeferredInverse`, and fills it only with what landed: a cancel or a refusal leaves no dead redo and no new step (#353).
@MainActor
enum LayoutSectionMoveUndo {
    #if DEBUG
        /// The tasks Layout's undos, redos and keyboard moves start (`task`) while a test's record is set, so the test
        /// awaits them instead of polling. Only Debug builds, which tests run, have it.
        @TaskLocal static var tasksForTesting: TaskRecord?

        /// Main actor, so it is Sendable for the task local.
        final class TaskRecord {
            var tasks: [Task<Void, Never>] = []
        }
    #endif

    /// Runs edit as an explicit Layout edit's task (`ExplicitLayoutEdit.task`), noted in a test's record.
    static func task(_ edit: @escaping @MainActor () async -> Void) {
        let task = ExplicitLayoutEdit.task(edit)
        #if DEBUG
            tasksForTesting?.tasks.append(task)
        #else
            _ = task
        #endif
    }

    /// Assigns item to target and, when that changes its section, registers an undo that moves it back. Returns whether
    /// the record holds it in target: a move the reveal lock refused registers nothing.
    @discardableResult
    static func setSection(
        _ target: MenuBarSection.Name,
        of item: MenuBarItem,
        from source: MenuBarSection.Name,
        controller: (any MenuBarSectionControlling)?,
        appState: AppState?,
        undoManager: UndoManager?,
        marker: LayoutNewItemsMarker? = nil
    ) -> Bool {
        guard controller?.setSection(target, item: item) == true else { return false }
        let inverse = appState.flatMap { marker?.apply(to: $0) }
        registerUndo(of: item, from: source, to: target, appState: appState, undoManager: undoManager, marker: inverse)
        return true
    }

    /// Moves a group as a whole and, when that worked, registers an undo that moves it back.
    /// Returns the refusal, so a group that can't move leaves no undo step.
    static func assignGroup(
        _ members: [MenuBarItem],
        to target: MenuBarSection.Name,
        from source: MenuBarSection.Name,
        appState: AppState?,
        marker: LayoutNewItemsMarker? = nil
    ) -> MenuBarGroupMoveRefusal? {
        guard let appState else { return nil }
        let refusal = appState.menuBarManager.setSection(target, items: members, atomically: true)
        if refusal == nil {
            registerGroupUndo(of: members, from: source, to: target, appState: appState, marker: marker?.apply(to: appState))
        }
        return refusal
    }

    static func registerGroupUndo(
        of members: [MenuBarItem],
        from source: MenuBarSection.Name,
        to target: MenuBarSection.Name,
        appState: AppState,
        marker: LayoutNewItemsMarker? = nil
    ) {
        guard source != target, !members.isEmpty else { return }
        let tags = members.map(\.tag)
        appState.layoutUndo.registerUndo(withTarget: appState) { appState in
            moveGroup(tags, to: source, from: target, appState: appState, marker: marker)
        }
        appState.layoutUndo.setActionName(String(localized: "Move Group"))
    }

    /// One undo or redo of a group move. An undo out of a locked section asks first (MB-SEC-056).
    private static func moveGroup(_ tags: [MenuBarItemTag], to destination: MenuBarSectionName, from origin: MenuBarSectionName, appState: AppState, marker: LayoutNewItemsMarker?) {
        let pending = DeferredInverse(appState.layoutUndo, actionName: String(localized: "Move Group"))
        let current = tags.compactMap { appState.itemManager.itemForLayoutUndo(withTag: $0) }
        let targets = Dictionary(current.map { ($0.uniqueIdentifier, destination) }) { first, _ in first }
        appState.menuBarManager.revealGate.authorizingMove(moving: targets, refused: pending.discard) {
            guard !current.isEmpty, appState.menuBarManager.setSection(destination, items: current, atomically: true) == nil else {
                return pending.discard()
            }
            let inverse = marker?.apply(to: appState)
            pending.fill { moveGroup(tags, to: origin, from: destination, appState: appState, marker: inverse) }
        }
    }

    /// What registerMoves registers, or nil when it registers nothing: an item already where it was going has nothing to
    /// go back to.
    static func plan(
        back restoring: [MenuBarSection.Name: [MenuBarItemTag]],
        forward: [MenuBarSection.Name: [MenuBarItemTag]]
    ) -> (restoring: [MenuBarSection.Name: [MenuBarItemTag]], forward: [MenuBarSection.Name: [MenuBarItemTag]], moved: Set<MenuBarItemTag>)? {
        let restoring = restoring.filter { forward[$0.key] == nil && !$0.value.isEmpty }
        guard !restoring.isEmpty else { return nil }
        let moved = Set(restoring.values.joined())
        return (restoring, forward.mapValues { $0.filter(moved.contains) }.filter { !$0.value.isEmpty }, moved)
    }

    /// Undo for moving several ungrouped items into one section: each goes back to the section it came from.
    static func registerMoves(
        back restoring: [MenuBarSection.Name: [MenuBarItemTag]],
        forward: [MenuBarSection.Name: [MenuBarItemTag]],
        appState: AppState
    ) {
        guard let plan = plan(back: restoring, forward: forward) else { return }
        appState.layoutUndo.registerUndo(withTarget: appState) { appState in
            moveBack(plan.restoring, forward: plan.forward, appState: appState)
        }
        appState.layoutUndo.setActionName(LayoutBatchMoveUndo.actionName(count: plan.moved.count))
    }

    /// One undo or redo of several items' moves, under one authorization for all of them. One that asks first covers, in
    /// its inverse, only the items that landed; with none, it's taken back. One that asks nothing is inverted whole, at once.
    private static func moveBack(
        _ restoring: [MenuBarSection.Name: [MenuBarItemTag]],
        forward: [MenuBarSection.Name: [MenuBarItemTag]],
        appState: AppState
    ) {
        guard let moves = checkedMoves(restoring, appState: appState) else { return }
        let pending = DeferredInverse(appState.layoutUndo, actionName: LayoutBatchMoveUndo.actionName(count: Set(restoring.values.joined()).count))
        let targets = Dictionary(moves.flatMap { section, items in items.map { ($0.uniqueIdentifier, section) } }) { first, _ in first }
        pending.fillAtOnce(unless: appState.menuBarManager.revealGate.needsMoveAuthorization(moving: targets)) {
            moveBack(forward, forward: restoring, appState: appState)
        }
        UserMoveLog.note(moves.flatMap { $0.1.map(\.canonicalIdentifier) })
        task {
            let landed = await appState.menuBarManager.revealGate.withMoveAuthorization(moving: targets) {
                var landed: [MenuBarSection.Name: [MenuBarItemTag]] = [:]
                for (section, items) in moves {
                    landed[section] = await MenuBarSearchItemActions.commitMoves(items, to: section, appState: appState)
                }
                return landed.filter { !$0.value.isEmpty }
            }
            guard let landed, !landed.isEmpty else { return pending.discard() }
            let moved = Set(landed.values.joined())
            let back = forward.mapValues { $0.filter(moved.contains) }.filter { !$0.value.isEmpty }
            pending.fill { moveBack(back, forward: landed, appState: appState) }
            // Outside the capability, which covers only the seat and the commit.
            await appState.itemManager.cacheItemsRegardless(skipRecentMoveCheck: true)
        }
    }

    private static func checkedMoves(
        _ restoring: [MenuBarSectionName: [MenuBarItemTag]], appState: AppState
    ) -> [(MenuBarSectionName, [MenuBarItem])]? {
        let backend = MenuBarBackendProvider.current
        let experimental = appState.settings.layout.enableExperimentalSystemItemHiding
        var moves: [(MenuBarSectionName, [MenuBarItem])] = []
        for section in MenuBarSectionName.allCases {
            guard let tags = restoring[section] else { continue }
            let items = tags.compactMap { appState.itemManager.itemForLayoutUndo(withTag: $0) }
            guard items.count == tags.count,
                  items.allSatisfy({ backend.canAssign($0, to: section, experimentalSystemItemHiding: experimental) })
            else {
                if let refusal = LayoutBatchMoveUndo.refusal(for: [.refused(.moveRefused)]) { appState.layoutFeedback.post(refusal) }
                return nil
            }
            moves.append((section, items))
        }
        return moves
    }

    static func registerUndo(
        of item: MenuBarItem,
        from source: MenuBarSection.Name,
        to target: MenuBarSection.Name,
        appState: AppState?,
        undoManager: UndoManager?,
        marker: LayoutNewItemsMarker? = nil
    ) {
        guard source != target, let appState, let undoManager else { return }
        let tag = item.tag
        // The undo manager doesn't keep its target alive, so the target is the long-lived app state.
        undoManager.registerUndo(withTarget: appState) { [weak undoManager] appState in
            LayoutBarKeyboard.performSectionMove(tag: tag, from: target, to: source, appState: appState, undoManager: undoManager, marker: marker)
        }
        undoManager.setActionName(actionName(moving: item, appState: appState))
    }

    /// "Move <item>", or "Move Item" while any reveal lock is on: the undo menu keeps its title past a relock, so it never
    /// names an item that may go behind the lock (MB-SEC-056).
    static func actionName(moving item: MenuBarItem?, appState: AppState?) -> String {
        guard let item, appState?.menuBarManager.revealGate.isAnyLockOn != true else {
            return String(localized: "Move Item", comment: "Undo menu action name for moving one menu bar item, naming none")
        }
        return String(localized: "Move \(item.displayName)")
    }
}

extension LayoutBarKeyboard {
    /// A keyboard move, its undo or its redo: moves, asking first when that takes
    /// the item out of a locked section. During an undo or redo the inverse is registered at once, as a `DeferredInverse`:
    /// filled then too when the move asks nothing, else only once it lands. The keyboard's own move registers its step
    /// once it lands, in a step of its own; landed runs then too, so the move's announcement never speaks for a refused or
    /// cancelled move. Each registration names the item only while no reveal lock is on (`actionName(moving:appState:)`).
    static func performSectionMove(
        tag: MenuBarItemTag,
        from source: MenuBarSection.Name,
        to target: MenuBarSection.Name,
        appState: AppState,
        undoManager: UndoManager?,
        marker: LayoutNewItemsMarker? = nil,
        landed: (@MainActor () -> Void)? = nil
    ) {
        guard let item = appState.itemManager.itemForLayoutUndo(withTag: tag) else { return }
        let inverts = undoManager != nil
        let inverse: @MainActor () -> Void = { [weak undoManager] in
            performSectionMove(tag: tag, from: target, to: source, appState: appState, undoManager: undoManager, marker: marker?.inverse)
        }
        var pending: DeferredInverse?
        if inverts, let undoManager, undoManager.isUndoing || undoManager.isRedoing {
            let deferred = DeferredInverse(undoManager, actionName: LayoutSectionMoveUndo.actionName(moving: item, appState: appState))
            deferred.fillAtOnce(unless: MenuBarSearchItemActions.asksBeforeMoving(item, to: target, appState: appState), inverse)
            pending = deferred
        }
        // A keyboard move in the layout bar is the user's own edit, so Manual lets it through like a drop.
        LayoutSectionMoveUndo.task { [weak undoManager] in
            guard await MenuBarSearchItemActions.performMove(item, to: target, appState: appState) else {
                pending?.discard()
                return
            }
            marker?.apply(to: appState)
            if let pending {
                pending.fill(inverse)
            } else if inverts, let undoManager {
                LayoutEditUndo.grouped(undoManager) {
                    undoManager.registerUndo(withTarget: appState) { _ in inverse() }
                    undoManager.setActionName(LayoutSectionMoveUndo.actionName(moving: item, appState: appState))
                }
            }
            landed?()
        }
    }
}
