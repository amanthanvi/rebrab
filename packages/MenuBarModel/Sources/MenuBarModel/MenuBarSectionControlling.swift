//
//  MenuBarSectionControlling.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Combine
import CoreGraphics

/// On macOS 27, a held assertion suppresses Notification Center activation until concealment is lifted.
/// The bridge can lift concealment for the Clock alone or reveal the whole bar.
public enum ClockActivationBridgeScope: Sendable {
    /// Lift only the Clock's concealment, leaving other items parked.
    /// An already-visible Clock reports no change; callers should retry with global.
    case clockOnly

    /// Reveal all concealed items during the bridge.
    /// Some assertion states suppress even a visible Clock, requiring this fallback.
    case global
}

/// Shared interface for platform section controllers, keeping the app independent of concrete implementations.
/// Only the owning managers hold controllers directly.
@MainActor
public protocol MenuBarSectionControlling: HidingStateProviding {
    /// Stand-ins return false when this OS has no section engine.
    var isOperational: Bool { get }

    /// The section currently revealed, or nil when everything managed is
    /// concealed.
    var revealedSection: MenuBarSectionName? { get }

    /// Whether the platform can actually conceal items right now.
    var isHidingAvailable: Bool { get }

    /// Whether the platform's concealment restriction is currently in force.
    var isRestrictionApplied: Bool { get }

    /// The section item belongs to.
    func section(for item: MenuBarItem) -> MenuBarSectionName

    /// The section the item with identifier belongs to.
    func section(for identifier: String) -> MenuBarSectionName

    /// Whether section is currently concealed.
    func isSectionHidden(_ section: MenuBarSectionName) -> Bool

    /// Whether the system's own overflow is active on displayID, which
    /// changes what a capture of that display actually contains.
    func isNativeOverflowActive(on displayID: CGDirectDisplayID) -> Bool

    /// The screen rects of the system's own overflow control on displayID.
    func nativeOverflowControlBounds(on displayID: CGDirectDisplayID) -> [CGRect]

    /// Claims the next visible Clock click for a section reveal; returns false if unavailable.
    /// - Parameter scope: Try clockOnly to leave other items parked, then global if the scoped reveal changed nothing.
    func beginClockActivationBridge(scope: ClockActivationBridgeScope) -> Bool

    /// Releases a claim taken by beginClockActivationBridge(scope:).
    func endClockActivationBridge()

    /// The section identifier is authored into, independent of any temporary
    /// reveal currently in effect.
    func authoredSection(for identifier: String) -> MenuBarSectionName

    /// Records the identifiers parked in the system's own overflow, reporting
    /// whether the set changed.
    @discardableResult
    func setOverflowHiddenIdentifiers(_ identifiers: Set<String>) -> Bool

    /// Records the items parked in the system's own overflow, reporting
    /// whether the set changed.
    @discardableResult
    func setOverflowHiddenItems(_ items: [MenuBarItem]) -> Bool

    /// Authored-visible items parked in native overflow, as last recorded by the overflow setters and pruned by reassignment.
    /// Empty when nothing is ejected; presentation state, never persisted as a layout edit.
    var overflowHiddenIdentifiers: Set<String> { get }

    /// Replaces the whole assignment map.
    func resetAssignment(to assignment: [String: MenuBarSectionName])

    /// Applies a profile's section membership and per-section order.
    func applyProfileLayout(itemSectionMap: [String: String], itemOrder: [String: [String]])

    /// Reveals section.
    func show(
        _ section: MenuBarSectionName,
        reconcileBoundary: Bool,
        synchronizeOrder: Bool
    )

    /// Conceals whatever is revealed.
    func hideRevealedSections()

    /// Reveals a single concealed item until it is concealed again.
    func revealItemTemporarily(_ identifier: String)

    /// Reveals a single concealed item and returns a monotonic token owned by this open.
    func beginTemporaryItemReveal(_ identifier: String) -> UInt64

    /// Reveals a single concealed item associated with `grantID`, so ending this reveal
    /// only releases `grantID` and never revokes another open's grant on the same item.
    func beginTemporaryItemReveal(_ identifier: String, grantID: UInt64?) -> UInt64

    /// Schedules the re-concealment of a temporarily revealed item.
    func scheduleTemporaryItemConceal(_ identifier: String)

    /// Schedules re-concealment only if `token` still owns the current temporary reveal.
    func scheduleTemporaryItemConceal(_ identifier: String, token: UInt64)

    /// Sets the order of section from item identifiers.
    func setSectionOrder(_ identifiers: [String], for section: MenuBarSectionName)

    /// Commits a rendered lane's order, retaining assigned Hidden/Always Hidden
    /// members omitted from the lane. Membership changes use setSection.
    func setSectionOrder(from items: [MenuBarItem], for section: MenuBarSectionName)

    /// The per-section item order, keyed by section.
    var sectionItemOrder: [MenuBarSectionName: [String]] { get }

    /// Monotonic revision incremented whenever `section`'s membership or order changes.
    func sectionEditRevision(for section: MenuBarSectionName) -> UInt64

    /// Tags of the items the current assignment covers.
    var assignedSnapshotTags: Set<MenuBarItemTag> { get }

    /// Identifiers of items concealed right now, whatever concealed them.
    var effectivelyConcealedIdentifiers: Set<String> { get }

    /// Identifiers of Visible items a reveal's room conceals right now (Rebrab's RevealRoom): the repairs leave them alone.
    var roomConcealedIdentifiers: Set<String> { get }

    /// Whether a click on the clock should be bridged rather than delivered
    /// directly.
    var shouldBridgeClockActivation: Bool { get }

    /// Assigns a single item to section. Returns whether the record holds it in section after the call: false when the
    /// move was refused (the reveal lock) or no controller records it.
    @discardableResult
    func setSection(_ section: MenuBarSectionName, identifier: String) -> Bool

    /// Assigns item to section. Returns as `setSection(_:identifier:)`.
    @discardableResult
    func setSection(_ section: MenuBarSectionName, item: MenuBarItem) -> Bool

    /// Conceals a temporarily revealed item now.
    func concealTemporarilyRevealedItem(_ identifier: String)

    /// Conceals a temporarily revealed item only if `token` still owns the current temporary reveal.
    func endTemporaryItemReveal(_ identifier: String, token: UInt64)

    /// Transiently conceals a single currently-visible item until it is
    /// released, the mirror of revealItemTemporarily(_:).
    func concealItemTemporarily(_ identifier: String)

    /// Releases a transient conceal taken by concealItemTemporarily(_:).
    func revealTransientlyConcealedItem(_ identifier: String)

    /// Re-gathers grouped items that drifted apart.
    func regatherGroups()

    /// Before an explicit edit that is not a commit of its own (a group edit) applies the record: puts the record's order as
    /// Layout lists it, so the edit is made to what the user sees.
    func adoptListedOrder()

    /// Re-applies the restriction after a reflow, reporting whether it acted.
    @discardableResult
    func pulseRestrictionAfterReflow(liveItems: [MenuBarItem]) -> Bool

    /// Marks Thaw's preferred-position writes so the next observation is not treated as a user reorder.
    func notePreferredPositionsSelfWrite()

    /// Re-checks whether hiding is available, returning whether it changed.
    @discardableResult
    func refreshHidingAvailability() -> Bool

    /// Re-applies assignments; forceReapply marks a user show/hide transition.
    /// User toggles must bypass anti-flap suppression to restore the just-superseded configuration.
    func refresh(forceRestrictionPulse: Bool, forceReapply: Bool)

    /// Repairs group invariants, reporting what it had to change.
    @discardableResult
    func repairGroupInvariantIfNeeded() -> MenuBarItemGroupPolicy.CanonicalizationReport?

    // MARK: Observation

    /// Emits the revealed section each time it changes.
    var revealedSectionChanges: AnyPublisher<MenuBarSectionName?, Never> { get }

    /// Fires whenever the authored assignment or per-section order changes.
    var layoutChanges: AnyPublisher<Void, Never> { get }

    /// Fires when the lists should be read again though no assignment or order changed (an explicit edit's apply settled). It
    /// is for the views only: unlike `layoutChanges` it calls no correction off and reconciles nothing.
    var listingChanges: AnyPublisher<Void, Never> { get }

    // MARK: Groups

    /// Assigns every item to section as one unit, or none of them.
    ///
    /// - Parameter atomically: Refuse the whole move when any member cannot
    ///   move, instead of moving the members that can.
    /// - Returns: Why the move was refused, or nil when it was applied.
    @discardableResult
    func assignGroup(
        _ items: [MenuBarItem],
        to section: MenuBarSectionName,
        atomically: Bool
    ) -> MenuBarGroupMoveRefusal?

    // MARK: Per-app hiding

    /// Bundle identifiers of apps hidden through the per-app system switch,
    /// whose items are therefore not drawn at all.
    var appsHiddenBySystemSwitch: Set<String> { get }

    /// Bundle identifiers of apps the per-app switch could not hide, whose
    /// items stay on the bar.
    var appsWithoutSystemSwitch: Set<String> { get }

    /// Bundle identifiers of apps left alone because the user changed their
    /// switch in System Settings after Rebrab hid them.
    var appsChangedInSystemSettings: Set<String> { get }

    // MARK: Grants

    /// Called after a file grant the controller depends on was given, so it
    /// can retry the reads it was refused.
    func fileAccessDidChange()
}

public extension MenuBarSectionControlling {
    /// No room by default.
    var roomConcealedIdentifiers: Set<String> {
        []
    }

    func sectionEditRevision(for _: MenuBarSectionName) -> UInt64 { 0 }

    var listingChanges: AnyPublisher<Void, Never> { Empty(completeImmediately: false).eraseToAnyPublisher() }

    func adoptListedOrder() { /* A controller that lists nothing but the recorded order has nothing to adopt. */ }

    func beginTemporaryItemReveal(_ identifier: String) -> UInt64 {
        revealItemTemporarily(identifier)
        return 0
    }

    func beginTemporaryItemReveal(_ identifier: String, grantID _: UInt64?) -> UInt64 {
        beginTemporaryItemReveal(identifier)
    }

    func scheduleTemporaryItemConceal(_ identifier: String, token _: UInt64) {
        scheduleTemporaryItemConceal(identifier)
    }

    func endTemporaryItemReveal(_ identifier: String, token _: UInt64) {
        concealTemporarilyRevealedItem(identifier)
    }

    /// Reveals section with the ordinary boundary and ordering behaviour.
    func show(_ section: MenuBarSectionName) {
        show(section, reconcileBoundary: false, synchronizeOrder: true)
    }

    /// Re-applies the current assignment without forcing a restriction pulse.
    func refresh() {
        refresh(forceRestrictionPulse: false, forceReapply: false)
    }

    /// Compatibility forwarding for callers that only name the pulse flag.
    func refresh(forceRestrictionPulse: Bool) {
        refresh(forceRestrictionPulse: forceRestrictionPulse, forceReapply: false)
    }
}
