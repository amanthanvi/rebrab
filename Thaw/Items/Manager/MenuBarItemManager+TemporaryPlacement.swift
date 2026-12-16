//
//  MenuBarItemManager+TemporaryPlacement.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarControl
import MenuBarControlCore
import MenuBarModel

extension MenuBarItemManager {
    /// A presentation never edits the section record. A successful move belongs only
    /// to the open menu and is undone when the last overlapping presentation ends.
    func placeTemporaryItem(
        _ item: MenuBarItem, controller: RebrabSectionController, token: UInt64, authorization: PressAuthorization
    ) async {
        guard let edge = presentationEdge(for: item, controller: controller, token: token),
              authorization.isStillAuthorized, repairs.isLaneIdle,
              let observation = await BarObservation.shared.refresh(), let table = observation.table,
              let snapshot = observation.snapshot, repairs.isLaneIdle,
              let move = try? await repairs.beginMove()
        else { return }
        defer { repairs.endMove(move) }
        guard move.ownsLane else { return }

        let store = MenuBarPositionStoreProvider.current
        guard observation.generation == BarObservation.shared.generation,
              presentationEdge(for: item, controller: controller, token: token) == edge,
              let writer = store.base as? MechanismPositionStore,
              let key = writer.resolve(item, in: table, peers: managedItems, snapshot: snapshot),
              let position = TemporaryPosition(
                  key: key,
                  edge: edge,
                  table: table,
                  identifier: item.canonicalIdentifier,
                  drawn: ItemResolver.resolve(snapshot, table: table).presentKeys
              )
        else { return }
        // A failed read-back can leave a journaled write too.
        controller.mayHaveTemporaryPosition = true
        if store.present(.open(position), authorization: authorization, permit: StoreWritePermit(move.hold)) {
            commitPreferredPositionWrite(controller: controller)
        }
    }

    private func presentationEdge(for item: MenuBarItem, controller: RebrabSectionController, token: UInt64) -> Placement? {
        guard let appState, appState.settings.thawBar.openHiddenItemsInMenuBar,
              appState.settings.thawBar.temporaryItemPlacement != .original,
              controller === appState.menuBarManager.sectionController, !controller.isEndingSession,
              controller.isHidingAvailable, controller.recordHold == nil, !screenLockTransitions.isLocked,
              controller.authoredSection(for: item.uniqueIdentifier) != .visible,
              controller.presenting == [item.canonicalIdentifier], controller.unlockedPresenting.contains(item.canonicalIdentifier),
              let owners = controller.activeTemporaryReveals[item.canonicalIdentifier], owners.count == 1, owners.first?.token == token,
              item.isUserActionable, !item.tag.isThawOwnedNamespace, !OrderWriteOrigin.isAppleOwned(item),
              !isFoldedTile(item), placementWriter != nil, !menuBarAgentIgnoresPreferredPositions
        else { return nil }
        return appState.settings.thawBar.temporaryItemPlacement == .left ? .before : .after
    }

    /// Closing, launch recovery and resuming control use exactly the same guarded write.
    /// Read again under the lane and the mechanism lock in case a user edit came first.
    func restoreTemporaryPlacement() async {
        guard let controller = rulesController as? RebrabSectionController,
              controller.presenting.isEmpty,
              let journal = placementWriter?.mechanism.control.journal.peek(), let position = journal.pendingPosition,
              let writtenAt = journal.table.touched[position.name]?.writes.last?.at,
              let move = try? await repairs.beginMove()
        else { return }
        defer { repairs.endMove(move) }
        guard move.ownsLane else { return }

        guard controller === rulesController, controller.presenting.isEmpty, let writer = placementWriter else { return }
        let wasMoved = position.identifier.map { UserMoveLog.moved($0, since: writtenAt) } ?? false
        if MenuBarPositionStoreProvider.current.present(.close(position, movedByUser: wasMoved), permit: StoreWritePermit(move.hold)) {
            commitPreferredPositionWrite(controller: controller)
        }
        controller.mayHaveTemporaryPosition = writer.mechanism.control.journal.peek()?.pendingPosition != nil
    }

    private var placementWriter: MechanismPositionStore? {
        guard let appState, !Task.isCancelled, !appState.isDraggingMenuBarItem, !appState.hidEventManager.isDraggingMenuBarItem,
              appState.settings.layout.menuBarArrangementMode == .automatic, !isApplyingProfileLayout, !isResettingLayout,
              MenuBarControlSession.shared.activeExclusiveOperation == nil, MenuBarControlSession.restoring == 0,
              let writer = MenuBarPositionStoreProvider.current.base as? MechanismPositionStore,
              writer.mechanism.canWriteTable
        else { return nil }
        return writer
    }
}
