//
//  MenuBarItemManager+RebrabRules.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel
import os

/// Thaw item-manager paths that Rebrab's section controller replaces (ADR 0014, M1).
///
/// Under Rebrab's controller a section is an assignment, not a stretch of the bar between two
/// dividers. A reading of an item's position against the dividers changes an assignment in one
/// place only: a ⌘-drag the user makes, read by where the grabbed item was dropped.
extension MenuBarItemManager {
    /// The section controller these rules read: the app's, or one a test supplies (RulesController).
    var rulesController: (any MenuBarSectionControlling)? {
        RulesController.override?.controller ?? appState?.menuBarManager.sectionController
    }

    /// Which installation `rulesController` is (#488): the manager's, or a test's override. Nil exactly when it is nil.
    var rulesControllerInstallation: ControllerInstallation? {
        if let override = RulesController.override { return .override(override.serial) }
        return appState.map { .manager($0.menuBarManager.sectionControllerGeneration) }
    }

    /// Thaw's relocation of "new" icons that macOS put left of its control items is off under Rebrab's
    /// controller. On macOS 27 an icon macOS pushes into its overflow can be listed under a new identity
    /// (Item-0 instead of its title), so this path took the user's existing icons for new ones and filed
    /// them in Hidden (M1 gate). NewIconSectionFollower is the one path for new icons, with its baseline
    /// and order-table rule; sections are assignments, so nothing needs moving back across a divider.
    static func relocatesNewLeftmostItems(under controller: (any MenuBarSectionControlling)?) -> Bool {
        !isRebrab(controller)
    }

    /// Whether Manual arrangement's adoption reads sections off the bar without a drag (at launch, and on
    /// the switch to Manual). Off under Rebrab's controller: it would file every unassigned item past the
    /// Hidden divider's weight in Hidden and hide its app, including icons the user sees in Visible.
    static func adoptsPositionalMembership(under controller: (any MenuBarSectionControlling)?) -> Bool {
        !isRebrab(controller)
    }

    /// Whether a ⌘-drag is read by the side of the divider the grabbed item was dropped on, rather than by
    /// whether its weight crossed a divider since the drag began (ObservedMembership.dropMoves).
    static func readsDragsByDropSide(under controller: (any MenuBarSectionControlling)?) -> Bool {
        isRebrab(controller)
    }

    /// Whether the strand repair (an item whose weight sits across a divider from its section) runs, after a
    /// hiding change and on reveal. Off under Rebrab's controller: no item is stranded when sections are
    /// assignments.
    static func repairsStrandsAcrossDividers(under controller: (any MenuBarSectionControlling)?) -> Bool {
        !isRebrab(controller)
    }

    /// Whether a move from search or an item's menu is judged by the item's weight against the dividers.
    /// Under Rebrab's controller the assignment alone says where the item went.
    static func judgesMoveLandingByPosition(under controller: (any MenuBarSectionControlling)?) -> Bool {
        !isRebrab(controller)
    }

    /// Whether a section move (Layout, or Move to in an item's menu) first writes the item's key across the
    /// divider into the new section's band. Off under Rebrab's controller: hiding follows the assignment, so the
    /// move changes the assignment only and the item keeps its place on the bar. Seated, an item sent to Hidden
    /// went past every icon, into macOS's overflow on a full bar (M1 gate).
    static func seatsItemsForSectionTransition(under controller: (any MenuBarSectionControlling)?) -> Bool {
        !isRebrab(controller)
    }

    /// Whether an explicit edit writes a concealed section's order at edit time, whatever the arrangement mode.
    /// Under Rebrab's controller Standard never draws a concealed section, so no reveal would carry it there.
    static func writesConcealedOrderAtEditTime(under controller: (any MenuBarSectionControlling)?) -> Bool {
        isRebrab(controller)
    }

    /// Whether a new app's icon is moved to the New Items slot by Thaw's path (moveToNewItemsSlot). Off under Rebrab's
    /// controller, where that automatic path would write a user's key. There a new app's first icon goes to a marker the
    /// user set through ArrivalPlacement instead (MB-SEC-041), as the user's edit that writes the icon's key alone, and is an
    /// assignment only otherwise.
    static func placesNewItemsInSlot(under controller: (any MenuBarSectionControlling)?) -> Bool {
        !isRebrab(controller)
    }

    private static func isRebrab(_ controller: (any MenuBarSectionControlling)?) -> Bool {
        controller is RebrabSectionController
    }
}

/// A section controller for the item manager's Rebrab rules in tests, where no app state is set up, and the overflow
/// presence an unchanged scan refreshes (refreshOverflowAnswer).
nonisolated enum RulesController {
    /// Holds the controller and the presence; only read on the main actor.
    struct Box: @unchecked Sendable {
        let controller: any MenuBarSectionControlling
        var presence: NativeOverflowPresence?
        /// Each Box is an installation of its own, even around a controller another Box held (#488).
        let serial: UInt64

        init(controller: any MenuBarSectionControlling, presence: NativeOverflowPresence? = nil) {
            self.controller = controller
            self.presence = presence
            serial = Self.serials.withLock { $0 &+= 1; return $0 }
        }

        private static let serials = OSAllocatedUnfairLock(initialState: UInt64(0))
    }

    @TaskLocal static var override: Box?
}

/// Which installation a rules controller is (#488), never its address, which a later controller can reuse once the old one
/// is freed. Tagged by source: the manager's generation and an override's serial are counted apart, so one never equals
/// the other.
nonisolated enum ControllerInstallation: Equatable, Sendable {
    /// `MenuBarManager.sectionControllerGeneration`.
    case manager(UInt64)
    /// A test's `RulesController.Box`.
    case override(UInt64)
}
