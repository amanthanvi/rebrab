//
//  AlwaysHiddenPanelListingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// #69: the Always Hidden panel said "Nothing in Always Hidden yet." while the layout record put an item there. The panel
/// lists through `ThawBarItems.items`, as the Rebrab Bar does: the item manager's `layoutListing()`, the published cache
/// bucketed by the controller's membership, kept to what publication published (#277). So an item the record assigns to
/// Always Hidden is listed whether the bar draws it, parks it (x = -1, as an app outside /Applications is while Standard
/// hiding hides anything) or no longer lists it at all but the controller kept its picture and publication published it
/// while its app runs.
@MainActor
@Suite("The Always Hidden panel lists what the record puts there", .serialized)
struct AlwaysHiddenPanelListingTests {
    private let fixture = ListingFixture(prefix: "AlwaysHiddenPanelListingTests")
    /// Its own defaults store, so the app state's records never reach Rebrab's defaults or another test's (#217).
    private let suites = ScratchSuites(prefix: "AlwaysHiddenPanelListing")
    private let appState: AppState

    init() {
        appState = AppState(defaultsStore: suites.store())
    }

    /// A controller whose record puts G in Always Hidden.
    private func controller() throws -> RebrabSectionController {
        try fixture.controller(saved: ["alwaysHidden": ["com.g:G"]])
    }

    /// What the Rebrab Bar lists for a section, through `ThawBarItems.items`. A bare app state gives the manager no controller
    /// (it reads the app's, which a test has none of before setup), so this installs the controller as the rules controller and
    /// passes whether Always Hidden is on, as setup would.
    private func panel(_ controller: RebrabSectionController, _ section: MenuBarSection.Name = .alwaysHidden, alwaysHiddenOn: Bool = true) -> [String] {
        RulesController.$override.withValue(.init(controller: controller)) {
            listingIDs(ThawBarItems.items(
                in: section, itemManager: appState.itemManager, switchedOff: [], replacedOriginals: [], allowsAlwaysHidden: alwaysHiddenOn
            ))
        }
    }

    @Test("An item the record puts in Always Hidden is listed when the bar draws it among the Visible ones")
    func drawnItemIsListed() throws {
        let controller = try controller()
        appState.itemManager.itemCache = fixture.cache(["a", "g", "b"])
        #expect(panel(controller) == ["com.g:G"])
        #expect(panel(controller, .visible) == ["com.a:A", "com.b:B"], "and no longer in Visible")
    }

    @Test("An item parked at x = -1 (an app outside /Applications, taken off the bar) is listed all the same")
    func parkedItemIsListed() throws {
        let controller = try controller()
        var cache = fixture.cache(["a"])
        cache[.visible].append(parkedTile("g"))
        appState.itemManager.itemCache = cache
        #expect(panel(controller) == ["com.g:G"])
    }

    @Test("An item the scan no longer lists is listed from the picture the controller kept while the bar drew it")
    func undrawnItemKeepsItsPlace() throws {
        let controller = try controller()
        let snapshot = listingTile("g", x: 200)
        controller.retained[SectionLayoutRecord.key(snapshot.uniqueIdentifier)] = snapshot
        // Published as publication puts it: rebucketed, with the snapshot added beside the walk's items, and kept because its
        // process (the fixture's source PID, 200) runs.
        let running = RunningApplicationSnapshot.make([.init(pid: 200, bundleIdentifier: "com.g", localizedName: "G")])
        appState.itemManager.itemCache = fixture.cache(["a", "b"]).rebucketedLive(
            backend: RebrabMenuBarBackend(), hider: controller, allowsAlwaysHidden: true, running: running
        )
        #expect(panel(controller) == ["com.g:G"])
    }

    @Test("An item that was never drawn, so nothing of it was kept, can't be listed: the panel has nothing to show of it")
    func neverSeenItemHasNothingToList() throws {
        let controller = try controller()
        appState.itemManager.itemCache = fixture.cache(["a", "b"])
        #expect(panel(controller).isEmpty)
        // It says so, not that Always Hidden is empty: the record has G there and publication published nothing of it, and no
        // pass read says G's app quit.
        let unseen = ThawBarItems.membersUnseen(
            in: .alwaysHidden, folderMembers: nil, itemManager: appState.itemManager, controller: controller, allowsAlwaysHidden: true
        )
        let absent = ThawBarItems.membersAbsent(
            in: .alwaysHidden, folderMembers: nil, itemManager: appState.itemManager, controller: controller, allowsAlwaysHidden: true
        )
        #expect(String(localized: ThawBarItems.emptyMessage(for: .alwaysHidden, listingUnknown: false, membersAbsent: absent, membersUnseen: unseen))
            == "Always Hidden's items show here once Rebrab has seen them in the menu bar.")
    }

    @Test("With Always Hidden switched off, the record's item is listed in Hidden instead of vanishing")
    func switchedOffSectionFoldsIntoHidden() throws {
        let controller = try controller()
        appState.itemManager.itemCache = fixture.cache(["a", "g"])
        #expect(panel(controller, .hidden, alwaysHiddenOn: false) == ["com.g:G"])
        #expect(panel(controller, .alwaysHidden, alwaysHiddenOn: false).isEmpty)
    }
}
