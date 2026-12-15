//
//  ControllerOrderAdoptionTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// Each test's manager writes a store of its own (the saved order, the pins, the failure ledger), so the suite
/// doesn't hold the scratch gate (#217).
@MainActor
@Suite("Saved order adopted from the controller", .serialized)
struct ControllerOrderAdoptionTests {
    private static let orderKey = "MenuBarItemManager.savedSectionOrder"
    /// A store of each test's own for its manager, so the order and pins the adoption writes never reach Rebrab's
    /// defaults or another test's (#217).
    private let suites = ScratchSuites(prefix: "ControllerOrderAdoption")

    private func withOwnDefaults(_ body: (UserDefaults) -> Void) {
        body(suites.store())
    }

    @Test("A controller order becomes a saved order keyed by section, without empty sections")
    func savedOrderMapping() {
        let saved = OrderRecording.savedOrder(from: [
            .visible: ["a", "b"],
            .hidden: [],
            .alwaysHidden: ["c"],
        ])
        #expect(saved == ["visible": ["a", "b"], "alwaysHidden": ["c"]])
    }

    @Test("A mirror keeps the controller's membership even when Rebrab already holds the proposal", arguments: [false, true])
    func mirrorAdoptsCommittedOrder(reordersHidden: Bool) {
        withOwnDefaults { defaults in
            let controller = RecordingSectionController(order: [.hidden: ["b", "c"], .alwaysHidden: ["a"]])
            let manager = MenuBarItemManager(defaultsStore: defaults)
            // With Always Hidden off, the cache reports its item among Hidden's icons.
            let proposal = ["hidden": reordersHidden ? ["a", "c", "b"] : ["a", "b", "c"]]
            manager.savedSectionOrder = proposal

            manager.adoptMirroredOrder(proposal, controller: controller)

            let expected = ["hidden": reordersHidden ? ["c", "b"] : ["b", "c"], "alwaysHidden": ["a"]]
            #expect(controller.sectionItemOrder[.alwaysHidden] == ["a"])
            #expect(controller.observedCommits == (reordersHidden ? 1 : 0))
            #expect(manager.savedSectionOrder == expected)
            #expect(defaults.dictionary(forKey: Self.orderKey) as? [String: [String]] == expected)
        }
    }

    @Test("Without an order-recording controller, a mirror keeps the proposed order", arguments: [false, true])
    func mirrorWithoutRecorderKeepsProposal(hasController: Bool) {
        withOwnDefaults { defaults in
            let manager = MenuBarItemManager(defaultsStore: defaults)
            let proposal = ["hidden": ["a", "b"]]

            manager.adoptMirroredOrder(proposal, controller: hasController ? InertSectionController() : nil)

            #expect(manager.savedSectionOrder == proposal)
            #expect(defaults.dictionary(forKey: Self.orderKey) as? [String: [String]] == proposal)
        }
    }

    @Test("A profile apply leaves Rebrab holding the order the controller normalized")
    func profileApplyAdoptsNormalizedOrder() {
        withOwnDefaults { defaults in
            let controller = RecordingSectionController()
            let manager = MenuBarItemManager(defaultsStore: defaults)
            // The same app listed in two sections: the controller keeps its first slot only.
            let profileOrder = ["visible": ["a", "dup"], "hidden": ["dup", "b"]]

            manager.commitProfileLayout(itemSectionMap: [:], itemOrder: profileOrder, to: controller)

            #expect(controller.sectionItemOrder[.hidden] == ["b"])
            #expect(manager.savedSectionOrder == ["visible": ["a", "dup"], "hidden": ["b"]])
            #expect(manager.savedSectionOrder != profileOrder)
            #expect(defaults.dictionary(forKey: Self.orderKey) as? [String: [String]] == manager.savedSectionOrder)
        }
    }

    @Test("A profile apply keeps the Visible control at the profile's slot and drops the dividers")
    func profileApplyKeepsVisibleControl() {
        withOwnDefaults { defaults in
            let control = MenuBarItemTag.visibleControlItem.tagIdentifier
            let divider = MenuBarItemTag.hiddenControlItem.tagIdentifier
            let controller = RecordingSectionController()
            let manager = MenuBarItemManager(defaultsStore: defaults)
            let profileOrder = ["visible": ["a", control, "b"], "hidden": [divider, "c"]]

            manager.commitProfileLayout(itemSectionMap: [:], itemOrder: profileOrder, to: controller)

            #expect(manager.savedSectionOrder["visible"] == ["a", control, "b"])
            #expect(manager.savedSectionOrder["hidden"] == ["c"])
        }
    }

    @Test("A profile apply that succeeds takes the controller's order as it stands then")
    func profileSuccessAdoptsCurrentOrder() {
        withOwnDefaults { defaults in
            let controller = RecordingSectionController(order: [.visible: ["a", "b"], .hidden: ["c"]])
            let manager = MenuBarItemManager(defaultsStore: defaults)
            manager.savedSectionOrder = ["visible": ["b", "a"], "hidden": ["c"]]

            manager.persistProfileStateOnSuccess(source: .profile, controller: controller)

            #expect(manager.savedSectionOrder == ["visible": ["a", "b"], "hidden": ["c"]])
            #expect(defaults.dictionary(forKey: Self.orderKey) as? [String: [String]] == manager.savedSectionOrder)
        }
    }

    @Test("A saved-order apply leaves Rebrab's copy alone")
    func savedOrderApplyKeepsThawCopy() {
        withOwnDefaults { defaults in
            let controller = RecordingSectionController(order: [.visible: ["a", "b"]])
            let manager = MenuBarItemManager(defaultsStore: defaults)
            manager.savedSectionOrder = ["visible": ["b", "a"]]

            manager.persistProfileStateOnSuccess(source: .savedOrder, controller: controller)

            #expect(manager.savedSectionOrder == ["visible": ["b", "a"]])
        }
    }

    @Test("A reset leaves Rebrab holding the order the controller kept, not an empty one")
    func resetAdoptsControllerOrder() {
        withOwnDefaults { defaults in
            let controller = RecordingSectionController(
                order: [.visible: ["a", "b"], .hidden: ["c"], .alwaysHidden: ["d"]]
            )
            let manager = MenuBarItemManager(defaultsStore: defaults)
            manager.savedSectionOrder = ["visible": ["b", "a"], "hidden": ["c"], "alwaysHidden": ["d"]]

            manager.resetControllerAssignment(to: ["c": .hidden], controller: controller)

            #expect(manager.savedSectionOrder == OrderRecording.savedOrder(from: controller.sectionItemOrder))
            #expect(manager.savedSectionOrder == ["visible": ["a", "b"]])
            #expect(defaults.dictionary(forKey: Self.orderKey) as? [String: [String]] == manager.savedSectionOrder)
        }
    }

    @Test("A reset to Visible leaves Rebrab holding the controller's order too")
    func resetToVisibleAdoptsControllerOrder() {
        withOwnDefaults { defaults in
            let controller = RecordingSectionController(order: [.visible: ["a"], .hidden: ["b"]])
            let manager = MenuBarItemManager(defaultsStore: defaults)
            manager.savedSectionOrder = ["visible": ["a"], "hidden": ["b"]]

            manager.resetControllerAssignment(to: [:], controller: controller)

            #expect(manager.savedSectionOrder == OrderRecording.savedOrder(from: controller.sectionItemOrder))
        }
    }
}
