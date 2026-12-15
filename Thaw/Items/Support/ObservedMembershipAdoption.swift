//
//  ObservedMembershipAdoption.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// Commits the assignments read after a native drag and reports any spacer the section cannot take.
///
/// A move out of a locked section is recorded only for an item the user's own ⌘-drag grabbed while that section was
/// unlocked: its grab's proof (`DragMembershipBaseline.unlockProofs`) gets a capability for it and the keys it strands,
/// still good after a benign rehide, ended by a hard relock, a new lock or the grant's deadline (MB-SEC-056, wringer
/// 01#7). Anything else crossing out of a locked section, and a mode switch's or launch's read, is refused by the commit.
@MainActor
enum ObservedMembershipAdoption {
    static func commit(
        _ moves: [(section: MenuBarSectionName, items: [MenuBarItem])],
        reason: String,
        afterUserDrag: Bool,
        appState: AppState,
        showRefusal: (LayoutBarFeedbackCenter.Refusal) -> Void = {
            RebrabHUD.show(symbol: "exclamationmark.triangle", text: "\($0.message)")
        }
    ) {
        if let controller = appState.menuBarManager.sectionController as? RebrabSectionController, controller.isLayoutHeld {
            // Nothing is saved over a layout this build can't read (#474). Only a person's own drag hears why, once a
            // launch; a launch's or a mode switch's read refuses quietly.
            MenuBarItemManager.diagLog.info("observed membership: not recorded, the saved layout can't be read")
            if afterUserDrag, controller.takeHeldHUDTurn() {
                showRefusal(.init(title: HeldLayoutText.pill(newer: controller.recordHold?.newerVersion == true), message: HeldLayoutText.hud))
            }
            return
        }
        let proofs = afterUserDrag ? appState.itemManager.dragMembership.unlockProofs : [:]
        let grabs = moves.flatMap { section, items in
            items.compactMap { item in proofs[item.tag].map { (identifier: item.uniqueIdentifier, section: section, proof: $0) } }
        }
        appState.menuBarManager.revealGate.withDragAdoptionCapability(grabs) {
            commitMoves(moves, afterUserDrag: afterUserDrag, appState: appState, showRefusal: showRefusal)
        }
    }

    private static func commitMoves(
        _ moves: [(section: MenuBarSectionName, items: [MenuBarItem])],
        afterUserDrag: Bool,
        appState: AppState,
        showRefusal: (LayoutBarFeedbackCenter.Refusal) -> Void
    ) {
        for (section, items) in moves {
            // Counts only: item names stay out of the public log (#420).
            MenuBarItemManager.diagLog.info(
                "observed membership (\(afterUserDrag ? "after a drag" : "read")): \(items.count) item(s) sit in \(section.logString) on the bar"
            )
            if afterUserDrag, let refusal = LayoutBarFeedbackCenter.spacerRefusal(for: items, to: section) {
                showRefusal(refusal)
            }
            _ = appState.menuBarManager.setSection(section, items: items)
        }
    }
}
