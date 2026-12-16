//
//  SectionControlContext.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel

/// What the section controller asks of the app. AppState's adapter answers in
/// the app; tests answer with a double.
@MainActor
protocol SectionControlContext: AnyObject {
    /// The items the app currently lists (drawn and retained).
    var liveItems: [MenuBarItem] { get }
    /// Thaw's saved section order, for seeding a first record.
    var savedSectionOrder: [String: [String]] { get }
    /// How long a temporarily shown item stays shown.
    var tempShowInterval: TimeInterval { get }
    func isMenuOpen(forItem identifier: String) async -> Bool
    /// After a reveal or hide changed what the bar draws.
    func hidingDidChange()
    /// Just before a reveal switches Per-app's apps back on, while they still read as hidden.
    func revealWillStart(alreadyRevealed: Bool)
    /// Puts a revealed section back in its saved order.
    func restoreOrder(revealing section: MenuBarSectionName) async
    /// After the record changed: the item manager takes the committed order as its own saved order,
    /// which is what a Layout edit then applies to the bar.
    func orderDidCommit()
    /// The sections behind the reveal lock (MB-SEC-056). The plan never shows them, whatever asked.
    var lockedSections: Set<MenuBarSectionName> { get }
    /// Which sections still need protection after a temporary grant expires.
    var configuredRevealLocks: Set<MenuBarSectionName> { get }
    /// Whether an item (a record key) of a locked section was opened on its own after Touch ID or the password.
    func isOpenedItem(_ key: String) -> Bool
    /// Whether the one capture lease lets the plan show an item (a record key) its host's own Unlock opens (#499).
    func isCaptureLeased(_ key: String) -> Bool
    /// Ends only the explicit grant ID associated with the temporary presentation that closed (MB-SEC-056).
    /// A `nil` grant ID indicates a grantless presentation and must never revoke another open's grant.
    func presentationEnded(_ key: String, grantID: UInt64?)
    /// Inside an assignment commit: whether moving keys to section takes none out of a locked section (MB-SEC-056).
    func allowsMove(_ keys: [String], to section: MenuBarSectionName) -> Bool
    /// Whether any reveal lock is switched on, granted or not, for the Clock bridge's fixed end (MB-SEC-056).
    var isAnyRevealLockOn: Bool { get }
    /// After the section controller's report of macOS's overflow changed on a display, or a pending change was
    /// rechecked: the presence follows (M2 S3).
    func nativeOverflowDidChange()
    /// After the section controller dropped what it kept of macOS's overflow (a stand-down, a display change, a
    /// MenuBarAgent restart): what was derived from it is dropped too.
    func nativeOverflowWasReset()
    /// Whether the item manager is still applying an explicit Layout order to the bar: the apply is scheduled or running, or a
    /// profile's order is held. Layout lists the authored order while it is.
    var isOrderApplyPending: Bool { get }
    /// What a reveal's room depends on, for the reveal's display, read when a plan is made, from cached state only
    /// (RebrabSectionController+RevealRoom).
    func revealRoomGates(on displayID: CGDirectDisplayID?) -> RevealRoomGates
    /// The items drawn on displayID's bar, left to right, from cached geometry: what room is estimated and ordered from.
    func revealRoomRow(on displayID: CGDirectDisplayID) -> RevealRoomRow
}

extension SectionControlContext {
    var lockedSections: Set<MenuBarSectionName> {
        []
    }

    var configuredRevealLocks: Set<MenuBarSectionName> { lockedSections }

    func isOpenedItem(_: String) -> Bool {
        false
    }

    func isCaptureLeased(_: String) -> Bool {
        false
    }

    func presentationEnded(_: String, grantID _: UInt64?) { /* No lock without the app. */ }

    func allowsMove(_: [String], to _: MenuBarSectionName) -> Bool { true }

    var isAnyRevealLockOn: Bool { false }

    func nativeOverflowDidChange() { /* Nothing follows by default. */ }
    func nativeOverflowWasReset() { /* Nothing follows by default. */ }
    var isOrderApplyPending: Bool { false }
    func revealRoomGates(on _: CGDirectDisplayID?) -> RevealRoomGates { RevealRoomGates() }
    func revealRoomRow(on _: CGDirectDisplayID) -> RevealRoomRow { RevealRoomRow() }
}

nonisolated enum HidingApplyOutcome: Equatable {
    case applied(HidingPlan)
    case failed
    case superseded
}

/// The hiding backend the controller drives. MenuBarMechanism in the app.
@MainActor
protocol SectionHiding: AnyObject {
    /// Why nothing can be hidden right now, or nil.
    var unavailableReason: String? { get }
    var isPerApp: Bool { get }
    /// A stop retires all requests already queued, including a pass waiting for replay.
    var hidingStopGeneration: UInt64 { get }
    /// Whether macOS is currently preventing ordinary Clock activation.
    func requiresClockBridge(for plan: HidingPlan) -> Bool
    /// Makes the bar match the plan, or asks the controller to recompute a superseded plan.
    func apply(_ plan: HidingPlan, presenting: Set<String>) async -> HidingApplyOutcome
    var perAppHidden: Set<String> { get }
    var perAppUntracked: Set<String> { get }
    var perAppChangedExternally: Set<String> { get }
    /// The user put an item of these apps in a hidden section: an app left
    /// alone after a System Settings change may be hidden again.
    func userWantsHidden(_ bundleIDs: Set<String>)
    /// Drops what hides items now (Standard: the assertion), for a plan in force that must not stay: room a reveal made
    /// after the reveal ended, when the plan without it failed to install.
    func dropHiding()
}

extension SectionHiding {
    var hidingStopGeneration: UInt64 { 0 }
    func requiresClockBridge(for plan: HidingPlan) -> Bool { !plan.isEmpty }
    func dropHiding() { /* A backend with nothing to drop. */ }
}

/// The retained snapshots, saved so concealed items are listed after a relaunch. Only the section controller reads and
/// saves them (RebrabSectionController+RetainedStore), so every save carries what this build can't read and honors a
/// refusal (#460).
enum RetainedSnapshots {
    nonisolated static let defaultsKey = "RebrabRetainedItemSnapshots"
}

extension RebrabSectionController: StandInSectionControlling {}

/// A section controller whose hiding lands asynchronously, which a caller
/// about to press a revealed item waits for.
@MainActor
protocol HidingApplying: AnyObject {
    /// Returns once the hiding backend has applied the current state.
    func applyNow() async
    /// The ticket for the applies requested so far, and a bounded wait for them that requests no more (#520).
    func applyTicket() -> Int
    func waitForApply(through ticket: Int, within limit: Duration) async -> Bool
}

extension RebrabSectionController: HidingApplying {}
