//
//  NewIconSectionFollower+Live.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarModel
import Observation

/// Applies NewIconArrivals as the item cache changes.
@MainActor
final class NewIconSectionFollower {
    private static let diagLog = DiagLog(category: "NewIconSectionFollower")
    private var task: Task<Void, Never>?
    /// MB-SEC-042: the new apps waiting for an answer, and the prompt that asks.
    let triage = ArrivalTriage()
    let prompt = ArrivalPrompt()

    /// Ends the watch start began (tests).
    func stop() {
        task?.cancel()
        task = nil
    }

    func start(appState: AppState) {
        task?.cancel()
        triage.start(.live(appState: appState))
        prompt.performSetup(appState: appState, triage: triage)
        task = Task { @MainActor [weak appState] in
            guard let itemManager = appState?.itemManager else { return }
            var arrivals: NewIconArrivals?
            // Nil until the order table reads: an unreadable table proves no icon new (gate bug 1).
            var keysAtBaseline: Set<String>?
            var inventory = Inventory()
            let changes = Observations { Listing(placeable: Self.itemIdentifiers(in: itemManager), listed: itemManager.managedItems.count) }
            for await listing in changes {
                guard let appState else { return }
                let current = listing.placeable
                let controller = appState.menuBarManager.sectionController
                let saved = Array(controller.sectionItemOrder.values.joined())
                // The first published read only says what is already there.
                guard arrivals != nil else {
                    arrivals = NewIconArrivals.baseline(current: current, known: itemManager.knownItemIdentifiers, saved: saved)
                    if arrivals != nil {
                        keysAtBaseline = await Self.readBaselineKeys()
                        // New icons that waited while the saved layout was held, at a launch that reads it, once the bar lists
                        // them: a new app's first icon goes to the New Items marker only while it's listed (#474).
                        Self.placeHeldArrivals(appState: appState)
                    }
                    inventory.noteBaseline(current, listed: itemManager.managedItems, keysRead: keysAtBaseline != nil, taken: arrivals != nil)
                    continue
                }
                inventory.note(current, listed: itemManager.managedItems, seen: arrivals?.seen ?? [])
                let baselineWasUnreadable = keysAtBaseline == nil
                if baselineWasUnreadable { keysAtBaseline = await Self.readBaselineKeys() }
                let placements = arrivals?.placements(
                    current: current,
                    saved: saved,
                    authored: controller.authoredSection(for:),
                    newItemsSection: itemManager.effectiveNewItemsSection,
                    placesNewAppsInVisible: Self.placesNewAppsInVisible(under: controller)
                ) ?? []
                // An idle bar reads neither the table nor the running apps.
                guard !placements.isEmpty else { continue }
                if baselineWasUnreadable {
                    Self.diagLog.debug("the baseline's table keys weren't read before this batch: its \(placements.count) arrival(s) count as there before")
                }
                let sorted = await NewIconArrivals.dropPreexisting(
                    placements,
                    keysAtBaseline: baselineWasUnreadable ? nil : keysAtBaseline,
                    wasThere: Self.wasThere(in: itemManager)
                )
                for identifier in sorted.preexisting {
                    Self.diagLog.info("\(identifier) was on the bar before Rebrab listed it; leaving it where it is")
                }
                for placement in sorted.new {
                    Self.place(placement, appState: appState, controller: controller)
                }
            }
        }
    }

    /// Assigns a new icon its section and, for a new app's first icon, its place at the New Items marker.
    /// - Parameters:
    ///   - enqueue: ArrivalPlacement.enqueue (tests count it).
    ///   - slot: moveToNewItemsSlot, Thaw's path (tests count it).
    static func place(
        _ placement: NewIconArrivals.Placement,
        appState: AppState,
        controller: any MenuBarSectionControlling,
        enqueue: @MainActor (NewIconArrivals.Placement, ArrivalPlacement.Environment) -> Void = { _ = ArrivalPlacement.enqueue($0, in: $1) },
        slot: @MainActor (NewIconArrivals.Placement, MenuBarItemManager, any MenuBarSectionControlling) -> Void = moveToNewItemsSlot
    ) {
        guard !holdsArrival(placement, appState: appState) else { return }
        diagLog.info("\(placement.identifier) is new; placing it in \(placement.section)")
        appState.menuBarManager.assignSection(placement.section, identifier: placement.identifier)
        switch route(placement, under: controller) {
        case .assignment:
            // MB-SEC-042: an app's later icon goes with its app's waiting question.
            appState.menuBarManager.newIconFollower.triage.arrived(placement)
        case let .marker(rebrab):
            // MB-SEC-041: at a marker the user set, through an explicit edit that writes the icon's key alone, one at a time.
            enqueue(placement, .live(appState: appState, controller: rebrab))
            appState.menuBarManager.newIconFollower.triage.arrived(placement)
        case .newItemsSlot:
            slot(placement, appState.itemManager, controller)
        }
    }

    /// Where a new icon goes past its assignment.
    enum Route {
        /// Its section alone: an app's later icon, or a controller that places nothing.
        case assignment
        /// A new app's first icon under Rebrab's controller: at a marker the user set (ArrivalPlacement).
        case marker(RebrabSectionController)
        /// A new app's first icon under Thaw's path: the New Items slot (moveToNewItemsSlot).
        case newItemsSlot
    }

    static func route(_ placement: NewIconArrivals.Placement, under controller: any MenuBarSectionControlling) -> Route {
        guard placement.isNewApp else { return .assignment }
        if let rebrab = controller as? RebrabSectionController { return .marker(rebrab) }
        return MenuBarItemManager.placesNewItemsInSlot(under: controller) ? .newItemsSlot : .assignment
    }

    /// Whether a new app's first icon is placed in Visible too: at the marker, under Rebrab's controller (MB-SEC-041).
    static func placesNewAppsInVisible(under controller: any MenuBarSectionControlling) -> Bool {
        controller is RebrabSectionController
    }

    /// Puts a new app's icon where Layout shows the New Items placeholder, next to its anchor item.
    /// Manual arrangement keeps the slot in the saved order but leaves the bar as it is.
    private static func moveToNewItemsSlot(
        _ placement: NewIconArrivals.Placement,
        _ itemManager: MenuBarItemManager,
        _ controller: any MenuBarSectionControlling
    ) {
        let section = placement.section
        let others = NewIconArrivals.others(than: placement.identifier, in: controller.sectionItemOrder[section] ?? [])
        guard let index = itemManager.newItemsBadgeIndex(in: section, itemIdentifiers: others) else { return }
        controller.setSectionOrder(NewIconArrivals.order(placing: placement.identifier, among: others, at: index), for: section)
        itemManager.scheduleSectionOrderApply(for: section)
        diagLog.info("\(placement.identifier) takes the New Items slot \(index) in \(section)")
    }

    /// How old the shared bar observation's read may be for the follower: a scan pass takes one just before the cache
    /// publishes the items the follower sees.
    private static let readingAge: Duration = .seconds(1)

    /// The order table's keys for a baseline, or nil while it can't be read. From the shared bar observation, which reads
    /// off the main actor (#152 round 1, item 7).
    private static func readBaselineKeys() async -> Set<String>? {
        let table = await BarObservation.shared.reading(maxAge: readingAge)?.table
        return NewIconArrivals.baselineKeys(readable: table != nil, keys: table.map { Set($0.raw.keys) } ?? [])
    }

    /// Whether a placement's icon was on the bar before Rebrab listed it; see NewIconArrivals.wasThere.
    private static func wasThere(
        in itemManager: MenuBarItemManager
    ) async -> (NewIconArrivals.Placement, Set<String>) -> Bool {
        let keyOf = await tableKey(in: itemManager)
        let executables = Dictionary(
            NSWorkspace.shared.runningApplications.compactMap { app in
                app.bundleIdentifier.flatMap { bundle in app.executableURL.map { (bundle, $0.lastPathComponent) } }
            },
            uniquingKeysWith: { first, _ in first }
        )
        return { placement, keysAtBaseline in
            let app = MenuBarItemTag.persistentIdentifierParts(placement.identifier)?.namespace
            let key = keyOf(placement.identifier), executable = app.flatMap { executables[$0] }
            let there = NewIconArrivals.wasThere(placement, key: key, executable: executable, keysAtBaseline: keysAtBaseline)
            if there {
                // Why, for the diag log: its key in the baseline, or its app's keys there (by bundle ID or executable name).
                diagLog.debug(
                    "\(placement.identifier) counts as there before: key \(key ?? "unresolved") in the baseline: \(key.map(keysAtBaseline.contains) == true); "
                        + "first icon: \(placement.isNewApp); executable \(executable ?? "unknown")"
                )
            }
            return there
        }
    }

    /// The order-table key of a listed item, by identifier, or nil when it has no certain one. Resolved against the shared
    /// bar observation's read, never a read of the table or the bar on the main actor (#152 round 1, item 7).
    static func tableKey(in itemManager: MenuBarItemManager) async -> (String) -> String? {
        let items = itemManager.managedItems
        guard !items.isEmpty, let reading = await BarObservation.shared.reading(maxAge: readingAge), let table = reading.table,
              !table.raw.isEmpty
        else { return { _ in nil } }
        let store = MechanismPositionStore(mechanism: .shared)
        return { identifier in
            let canonical = MenuBarItemTag.canonicalPersistentIdentifier(identifier)
            guard let item = items.first(where: { MenuBarItemTag.canonicalPersistentIdentifier($0.uniqueIdentifier) == canonical })
            else { return nil }
            return store.resolve(item, in: table, peers: items, forWriting: false, snapshot: reading.snapshot)?.rawValue
        }
    }

    /// Items listed only from the order table or Control Center's list aren't placed: they aren't on the bar.
    private static func itemIdentifiers(in itemManager: MenuBarItemManager) -> [String] {
        let items = itemManager.managedItems
        return MenuBarItemAXProvider.placeable(items, listedOnly: MenuBarItemAXProvider.listedOnly(in: items).listed).map(\.uniqueIdentifier)
    }
}

extension NewIconSectionFollower {
    /// What the follower watches: the identifiers of the items it may place, and how many items the cache lists.
    struct Listing: Equatable, Sendable {
        let placeable: [String]
        let listed: Int
    }

    /// What the follower saw, for the diag log: which items appeared, and which of them it couldn't place because it had seen
    /// them already or because the cache lists them only from the order table or Control Center's list. On #152's probe the
    /// follower logged nothing for a fixture's first icon.
    struct Inventory {
        private var placeable: Set<String> = []
        private var listed: Set<String> = []

        mutating func noteBaseline(_ current: [String], listed items: [MenuBarItem], keysRead: Bool, taken: Bool) {
            placeable = Set(current)
            listed = Set(items.map(\.canonicalIdentifier))
            diagLog.debug(
                "baseline \(taken ? "taken" : "not taken yet"): \(current.count) placeable of \(items.count) listed; table keys \(keysRead ? "read" : "not read")"
            )
        }

        mutating func note(_ current: [String], listed items: [MenuBarItem], seen: Set<String>) {
            let nowPlaceable = Set(current)
            let nowListed = Set(items.map(\.canonicalIdentifier))
            let appeared = nowPlaceable.subtracting(placeable)
            let canonical = Set(nowPlaceable.map(MenuBarItemTag.canonicalPersistentIdentifier))
            let listedOnly = nowListed.subtracting(listed).subtracting(canonical)
            placeable = nowPlaceable
            listed = nowListed
            guard !appeared.isEmpty || !listedOnly.isEmpty else { return }
            let alreadySeen = appeared.filter { seen.contains(MenuBarItemTag.canonicalPersistentIdentifier($0)) }
            diagLog.debug(
                "appeared: \(appeared.sorted()) (already seen: \(alreadySeen.sorted())); listed only, not placeable: \(listedOnly.sorted()); "
                    + "\(current.count) placeable of \(items.count) listed"
            )
        }
    }
}
