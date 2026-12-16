//
//  AppSectionControlContext.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics
import Foundation
import MenuBarControlCore
import MenuBarModel

/// The app's answers to the section controller: the listed items, the saved
/// order, menu-open checks, and the reveal passes the item manager runs.
@MainActor
final class AppSectionControlContext: SectionControlContext {
    private weak var appState: AppState?
    private let revealAttribution: RevealAttribution
    /// Layout's explanation when an edit couldn't move an unnamed item.
    private let unnamedRefusals: UnnamedItemRefusalRelay

    init(appState: AppState, revealAttribution: RevealAttribution) {
        self.appState = appState
        self.revealAttribution = revealAttribution
        unnamedRefusals = UnnamedItemRefusalRelay(feedback: appState.layoutFeedback) { [weak appState] in
            appState?.menuBarManager.revealGate
        }
        // The order table and Control Center's list name items the walk can't read from their apps.
        if MenuBarMechanism.shared.isLiveSystemAllowed {
            MenuBarItemAXProvider.tableListedSource.withLock { $0 = .live(.shared) }
        }
    }

    var liveItems: [MenuBarItem] {
        appState?.itemManager.managedItems ?? []
    }

    var savedSectionOrder: [String: [String]] {
        appState?.itemManager.savedSectionOrder ?? [:]
    }

    var lockedSections: Set<MenuBarSectionName> {
        appState?.menuBarManager.revealGate.lockedSections ?? []
    }

    var configuredRevealLocks: Set<MenuBarSectionName> {
        guard let gate = appState?.menuBarManager.revealGate else { return [] }
        return Set(MenuBarSectionName.allCases.filter(gate.settings.locks))
    }

    func isOpenedItem(_ key: String) -> Bool {
        appState?.menuBarManager.revealGate.isOpenedItem(key) ?? false
    }

    func isCaptureLeased(_ key: String) -> Bool {
        appState?.menuBarManager.revealGate.isCaptureLeased(key) ?? false
    }

    func allowsMove(_ keys: [String], to section: MenuBarSectionName) -> Bool {
        appState?.menuBarManager.revealGate.allowsMove(keys, to: section) ?? true
    }

    func presentationEnded(_ key: String, grantID: UInt64?) {
        if let controller = appState?.menuBarManager.sectionController as? RebrabSectionController,
           !controller.isEndingSession, controller.mayHaveTemporaryPosition, controller.presenting.isEmpty {
            ExplicitLayoutEdit.automaticTask { [weak appState] in
                await appState?.itemManager.restoreTemporaryPlacement()
            }
        }
        guard let grantID else { return }
        appState?.menuBarManager.revealGate.endItemGrant(key, id: grantID)
    }

    var isAnyRevealLockOn: Bool {
        appState?.menuBarManager.revealGate.isAnyLockOn ?? false
    }

    var tempShowInterval: TimeInterval {
        appState?.settings.tempShowInterval ?? 15
    }

    /// An item no longer listed, or listed with no process, has no known owner, so any open menu holds it.
    func isMenuOpen(forItem identifier: String) async -> Bool {
        guard let itemManager = appState?.itemManager else { return false }
        let key = MenuBarItemTag.canonicalPersistentIdentifier(identifier)
        let item = itemManager.managedItems.first { $0.canonicalIdentifier == key }
        guard let owners = Self.menuOwners(of: item) else {
            return await itemManager.menuOpenMonitor.isAnyMenuOpen()
        }
        return await itemManager.menuOpenMonitor.isMenuOpen(ownedBy: owners)
    }

    /// The processes whose open menu holds item, or nil when any open menu does: an item no longer listed, or one listed
    /// with no process (a concealed relaunch's copy, #231; a reused PID's, #263; a host's item whose process isn't its
    /// host's, #283), whose PID 0 owns no menu, so asking for it would read every menu as closed.
    nonisolated static func menuOwners(of item: MenuBarItem?) -> Set<pid_t>? {
        guard let item else { return nil }
        let owners = item.reactionPIDs.filter { $0 > 0 }
        return owners.isEmpty ? nil : owners
    }

    func hidingDidChange() {
        guard let appState else { return }
        appState.menuBarManager.updateControlItemStates()
        appState.itemManager.noteRestrictionChange()
        MenuBarPresentationProvider.spotlightInputsChanged()
    }

    /// Per-app's reveal switches apps back on and macOS places them; reveal repair leaves those alone.
    func revealWillStart(alreadyRevealed: Bool) {
        guard let menuBarManager = appState?.menuBarManager else { return }
        menuBarManager.nativeAppHidingExperiment.noteRevealStarting(
            hiddenBundleIDs: menuBarManager.nativeHiddenBundleIDs,
            alreadyRevealed: alreadyRevealed
        )
    }

    /// Thaw's closed controller called back mirrorSectionOrderNow after each commit; without it the
    /// item manager's saved order stays empty and a Layout reorder never reaches the bar.
    func orderDidCommit() {
        guard let appState else { return }
        appState.menuBarManager.revealGate.syncLayoutAssignment()
        if let protection = SpacerOrderProtection.current {
            appState.itemManager.protectSpacerSeats(protection.protectedIDs)
        }
        appState.itemManager.adoptControllerOrder(from: appState.menuBarManager.sectionController)
    }

    /// The presence (Layout's warning, the Rebrab Bar's listing) follows, on the next turn: the controller calls this
    /// while it answers.
    func nativeOverflowDidChange() {
        Task { @MainActor [weak appState] in
            guard let appState else { return }
            appState.nativeOverflowPresence.refresh(from: appState)
            if appState.settings.layout.enableMenuBarItemOverflow {
                appState.itemManager.scheduleOverflowRebalance(cause: .nativeOverflowChanged, reason: .externalChange, immediate: true)
            }
        }
    }

    func nativeOverflowWasReset() {
        guard let appState else { return }
        appState.itemManager.resetAutomaticOverflow()
        appState.nativeOverflowPresence.didResetEngine(displays: Set(NSScreen.screens.map(\.displayID)))
        nativeOverflowDidChange()
    }

    /// From cached state only: the settings, the attribution, the hold, the Rebrab Bar's window and the drag flag, with
    /// always-show read for the reveal's own display (#132 round 1, item 9).
    func revealRoomGates(on displayID: CGDirectDisplayID?) -> RevealRoomGates {
        guard let appState else { return RevealRoomGates() }
        return RevealRoomGates(
            setting: appState.settings.layout.revealRoom,
            revealIsPolicy: revealAttribution.isPolicyReveal,
            revealIsModuleHold: revealAttribution.isModuleHoldReveal,
            revealIsScroll: RevealCause.isScroll,
            hiddenAlwaysShown: displayID.map(appState.settings.displaySettings.alwaysShowHiddenItems) ?? false,
            rebrabBarShown: appState.menuBarManager.thawBarPanelIfCreated?.isVisible == true,
            dragging: appState.hidEventManager.isDraggingMenuBarItem,
            hiddenHeld: HeldSectionReveals.current?.isHeld == true,
            perAppChosen: appState.settings.layout.enableNativeAppHiding
        )
    }

    /// The item cache on displayID's bar, right of macOS's overflow button where the shared bar observation saw one there
    /// (BarObservation): what is left of it is folded (#132 round 1, item 8).
    func revealRoomRow(on displayID: CGDirectDisplayID) -> RevealRoomRow {
        // The cache holds one display's inventory: on another display there is no row, so no room (#132 r3).
        guard appState?.itemManager.itemDisplayID == displayID else { return RevealRoomRow() }
        let display = CGDisplayBounds(displayID)
        let button = BarObservation.shared.current?.snapshot?.items.first { item in
            item.kind == .overflowIndicator && display.contains(CGPoint(x: item.frame.midX, y: item.frame.midY))
        }
        return RevealRoomRow.make(items: liveItems, display: display, overflowButtonMaxX: button?.frame.maxX)
    }

    var isOrderApplyPending: Bool {
        guard let manager = appState?.itemManager else { return false }
        return manager.authoredVisibleOrderPendingPhysicalApply || manager.authoredVisibleOrderApply.isPending || manager.profileOrderHold != nil
    }

    func restoreOrder(revealing section: MenuBarSectionName) async {
        guard let itemManager = appState?.itemManager else { return }
        await RevealTurns.restoreOrder(revealing: section, cause: revealAttribution.reconcileCause, on: itemManager)
    }
}
