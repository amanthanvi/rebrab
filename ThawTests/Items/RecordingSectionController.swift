//
//  RecordingSectionController.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarModel
@testable import Thaw

/// A section controller that keeps its own saved order, so a test can tell what Thaw handed the
/// controller and what Thaw read back from it. It takes an observed order through
/// MenuBarObservedOrderAdopting, as a real controller may, and commits the way Thaw's did in the
/// places the order tests care about: an observed order reorders within the recorded sections, a
/// profile apply drops a cross-section duplicate, and a reset keeps Visible and empties the rest.
@MainActor
final class RecordingSectionController: MenuBarSectionControlling, MenuBarObservedOrderAdopting {
    var sectionItemOrder: [MenuBarSectionName: [String]]
    private(set) var observedOrders = [[MenuBarSectionName: [String]]]()
    private(set) var observedCommits = 0
    private(set) var sectionAssignments = [(MenuBarSectionName, String)]()
    /// setSection(_:identifier:) calls, in order.
    private(set) var identifierAssignments = [(MenuBarSectionName, String)]()
    /// What section(for:) answers per identifier; anything else is Hidden.
    var sectionsByIdentifier = [String: MenuBarSectionName]()
    /// What section(for:) answers for an item, by its unique identifier; anything else is Hidden.
    var itemSections = [String: MenuBarSectionName]()
    /// What authoredSection(for:) answers per identifier; anything else is Hidden.
    var authoredSections = [String: MenuBarSectionName]()
    private(set) var sectionOrderCalls = [(MenuBarSectionName, [String])]()
    /// The edit each setSectionOrder(from:for:) and applyProfileLayout call ran in: whether it was explicit,
    /// what EditScope carried, and the profile's Apple-owned keys.
    private(set) var commitScopes = [(explicit: Bool, moved: Set<String>, apple: AppleScope?)]()
    private(set) var temporaryReveals = [String]()
    private(set) var temporaryRevealGrantIDs = [UInt64?]()
    private(set) var scheduledConceals = [String]()
    private(set) var immediateConceals = [String]()

    init(order: [MenuBarSectionName: [String]] = [:]) {
        sectionItemOrder = order
    }

    @discardableResult
    func adoptObservedOrder(_ observed: [MenuBarSectionName: [String]]) -> Bool {
        observedOrders.append(observed)
        var next = sectionItemOrder
        for (section, identifiers) in observed {
            guard let recorded = next[section] else { continue }
            let observedMembers = identifiers.filter(Set(recorded).contains)
            let observedSet = Set(observedMembers)
            var remaining = observedMembers.makeIterator()
            next[section] = recorded.map { observedSet.contains($0) ? (remaining.next() ?? $0) : $0 }
        }
        guard next != sectionItemOrder else { return false }
        sectionItemOrder = next
        observedCommits += 1
        return true
    }

    func applyProfileLayout(itemSectionMap _: [String: String], itemOrder: [String: [String]]) {
        commitScopes.append((ExplicitLayoutEdit.isActive, EditScope.moved, ProfileOrderScope.apple))
        var seen = Set<String>()
        var next = [MenuBarSectionName: [String]]()
        for section in MenuBarSectionName.allCases {
            guard let identifiers = itemOrder[section.rawValue] else { continue }
            next[section] = identifiers.filter {
                keepsInProfile($0, in: section) && seen.insert($0).inserted
            }
        }
        sectionItemOrder = next
    }

    /// Thaw's own control items stay out of a profile's order, except the Visible control in Visible.
    private func keepsInProfile(_ identifier: String, in section: MenuBarSectionName) -> Bool {
        guard identifier.contains(ControlItemIdentifier.autosavePrefix) else { return true }
        return section == .visible && identifier == MenuBarItemTag.visibleControlItem.tagIdentifier
    }

    func resetAssignment(to _: [String: MenuBarSectionName]) {
        sectionItemOrder = sectionItemOrder.filter { $0.key == .visible }
    }

    var sectionAssignment: [String: MenuBarSectionName] = [:]

    var isOperational: Bool {
        true
    }

    var revealedSection: MenuBarSectionName?

    var isHidingAvailable: Bool {
        true
    }

    var isRestrictionApplied: Bool {
        true
    }

    var overflowHiddenIdentifiers: Set<String> {
        []
    }

    var assignedSnapshotTags: Set<MenuBarItemTag> {
        []
    }

    /// What a test says is concealed now, a Visible item in macOS's overflow included.
    var effectivelyConcealedIdentifiers: Set<String> = []

    /// What a test says a reveal's room conceals now.
    var roomConcealedIdentifiers: Set<String> = []

    /// Set by tests that exercise Notification Center activation bridging.
    var bridgesClockActivation = false
    private(set) var clockBridgeBegins = 0
    private(set) var clockBridgeEnds = 0

    var shouldBridgeClockActivation: Bool {
        bridgesClockActivation
    }

    func section(for item: MenuBarItem) -> MenuBarSectionName {
        itemSections[item.uniqueIdentifier] ?? .hidden
    }

    func section(for identifier: String) -> MenuBarSectionName {
        sectionsByIdentifier[identifier] ?? .hidden
    }

    /// The sections isSectionHidden(_:) calls hidden on the bar: all of them unless a test says otherwise.
    var hiddenSections = Set(MenuBarSectionName.allCases)

    func isSectionHidden(_ section: MenuBarSectionName) -> Bool {
        hiddenSections.contains(section)
    }

    /// The displays where macOS's overflow shows: none unless a test says otherwise.
    var overflowDisplays: Set<CGDirectDisplayID> = []

    func isNativeOverflowActive(on displayID: CGDirectDisplayID) -> Bool {
        overflowDisplays.contains(displayID)
    }

    func nativeOverflowControlBounds(on _: CGDirectDisplayID) -> [CGRect] {
        []
    }

    func beginClockActivationBridge(scope _: ClockActivationBridgeScope) -> Bool {
        guard bridgesClockActivation else { return false }
        clockBridgeBegins += 1
        return true
    }

    func endClockActivationBridge() {
        guard bridgesClockActivation else { return }
        clockBridgeEnds += 1
    }
    func displayOrdered(_ items: [MenuBarItem], in _: MenuBarSectionName) -> [MenuBarItem] {
        items
    }

    func ordered(_ items: [MenuBarItem], in _: MenuBarSectionName) -> [MenuBarItem] {
        items
    }

    func authoredSection(for identifier: String) -> MenuBarSectionName {
        authoredSections[identifier] ?? .hidden
    }

    func snapshot(for _: String) -> MenuBarItem? {
        nil
    }

    func setOverflowHiddenIdentifiers(_: Set<String>) -> Bool {
        false
    }

    func setOverflowHiddenItems(_: [MenuBarItem]) -> Bool {
        false
    }

    /// show(_:) calls, in order.
    private(set) var shownSections = [MenuBarSectionName]()

    /// Runs after each show and each hideRevealedSections(), for a test whose bar follows them (#482). Nothing by default.
    var onShow: (MenuBarSectionName) -> Void = { _ in }
    var onHideRevealedSections: () -> Void = {}

    func show(_ section: MenuBarSectionName, reconcileBoundary _: Bool, synchronizeOrder _: Bool) {
        shownSections.append(section)
        onShow(section)
    }
    /// hideRevealedSections() calls.
    private(set) var hideCount = 0

    func hideRevealedSections() {
        hideCount += 1
        onHideRevealedSections()
    }

    func revealItemTemporarily(_ identifier: String) {
        temporaryReveals.append(identifier)
    }

    func beginTemporaryItemReveal(_ identifier: String, grantID: UInt64?) -> UInt64 {
        temporaryRevealGrantIDs.append(grantID)
        temporaryReveals.append(identifier)
        return UInt64(temporaryRevealGrantIDs.count)
    }

    func scheduleTemporaryItemConceal(_ identifier: String) {
        scheduledConceals.append(identifier)
    }

    func setSectionOrder(_: [String], for _: MenuBarSectionName) {}
    func setSectionOrder(from items: [MenuBarItem], for section: MenuBarSectionName) {
        commitScopes.append((ExplicitLayoutEdit.isActive, EditScope.moved, ProfileOrderScope.apple))
        sectionOrderCalls.append((section, items.map(\.uniqueIdentifier)))
    }

    @discardableResult
    func setSection(_ section: MenuBarSectionName, identifier: String) -> Bool {
        identifierAssignments.append((section, identifier))
        return true
    }

    @discardableResult
    func setSection(_ section: MenuBarSectionName, item: MenuBarItem) -> Bool {
        sectionAssignments.append((section, item.uniqueIdentifier))
        return true
    }

    func concealTemporarilyRevealedItem(_ identifier: String) {
        immediateConceals.append(identifier)
    }

    func concealItemTemporarily(_: String) {}
    func revealTransientlyConcealedItem(_: String) {}
    func regatherGroups() {}
    func pulseRestrictionAfterReflow(liveItems _: [MenuBarItem]) -> Bool {
        false
    }

    /// How many times Thaw said it wrote the preferred positions itself.
    private(set) var preferredPositionSelfWrites = 0

    func notePreferredPositionsSelfWrite() {
        preferredPositionSelfWrites += 1
    }

    func refreshHidingAvailability() -> Bool {
        false
    }

    /// How many times the plan was asked to follow a change.
    private(set) var refreshes = 0

    func refresh(forceRestrictionPulse _: Bool, forceReapply _: Bool) {
        refreshes += 1
    }
    func repairGroupInvariantIfNeeded() -> MenuBarItemGroupPolicy.CanonicalizationReport? {
        nil
    }
}
