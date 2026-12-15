//
//  ClickBoundsRead.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import ApplicationServices
import CoreGraphics
import MenuBarModel
import ThawAXCore

/// Where a click reads an item's frame right before it clicks.
///
/// The read of every running app goes through the Accessibility helper, which asks each one. A
/// click needs only its item's frame, so it reads the item's own app first and asks every app
/// only when that app didn't answer or no longer lists the item.
nonisolated enum ClickBoundsRead {
    /// Positive-identity match result from a fresh AX read, carrying the observed same-owner
    /// siblings and their frames so `DrawnItemFrame` never loses freshly discovered siblings.
    struct FreshBoundsMatch: Equatable, Sendable {
        let matchedItem: MenuBarItem
        let bounds: CGRect
        let freshSameOwnerItems: [MenuBarItem]
        let observedHasSiblings: Bool
        let observedHasDuplicateTitle: Bool

        var siblingAXFrames: [CGRect] {
            freshSameOwnerItems
                .filter { $0.uniqueIdentifier != matchedItem.uniqueIdentifier }
                .map(\.bounds)
        }
    }

    #if DEBUG
    /// Injectable fresh-read and drawn-bar snapshot bundle for headless unit tests exercising
    /// production `ClickBoundsRead`, `MenuBarItemDirectPresser`, and `clickFrame` revalidation.
    struct TestReader: Sendable {
        var ownApp: @Sendable (Set<pid_t>) async -> [MenuBarItem]?
        var everyApp: @Sendable () async -> [MenuBarItem]
        var drawnBar: @Sendable () async -> [MenuBarAgentWindow.Entry]?
        var displays: @Sendable () -> [CGRect]

        init(
            ownApp: @escaping @Sendable (Set<pid_t>) async -> [MenuBarItem]?,
            everyApp: @escaping @Sendable () async -> [MenuBarItem],
            drawnBar: @escaping @Sendable () async -> [MenuBarAgentWindow.Entry]?,
            displays: @escaping @Sendable () -> [CGRect]
        ) {
            self.ownApp = ownApp
            self.everyApp = everyApp
            self.drawnBar = drawnBar
            self.displays = displays
        }
    }

    @TaskLocal static var testReader: TestReader?
    #endif

    static func drawnBar() async -> [MenuBarAgentWindow.Entry]? {
        #if DEBUG
        if let reader = testReader {
            return await reader.drawnBar()
        }
        #endif
        return await MenuBarItemAXProvider.drawnBarConcurrent()
    }

    static func displays() -> [CGRect] {
        #if DEBUG
        if let reader = testReader {
            return reader.displays()
        }
        #endif
        return BarAxis.liveDisplayBounds()
    }

    /// The item's frame now: see bounds(for:hasKnownSiblings:hasDuplicateSiblingTitle:ownApp:everyApp:).
    static func current(
        for item: MenuBarItem,
        hasKnownSiblings: Bool = false,
        hasDuplicateSiblingTitle: Bool = false
    ) async throws -> CGRect {
        try await currentMatch(
            for: item,
            hasKnownSiblings: hasKnownSiblings,
            hasDuplicateSiblingTitle: hasDuplicateSiblingTitle
        ).bounds
    }

    /// The item's positively matched fresh item, bounds, and observed same-owner sibling evidence.
    static func currentMatch(
        for item: MenuBarItem,
        hasKnownSiblings: Bool = false,
        hasDuplicateSiblingTitle: Bool = false
    ) async throws -> FreshBoundsMatch {
        #if DEBUG
        let reader = testReader
        #endif
        return try await boundsMatch(
            for: item,
            hasKnownSiblings: hasKnownSiblings,
            hasDuplicateSiblingTitle: hasDuplicateSiblingTitle,
            ownApp: { owners in
                #if DEBUG
                if let reader { return await reader.ownApp(owners) }
                #endif
                return await ownApp(of: item)
            },
            everyApp: {
                #if DEBUG
                if let reader { return await reader.everyApp() }
                #endif
                return await MenuBarItem.getMenuBarItems(option: .onScreen)
            }
        )
    }

    /// The fresh item to press for item: requires positive identity (wringer 02#5).
    /// Never guesses a bare sole child whose labels disagree or a renumbered duplicate sibling.
    static func pressTarget(
        for item: MenuBarItem,
        among fresh: [MenuBarItem],
        hasKnownSiblings: Bool = false,
        hasDuplicateSiblingTitle: Bool = false
    ) -> MenuBarItem? {
        PositiveItemIdentity.matchFreshItem(
            for: item,
            among: fresh,
            hasKnownSiblings: hasKnownSiblings,
            hasDuplicateSiblingTitle: hasDuplicateSiblingTitle
        )
    }

    /// A fresh read of only the item's own processes, or nil when it has none or they didn't answer.
    static func ownApp(of item: MenuBarItem) async -> [MenuBarItem]? {
        let owners = item.reactionPIDs.filter { $0 > 0 }
        guard !owners.isEmpty else { return nil }
        #if DEBUG
        if let reader = testReader {
            return await reader.ownApp(owners)
        }
        #endif
        return await MenuBarItemAXProvider.menuBarItemsForClickConcurrent(owners: owners)
    }

    /// The item's frame from its own app's read, or from every app's when that read is nil or
    /// lacks the item. An item with no known process goes straight to every app.
    static func bounds(
        for item: MenuBarItem,
        hasKnownSiblings: Bool = false,
        hasDuplicateSiblingTitle: Bool = false,
        ownApp: (Set<pid_t>) async -> [MenuBarItem]?,
        everyApp: () async -> [MenuBarItem]
    ) async throws -> CGRect {
        try await boundsMatch(
            for: item,
            hasKnownSiblings: hasKnownSiblings,
            hasDuplicateSiblingTitle: hasDuplicateSiblingTitle,
            ownApp: ownApp,
            everyApp: everyApp
        ).bounds
    }

    static func boundsMatch(
        for item: MenuBarItem,
        hasKnownSiblings: Bool = false,
        hasDuplicateSiblingTitle: Bool = false,
        ownApp: (Set<pid_t>) async -> [MenuBarItem]?,
        everyApp: () async -> [MenuBarItem]
    ) async throws -> FreshBoundsMatch {
        let owners = item.reactionPIDs.filter { $0 > 0 }
        if !owners.isEmpty, let items = await ownApp(owners) {
            do {
                return try MenuBarItemManager.pressBoundsMatch(
                    for: item,
                    among: items,
                    hasKnownSiblings: hasKnownSiblings,
                    hasDuplicateSiblingTitle: hasDuplicateSiblingTitle
                )
            } catch MenuBarItemManager.EventError.identityUnverified {
                throw MenuBarItemManager.EventError.identityUnverified(item)
            } catch {
                // Own-app read missed the item; fall through to the full-bar read.
            }
        }
        return try await MenuBarItemManager.pressBoundsMatch(
            for: item,
            among: everyApp(),
            hasKnownSiblings: hasKnownSiblings,
            hasDuplicateSiblingTitle: hasDuplicateSiblingTitle
        )
    }
}
