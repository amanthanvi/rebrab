//
//  MenuBarManager+Swap.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel
import SwiftUI
import ThawUI

extension MenuBarManager {
    /// Whether Visible and Hidden are traded now; persisted (SwapController).
    var isSwapped: Bool {
        swap.isSwapped
    }

    /// Whether a swap is landing or a swap back is writing.
    var isSwapInFlight: Bool {
        swap.isBusy
    }

    /// A layout apply is starting (a profile, a reset, a restore, Rebuild): swap work in flight stops. The memory stays
    /// until that apply's own layout commits (clearSwapState), so one that refuses leaves the swap as it was. Returns
    /// whether swap work was in flight.
    @discardableResult
    func stopSwap() -> Bool {
        swap.stop()
    }

    /// A profile, a reset or a restore committed its own layout, which reassigns every item: the swap is over.
    func clearSwapState() {
        swap.clear()
    }

    /// Trades Visible and Hidden with each group's order kept and Always Hidden untouched; again to undo (SwapController).
    /// - Returns: Whether it started; refusals show on screen and accepted swaps announce their outcome.
    @discardableResult
    func toggleSwap(
        authorization: RevealGate.SwapAuthorization,
        appState given: AppState? = nil,
        makeEnvironment: (@MainActor (AppState, MenuBarManager, RevealGate.SwapAuthorization) -> SwapEnvironment)? = nil
    ) -> Bool {
        guard let appState = given ?? appState, sectionController.isOperational else {
            RebrabHUD.show(symbol: "arrow.left.arrow.right", text: "\(SwapController.notReadyText)")
            return false
        }
        guard let hidden = section(withName: .hidden), hidden.isEnabled else {
            RebrabHUD.show(symbol: "arrow.left.arrow.right", text: "Turn on Hidden to swap")
            return false
        }
        let env = makeEnvironment?(appState, self, authorization)
            ?? .live(appState: appState, manager: self, authorization: authorization)
        return swap.toggle(env)
    }

    /// Reset Settings, Restore Original Layout and Rebuild: a swapped bar is traded back, with no order write, then the swap is
    /// cleared once the record reads back as traded (SwapController.tradeBackAndClear). While the controller is inert
    /// (Reduced Mode, or before setup) nothing can be traded, so a saved swap is kept rather than cleared over a swapped
    /// record. Recovery isn't held to the reveal lock (`forRecovery`).
    /// - Parameters:
    ///   - appState: the app state, from a caller that holds it (before setup this manager has none).
    ///   - hold: the caller's own turn of the lane (Rebuild's, wringer 03#6), which the trade back runs in rather than
    ///     waiting for the lane again.
    /// - Returns: `done` once no swap is left; otherwise the swap was kept, and why.
    @discardableResult
    func tradeSwapBack(appState given: AppState? = nil, holding hold: RepairLane.Hold? = nil) async -> SwapBackResult {
        guard let appState = given ?? appState, sectionController.isOperational else {
            return swap.hasSavedSwap ? .keptForLater : .done
        }
        return await swap.tradeBackAndClear(.live(appState: appState, manager: self, forRecovery: true, holding: hold))
    }

    static nonisolated func sectionMap(for order: [String: [String]]) -> [String: String] {
        var map = [String: String]()
        for (sectionKey, identifiers) in order {
            for identifier in identifiers {
                map[identifier] = sectionKey
            }
        }
        return map
    }

    /// Preserve each group's sequence; unhideable items stay after the arriving Visible group because macOS pins them right.
    static nonisolated func transmutedOrder(
        _ order: [String: [String]],
        canHide: (String) -> Bool
    ) -> [String: [String]] {
        let visibleKey = MenuBarSectionName.visible.rawValue
        let hiddenKey = MenuBarSectionName.hidden.rawValue
        let visible = order[visibleKey] ?? []
        let hidden = order[hiddenKey] ?? []
        var result = order
        result[visibleKey] = hidden + visible.filter { !canHide($0) }
        result[hiddenKey] = visible.filter(canHide)
        return result
    }
}
