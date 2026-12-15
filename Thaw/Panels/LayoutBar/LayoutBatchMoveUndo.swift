//
//  LayoutBatchMoveUndo.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// Undo for a multi-selection move: each item goes back after its old left neighbour. An undo or redo out of a locked
/// section asks first and runs under that move's capability (MB-SEC-056, wringer 01#10), so it can land after the undo
/// manager stopped undoing: the inverse is registered at once, as a `DeferredInverse`, and filled only when a step moved
/// something, with the items that moved; a cancel, or a step that moved nothing, takes it back (#353). A step that asks
/// nothing is inverted whole, at once, so a Redo pressed before it lands still runs.
@MainActor
enum LayoutBatchMoveUndo {
    static func register(forward: LayoutBatchMove, restoring: [LayoutBatchMove], appState: AppState) {
        guard !restoring.isEmpty else { return }
        appState.layoutUndo.registerUndo(withTarget: appState) { appState in
            undo(forward: forward, restoring: restoring, appState: appState)
        }
        appState.layoutUndo.setActionName(actionName(count: forward.itemIDs.count))
    }

    private static func undo(forward: LayoutBatchMove, restoring: [LayoutBatchMove], appState: AppState) {
        step(restoring, count: forward.itemIDs.count, appState: appState) { moved in
            guard let kept = forward.keeping(moved) else { return }
            redo(forward: kept, restoring: restoring.compactMap { $0.keeping(moved) }, appState: appState)
        }
    }

    private static func redo(forward: LayoutBatchMove, restoring: [LayoutBatchMove], appState: AppState) {
        step([forward], count: forward.itemIDs.count, appState: appState) { moved in
            guard let kept = forward.keeping(moved) else { return }
            undo(forward: kept, restoring: restoring.compactMap { $0.keeping(moved) }, appState: appState)
        }
    }

    /// Runs moves under one authorization for every item they take, then fills the inverse for the items that moved,
    /// when any did. inverse is given the items to keep, or nil for all of them.
    private static func step(
        _ moves: [LayoutBatchMove],
        count: Int,
        appState: AppState,
        inverse: @escaping @MainActor (Set<String>?) -> Void
    ) {
        guard admits(moves, appState: appState) else { return }
        let pending = DeferredInverse(appState.layoutUndo, actionName: actionName(count: count))
        let targets = Dictionary(moves.flatMap { move in move.itemIDs.map { ($0, move.section) } }) { first, _ in first }
        pending.fillAtOnce(unless: appState.menuBarManager.revealGate.needsMoveAuthorization(moving: targets)) { inverse(nil) }
        LayoutSectionMoveUndo.task {
            let executor = LayoutBatchMoveExecutor(appState: appState)
            let outcomes = await appState.menuBarManager.revealGate.withMoveAuthorization(moving: targets) {
                var outcomes = [LayoutBatchMoveOutcome]()
                for move in moves {
                    await outcomes.append(run(move) { await executor.run($0) })
                }
                return outcomes
            }
            guard let outcomes else { return pending.discard() }
            if let refusal = refusal(for: outcomes) {
                appState.layoutFeedback.post(refusal)
            }
            let moved = Set(outcomes.flatMap(movedItemIDs))
            guard !moved.isEmpty else { return pending.discard() }
            pending.fill { inverse(moved) }
        }
    }

    /// The items a step's outcome moved: none unless it's `records`.
    static nonisolated func movedItemIDs(_ outcome: LayoutBatchMoveOutcome) -> [String] {
        if case let .moved(plan) = outcome { plan.itemIDs } else { [] }
    }

    private static func admits(_ moves: [LayoutBatchMove], appState: AppState) -> Bool {
        guard let refusal = preflightRefusal(for: moves, in: LayoutBatchMoveExecutor.snapshot(appState: appState)) else { return true }
        appState.layoutFeedback.post(refusal)
        return false
    }

    /// Checks the entire restore before any unit runs. A returning unit can anchor one of the later units.
    static nonisolated func preflightRefusal(
        for moves: [LayoutBatchMove], in snapshot: LayoutBatchMoveSnapshot
    ) -> LayoutBarFeedbackCenter.Refusal? {
        var projected = snapshot
        for move in moves {
            var result = move.plan(in: projected)
            if case .failure(.unknownAnchor) = result {
                result = LayoutBatchMove(itemIDs: move.itemIDs, section: move.section, placement: .end).plan(in: projected)
            }
            switch result {
            case let .success(plan): projected = projected.applying(plan)
            case .failure(.spacerVisibleOnly): return LayoutBarFeedbackCenter.spacerVisibleOnly(in: move.section)
            case let .failure(error): return refusal(for: [.refused(error)])
            }
        }
        return nil
    }

    /// One step of an undo or redo. When the neighbour an item goes back after has quit or moved,
    /// the item goes to the end of its old section instead.
    static func run(
        _ move: LayoutBatchMove,
        using execute: (LayoutBatchMove) async -> LayoutBatchMoveOutcome
    ) async -> LayoutBatchMoveOutcome {
        let outcome = await execute(move)
        guard case .refused(.unknownAnchor) = outcome else { return outcome }
        return await execute(LayoutBatchMove(itemIDs: move.itemIDs, section: move.section, placement: .end))
    }

    /// What the pane says when part of an undo or redo was refused; nil when every step went through.
    static nonisolated func refusal(for outcomes: [LayoutBatchMoveOutcome]) -> LayoutBarFeedbackCenter.Refusal? {
        let wasRefused = outcomes.contains { outcome in
            if case .refused = outcome {
                true
            } else {
                false
            }
        }
        guard wasRefused else { return nil }
        return LayoutBarFeedbackCenter.Refusal(
            title: String(
                localized: "Some items couldn’t be moved back",
                comment: "Title shown when undoing or redoing a move of several Layout items was partly refused"
            ),
            message: String(
                localized: "An item has quit or changed since the move, so it stayed where it is.",
                comment: "Explanation shown when undoing or redoing a move of several Layout items was partly refused"
            )
        )
    }

    /// Only a move that happened gets an undo step; a refused or unchanged one leaves none.
    static nonisolated func records(_ outcome: LayoutBatchMoveOutcome?) -> Bool {
        if case .moved = outcome {
            true
        } else {
            false
        }
    }

    static nonisolated func actionName(count: Int) -> String {
        String(localized: "Move \(count) Items", comment: "Undo menu action name for moving several selected menu bar items")
    }
}

private extension LayoutBatchMove {
    /// This move with only the items in kept, or all of them when kept is nil; nil when none is left.
    func keeping(_ kept: Set<String>?) -> LayoutBatchMove? {
        guard let kept else { return self }
        let items = itemIDs.filter(kept.contains)
        return items.isEmpty ? nil : LayoutBatchMove(itemIDs: items, section: section, placement: placement)
    }
}
