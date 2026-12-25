//
//  RebrabBarListingLivenessTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Observation
import Testing
@testable import Thaw

/// #277: the Rebrab Bar, the Always Hidden panel and the Displays preview list only what publication published. The record
/// still decides each item's section and order; publication decides which items are listed. Before, every `layoutListing()`
/// added back the retained snapshot of an app that had quit, so the Bar listed it for as long as the app stayed quit.
///
/// Every app has its own PID here, and the concealed set is injected: the live mechanism is never read.
@MainActor
@Suite("The Rebrab Bar lists what publication published", .serialized)
struct RebrabBarListingLivenessTests: WalkListingSuite {
    let fixture = ListingFixture(prefix: "RebrabBarListingLiveness")
    private let suites = ScratchSuites(prefix: "RebrabBarListingLivenessState")
    let appState: AppState

    init() {
        appState = AppState(defaultsStore: suites.store())
    }

    private static let x = listingTile("x", x: 100, pid: 410)
    private static let y = listingTile("y", x: 140, pid: 420)

    /// What the Bar lists for section, through `ThawBarItems.items` with controller as the rules controller.
    private func bar(_ section: MenuBarSection.Name, _ controller: RebrabSectionController, alwaysHidden: Bool = true) -> [String] {
        RulesController.$override.withValue(.init(controller: controller)) {
            listingIDs(ThawBarItems.items(
                in: section, itemManager: appState.itemManager, switchedOff: [], replacedOriginals: [], allowsAlwaysHidden: alwaysHidden
            ))
        }
    }

    // MARK: 1. A quit app

    @Test("A quit app's kept snapshot: the listing still has it, and the Bar doesn't, while a running app's item stays")
    func quitAppIsNotListed() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier, Self.y.uniqueIdentifier]])
        retain([Self.x, Self.y], in: controller)
        publish([], running: [Self.app("y", 420)], by: controller)
        #expect(Set(listing(.hidden, controller)) == Set([Self.x, Self.y].map(\.uniqueIdentifier)), "layoutListing() adds the retained snapshot back")
        #expect(bar(.hidden, controller) == [Self.y.uniqueIdentifier])
    }

    // MARK: 3. No-process copies

    @Test("#262's ownerless copy is listed while publication publishes it, and not once it drops it")
    func ownerlessCopyFollowsPublication() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier]], concealed: ["com.x"])
        retain([Self.x], in: controller)
        publish([], running: [Self.app("x", 510)], by: controller)
        #expect(appState.itemManager.itemCache.managedItems.map(RebrabSectionController.isOwnerless) == [true], "the relaunch's copy")
        #expect(bar(.hidden, controller) == [Self.x.uniqueIdentifier])
        publish([], running: [], by: controller)
        #expect(bar(.hidden, controller).isEmpty, "its app quit")
    }

    // MARK: 7. An open Bar

    @Test("An open Bar updates: dropping an app from the published cache changes what it observes, and its next list drops it")
    func openBarUpdates() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier, Self.y.uniqueIdentifier]])
        retain([Self.x, Self.y], in: controller)
        publish([], running: [Self.app("x", 410), Self.app("y", 420)], by: controller)
        let fired = WalkBox(false)
        let before = withObservationTracking {
            bar(.hidden, controller)
        } onChange: {
            fired.set(true)
        }
        #expect(Set(before) == Set([Self.x, Self.y].map(\.uniqueIdentifier)))
        publish([], running: [Self.app("y", 420)], by: controller)
        #expect(fired.value, "the Bar's inputs changed")
        #expect(bar(.hidden, controller) == [Self.y.uniqueIdentifier])
    }

    // MARK: 8. The sort and a profile capture

    @Test("A profile capture and the A–Z sort still have the quit app's snapshot, so it keeps its slot")
    func sortAndCaptureKeepTheQuitApp() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier, Self.y.uniqueIdentifier]])
        retain([Self.x, Self.y], in: controller)
        publish([], running: [Self.app("y", 420)], by: controller)
        let order = RulesController.$override.withValue(.init(controller: controller)) {
            appState.itemManager.computeSectionOrder(from: appState.itemManager.layoutListing(hider: controller, allowsAlwaysHidden: true))
        }
        #expect(order.values.contains { $0.contains(Self.x.uniqueIdentifier) }, "a profile capture records it")
        let sorted = appState.itemManager.sortListing(in: .hidden, controller: controller, allowsAlwaysHidden: true)
        #expect(listingIDs(sorted).contains(Self.x.uniqueIdentifier), "the sort keeps its slot")
    }

    // MARK: 10. The Displays preview

    @Test("The Displays preview lists what the Bar does: a quit app's kept snapshot isn't listed")
    func previewFollowsTheBar() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier, Self.y.uniqueIdentifier]])
        retain([Self.x, Self.y], in: controller)
        publish([], running: [Self.app("y", 420)], by: controller)
        let preview = RulesController.$override.withValue(.init(controller: controller)) {
            ThawBarPreview.items(in: .hidden, itemManager: appState.itemManager, appState: appState)
        }
        #expect(listingIDs(preview) == [Self.y.uniqueIdentifier])
    }
}
