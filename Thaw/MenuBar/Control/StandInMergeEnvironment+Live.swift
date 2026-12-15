//
//  StandInMergeEnvironment+Live.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

extension StandInMergeEnvironment {
    /// The live app's (#296): the shared bar observation, the app's guards, and the item manager's repair lane under the
    /// merge's own work and cause.
    static func live(appState: AppState) -> Self {
        Self(
            gates: { [weak appState] in
                guard let appState else { return StandInMerge.AppGates(layoutApplying: true) }
                let repairs = appState.itemManager.repairs
                return StandInMerge.AppGates(
                    layoutApplying: SwapEnvironment.layoutApplying(appState: appState),
                    swapInProgress: SwapMemory.load() != nil || appState.menuBarManager.swap.isBusy,
                    dragging: appState.isDraggingMenuBarItem || appState.hidEventManager.isDraggingMenuBarItem,
                    laneBusy: otherWorkRunning(repairs.ledger)
                )
            },
            enterLane: { [weak appState] in
                guard let repairs = appState?.itemManager.repairs else { return nil }
                repairs.request(.standInMerge, cause: .standInProven)
                guard let hold = await repairs.enter(.standInMerge) else { return nil }
                return { repairs.leave(hold) }
            }
        )
    }

    /// Whether repair work other than the merge itself is running. The merge's own run counts as the lane's, not as a
    /// guard: `commitStandInMerge` checks the guards again after it has entered the lane, when the ledger lists it.
    static func otherWorkRunning(_ ledger: RepairLedger) -> Bool {
        RepairOrchestrator.Work.allCases.contains { $0 != .standInMerge && ledger.isRunning($0) }
    }
}
