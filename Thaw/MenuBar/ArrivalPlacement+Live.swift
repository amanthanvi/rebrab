//
//  ArrivalPlacement+Live.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel

extension ArrivalPlacement.Environment {
    /// The live app's: Rebrab's controller's record, the item manager's marker and writers, the mechanism's stand-down.
    static func live(appState: AppState, controller: RebrabSectionController) -> Self {
        let items = appState.itemManager
        return Self(
            blocker: { [weak appState, weak controller] in ArrivalPlacement.blocker(appState, controller) },
            layoutApplying: { [weak appState] in appState.map(SwapEnvironment.layoutApplying(appState:)) ?? false },
            swapBusy: { [weak appState] in appState?.menuBarManager.swap.isBusy ?? false },
            isListed: { [weak items] identifier in
                let canonical = MenuBarItemTag.canonicalPersistentIdentifier(identifier)
                return items?.managedItems.contains { $0.canonicalIdentifier == canonical } ?? false
            },
            hasKey: { [weak items] identifier in
                guard let items else { return false }
                return await NewIconSectionFollower.tableKey(in: items)(identifier) != nil
            },
            assignedSection: { [weak controller] in controller?.authoredSection(for: $0) },
            markerIndex: { [weak items] section, identifiers in
                guard let items else { return nil }
                let marker = items.newItemsPlacement
                return ArrivalPlacement.userSetMarkerIndex(
                    marker,
                    markerSection: items.sectionName(for: marker.sectionKey),
                    newItemsSection: items.effectiveNewItemsSection,
                    in: section,
                    among: identifiers
                )
            },
            markerBeside: { [weak items] section in
                guard let items else { return nil }
                let marker = items.newItemsPlacement
                return ArrivalPlacement.userSetMarkerAnchor(
                    marker,
                    markerSection: items.sectionName(for: marker.sectionKey),
                    newItemsSection: items.effectiveNewItemsSection,
                    in: section
                )
            },
            commit: { [weak controller] identifier, section, index in controller?.commitArrival(identifier, in: section, markerIndex: index) },
            uncommit: { [weak controller] in controller?.uncommitArrival($0) },
            userOrdered: { [weak items] in items?.userOrderedVisible(since: $0) ?? true },
            writeVisible: { [weak appState, weak controller] canonical, beside, started in
                guard let appState, let controller else { return SwapLanding(confirmed: false) }
                return await ArrivalPlacement.writeVisible(canonical, beside: beside, on: .live(appState: appState, controller: controller, since: started))
            },
            writeConcealed: { [weak items] in await items?.writeConcealedOrderNow(in: $0) ?? false },
            name: { [weak items] identifier in
                let canonical = MenuBarItemTag.canonicalPersistentIdentifier(identifier)
                return items?.managedItems.first { $0.canonicalIdentifier == canonical }.map(MenuBarItemDisplayName.displayName(for:)) ?? identifier
            },
            post: { MechanismPositionStore.refusalCenter.post(name: MechanismPositionStore.unnamedItemRefused, object: $0) }
        )
    }
}

extension ArrivalPlacement.VisibleBar {
    /// The live bar's: a user edit's lane, a fresh walk, Rebrab's controller's sections, the explicit edit's store, the item
    /// manager's nudge and every gate.
    static func live(appState: AppState, controller: RebrabSectionController, since started: ContinuousClock.Instant) -> Self {
        let items = appState.itemManager
        return Self(
            enter: { [weak items] in await items?.repairs.enterForUserEdit() },
            leave: { [weak items] in items?.repairs.leave($0) },
            read: { await MenuBarItem.getMenuBarItems(option: .activeSpace) },
            freshWalk: { await SettledEdit.freshWalk(for: $0)() },
            inVisible: { [weak controller] in controller?.section(for: $0) == .visible },
            display: { [weak items] in items?.itemDisplayID.map(CGDisplayBounds) },
            store: { MenuBarPositionStoreProvider.forLayoutEdit },
            // Asked inside the explicit edit, where forLayoutEdit is the live store. The shared observation reads the bar off
            // the main actor and seeds that store's bar read, so the look's own read is the cache's.
            readiness: { icon, anchor, peers in
                _ = await BarObservation.shared.reading(maxAge: .milliseconds(300))
                return (MenuBarPositionStoreProvider.forLayoutEdit.base as? MechanismPositionStore)?
                    .arrivalReadiness(of: icon, anchor: anchor, peers: peers) ?? .unknown
            },
            noteWrite: { [weak items] in _ = items?.moveCircuitBreaker.note(.storeWrite) },
            // As every write path nudges MenuBarAgent once a write lands (MenuBarItemManager+Moving).
            didWrite: { [weak items, weak controller] in
                guard let items else { return false }
                controller?.notePreferredPositionsSelfWrite()
                items.moveActivity.noteMoveOperation()
                return items.requestMenuBarAgentPositionRefresh()
            },
            userOrdered: { [weak items] in items?.userOrderedVisible(since: started) ?? true },
            stopped: { [weak appState] in
                guard let appState else { return true }
                return appState.menuBarManager.swap.isBusy || SwapEnvironment.layoutApplying(appState: appState)
            },
            refusal: { [weak appState, weak controller] in
                guard let appState, let controller else { return "Rebrab's section controller has changed" }
                let items = appState.itemManager
                return ArrivalPlacement.visibleGate(
                    blocker: ArrivalPlacement.blocker(appState, controller),
                    revealed: controller.revealedSection,
                    roomMade: !controller.roomConcealedIdentifiers.isEmpty,
                    agentRestarting: MenuBarControlSession.shared.restartTask != nil,
                    barDrawn: HiddenBarGate.isBarDrawn(MenuBarMechanism.shared) != false,
                    agentIgnoresPositions: items.menuBarAgentIgnoresPreferredPositions,
                    nudgeHeld: appState.menuBarManager.barSettling.hold(for: .agentNudge) != nil,
                    screenLocked: items.refuseMenuBarMutationWhileScreenLocked("a New Items placement")
                )
            }
        )
    }
}

extension ArrivalPlacement {
    /// The live app's blocker: the app's controller isn't controller any more, or blocker's.
    static func blocker(_ appState: AppState?, _ controller: RebrabSectionController?) -> String? {
        guard let appState, let controller, appState.menuBarManager.sectionController === controller else {
            return "Rebrab's section controller has changed"
        }
        // Before the Visible fallback moves anything on the bar (#474, N4).
        if controller.isLayoutHeld { return "the saved layout can't be read" }
        return blocker(
            standDownReason: MenuBarMechanism.shared.standDownReason,
            arrangementIsManual: appState.itemManager.arrangementIsManual,
            breakerIsOpen: appState.itemManager.moveCircuitBreaker.isOpen
        )
    }

    /// Why no placement may run, or nil (#152 round 1, items 3, 5 and 8).
    nonisolated static func blocker(standDownReason: String?, arrangementIsManual: Bool, breakerIsOpen: Bool) -> String? {
        if let standDownReason { return "Rebrab is stood down (\(standDownReason))" }
        if arrangementIsManual { return "Manual leaves the bar to the user, and the record follows the bar there" }
        if breakerIsOpen { return "the move breaker is open" }
        return nil
    }
}

extension RebrabSectionController {
    /// MB-SEC-041: identifier at markerIndex among the section's other items, in the record an explicit edit starts from
    /// (adoptListed), so a ⌘-drag the mirror hasn't taken yet stands. Nil when there is no marker the user set there, or
    /// the reveal lock refuses it; a commit that finds the icon at the marker already changes nothing and still counts.
    func commitArrival(_ identifier: String, in section: MenuBarSectionName, markerIndex: ([String]) -> Int?) -> ArrivalPlacement.Commit? {
        // An explicit commit commits the order Layout lists even when its edit changes nothing: no marker, no commit.
        guard markerIndex(NewIconArrivals.others(than: identifier, in: record.members(of: section))) != nil else { return nil }
        var committed: ArrivalPlacement.Commit?
        commit(reapply: true, explicit: true) { record in
            let before = record.members(of: section)
            let others = NewIconArrivals.others(than: identifier, in: before)
            guard let index = markerIndex(others) else { return false }
            let order = NewIconArrivals.order(placing: identifier, among: others, at: index)
            guard context?.allowsMove(order, to: section) ?? true else { return false }
            let changed = record.setOrder(order, for: section)
            committed = ArrivalPlacement.Commit(section: section, before: before, after: record.members(of: section), identifier: identifier)
            return changed
        }
        return committed
    }

    /// Moves the icon back where it was before a placement, while it is still where the placement put it, whatever else
    /// has changed in the order since (ArrivalPlacement.takingBack). Not the user's edit.
    func uncommitArrival(_ placed: ArrivalPlacement.Commit) {
        commit(reapply: false) { record in
            guard let order = ArrivalPlacement.takingBack(placed, from: record.members(of: placed.section)) else { return false }
            return record.setOrder(order, for: placed.section)
        }
    }
}
