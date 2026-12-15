//
//  HidingStateProviding.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics

/// The section-hiding state needed by menu bar backend abstractions without
/// coupling the shared model to a concrete controller implementation.
@MainActor
public protocol HidingStateProviding: AnyObject {
    /// The current section assignment, keyed by item identifier.
    var sectionAssignment: [String: MenuBarSectionName] { get }

    /// The section an item is currently assigned to.
    func section(for item: MenuBarItem) -> MenuBarSectionName

    /// The snapshot to publish for an item identifier the walk didn't list, if any: the last one retained, or a copy of it
    /// with no process when the controller publishes one in its place (Rebrab's ownerless snapshot of a concealed
    /// relaunch). Never written back.
    func snapshot(for identifier: String) -> MenuBarItem?

    /// Orders a list of items within the given section.
    func ordered(_ items: [MenuBarItem], in section: MenuBarSectionName) -> [MenuBarItem]

    /// Orders a list of items the way the bar is currently showing them,
    /// which is not always the way they are ordered.
    ///
    /// Use this for live observations, such as checking whether a physical
    /// move succeeded. Rebucketed caches and layout editors use ordered(_:in:)
    /// instead: Hidden/Always Hidden must retain their authored order when
    /// toggles expose temporary or parked geometry.
    func displayOrdered(_ items: [MenuBarItem], in section: MenuBarSectionName) -> [MenuBarItem]

    /// The order Layout lists a section in, from items already ordered by `ordered(_:in:)`: what Layout, the sort menu and a
    /// profile capture take as the bar's order. Only those explicit readers use it; the published cache the mirror and the arrival
    /// comparison read keeps `ordered`'s order, so no automatic path acts on this listing.
    ///
    /// A provider that records an order for only some of a section's items lists them like this. Once the bar has settled, the
    /// items it verifiably draws on `displayID` are listed in the order it draws them, and each recorded item that is not drawn
    /// (folded behind macOS's overflow arrow, parked, switched off) beside its recorded neighbours. While an explicit edit's order
    /// is still waiting for the bar, or when what the bar draws is not known, each recorded item takes the places the recorded
    /// items hold, in recorded order, and the others stay where they are drawn. `isOverflowed` names the folded items.
    func layoutOrdered(
        _ items: [MenuBarItem],
        in section: MenuBarSectionName,
        on displayID: CGDirectDisplayID?,
        isOverflowed: (MenuBarItem) -> Bool
    ) -> [MenuBarItem]

    /// After a cache was published: a provider that lists by what the bar draws reads the bar once for this generation here.
    func cacheDidPublish(_ cache: MenuBarItemCache)

    /// Assigned keys whose retained snapshot publication doesn't list, though no walked item wears them: Rebrab's untitled
    /// keys no item of a fully walked app wears (#309), whose snapshot is another icon's. Only publication reads it, so the
    /// lists the user reads leave them out while the sort, a capture and the notch's listing keep them.
    var withheldFromPublication: Set<String> { get }
}

public extension HidingStateProviding {
    /// Providers that withhold nothing.
    var withheldFromPublication: Set<String> {
        []
    }

    /// Providers with no way to observe the bar answer with the recorded order,
    /// which is the best they can know.
    func displayOrdered(_ items: [MenuBarItem], in section: MenuBarSectionName) -> [MenuBarItem] {
        ordered(items, in: section)
    }

    func layoutOrdered(
        _ items: [MenuBarItem],
        in _: MenuBarSectionName,
        on _: CGDirectDisplayID?,
        isOverflowed _: (MenuBarItem) -> Bool
    ) -> [MenuBarItem] {
        items
    }

    func cacheDidPublish(_: MenuBarItemCache) { /* A provider with no view of the bar has nothing to read. */ }
}
