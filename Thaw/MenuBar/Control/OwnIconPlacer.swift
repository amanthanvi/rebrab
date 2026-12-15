//
//  OwnIconPlacer.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Observation

/// Brings Rebrab's own icon onto a full notched bar (ADR 0014, M1 notes).
///
/// The item manager reports its icon missing when macOS has put it in the
/// overflow (or not drawn it). Then the store's ownIconPlacement writes only
/// Rebrab's own keys. Once at launch, and again only after the icon was seen
/// on the bar and went back into the overflow, so it never loops.
@MainActor
final class OwnIconPlacer {
    private static let diagLog = DiagLog(category: "OwnIconPlacer")
    private var task: Task<Void, Never>?
    private var isArmed = true

    func start(itemManager: MenuBarItemManager) {
        task?.cancel()
        task = Task { @MainActor [weak self, weak itemManager] in
            guard let itemManager else { return }
            for await missing in Observations({ itemManager.areControlItemsMissing }) {
                guard let self else { return }
                if Self.shouldPlace(missing: missing, armed: &isArmed) {
                    await place(itemManager: itemManager)
                }
            }
        }
    }

    /// One placement per stay in the overflow: seeing the icon on the bar re-arms.
    nonisolated static func shouldPlace(missing: Bool, armed: inout Bool) -> Bool {
        guard missing else {
            armed = true
            return false
        }
        guard armed else { return false }
        armed = false
        return true
    }

    private func place(itemManager: MenuBarItemManager) async {
        let store = MenuBarPositionStoreProvider.current
        guard let values = store.ownIconPlacement(), !values.isEmpty else {
            Self.diagLog.info("Rebrab's icon is not on the bar, but there is no slot for it next to the overflow")
            return
        }
        let written = await itemManager.repairs.writeNow(.structuralNormalization, cause: .structuralDriftObserved) { permit in
            store.patchPositions(values, permit: permit)
        } ?? []
        Self.diagLog.info("Rebrab's icon was in macOS's overflow; placed its own keys \(values) (written: \(written))")
    }
}
