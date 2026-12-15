//
//  LayoutDisplayedItemsTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

@MainActor
@Suite(.serialized, .scratchDefaults)
struct LayoutDisplayedItemsTests {
    private typealias World = LayoutEditorWorld

    private func shown(_ world: World, in section: MenuBarSection.Name = .visible) -> [MenuBarItem] {
        LayoutDisplayedItems.items(in: section, appState: world.appState)
    }

    @Test
    func aSectionShowsItsItemsInOrder() {
        let world = World()
        let items = ["A", "B"].map(World.item)
        world.seat(items)

        #expect(shown(world) == items)
        #expect(shown(world, in: .hidden).isEmpty)
    }

    @Test("Layout leaves out Apple's item while Rebrab's stand-in for it is running, and lists it again afterwards")
    func aReplacedOriginalGetsNoTile() {
        let world = World()
        let original = World.item(MenuBarItemTag(namespace: .menuBarAgent, title: "com.apple.menuextra.airdrop"))
        let standIn = World.item(MenuBarItemTag(namespace: .string(SystemExtraStandIn.airDrop.bundleIdentifier), title: "Thaw.Extra.AirDrop"))
        world.seat([standIn, original], in: .hidden)
        let cache = world.appState.itemManager.itemCache

        let running = LayoutDisplayedItems.items(
            in: .hidden, from: cache, appState: world.appState, replacedOriginals: [original.canonicalIdentifier]
        )
        #expect(running == [standIn])

        let stopped = LayoutDisplayedItems.items(in: .hidden, from: cache, appState: world.appState, replacedOriginals: [])
        #expect(stopped == [standIn, original])
    }

    @Test("What Layout lists is what publication published: an item the published cache holds is listed whether or not its process runs")
    func theListFollowsThePublishedCache() {
        let world = World()
        let published = World.item(
            MenuBarItemTag(namespace: .string("com.example.Published"), title: "Published", instanceIndex: 0),
            ownerPID: 100_999
        )
        world.seat([published])

        #expect(LayoutDisplayedItems.items(in: .visible, appState: world.appState) == [published], "no running list is read on the main actor (#282)")
        world.seat([])
        #expect(LayoutDisplayedItems.items(in: .visible, appState: world.appState).isEmpty, "a quit's purge takes it out of the cache, and out of the list")
    }
}
