//
//  LayoutItemListPerformanceTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

@MainActor
@Suite("Layout window list at scale", .serialized, .scratchDefaults)
struct LayoutItemListPerformanceTests {
    private typealias World = LayoutEditorWorld

    /// 165 items over the three sections, about the most anyone has reported.
    private static func seat165(in world: World) {
        let items = (0 ..< 165).map { World.item("Item \($0)") }
        world.seat(Array(items[0 ..< 40]), in: .visible)
        world.seat(Array(items[40 ..< 120]), in: .hidden)
        world.seat(Array(items[120...]), in: .alwaysHidden)
    }

    @Test("Building the list for 165 items stays fast")
    func buildTime() {
        let world = World()
        Self.seat165(in: world)
        let clock = ContinuousClock()
        _ = LayoutItemList.sections(appState: world.appState, query: "")
        let rounds = 20
        let elapsed = clock.measure {
            for _ in 0 ..< rounds {
                _ = LayoutItemList.sections(appState: world.appState, query: "")
            }
        }
        #expect(elapsed / rounds < .milliseconds(100), "\(elapsed / rounds) per build; the old list took about 25 ms")
    }

    @Test("While the query stays the same, a redraw doesn't match all over again")
    func filteredRedraw() {
        let world = World()
        Self.seat165(in: world)
        let search = LayoutItemSearch()
        let first = LayoutItemList.sections(appState: world.appState, query: "item 1", search: search)
        let clock = ContinuousClock()
        let rounds = 20
        var again = [LayoutItemListSection]()
        let elapsed = clock.measure {
            for _ in 0 ..< rounds {
                again = LayoutItemList.sections(appState: world.appState, query: "item 1", search: search)
            }
        }
        #expect(again == first)
        #expect(elapsed / rounds < .milliseconds(100), "\(elapsed / rounds) per build; the old list took about 25 ms")
        #expect(LayoutItemList.sections(appState: world.appState, query: "item 99", search: search) != first, "a new query ranks again")
    }

    @Test("A repeated filter sees a new owner, rename or relaunch and drops removed rows")
    func freshResults() throws {
        let search = LayoutItemSearch()
        let item = World.item("Record")
        func row(_ item: MenuBarItem, title: String = "Track", owner: String = "Studio") -> LayoutItemListRow {
            LayoutItemListRow(id: item.uniqueIdentifier, item: item, name: title, owner: owner, section: .visible)
        }
        let first = [row(item)]
        #expect(search.matches("studio", in: first).count == 1)
        #expect(search.matches("studio", in: [row(item, owner: "Other")]).isEmpty)
        #expect(search.matches("track", in: first).count == 1)
        #expect(search.matches("track", in: [row(item, title: "Cut")]).isEmpty)
        #expect(search.matches("track", in: first).count == 1)

        let relaunched = World.item(item.tag)
        let found = try #require(search.matches("track", in: [row(relaunched)]).first)
        #expect(found.item.windowID == relaunched.windowID && found.item.windowID != item.windowID)
        #expect(search.matches("track", in: []).isEmpty)
        search.clear()
        #expect(search.matches("track", in: first).first?.item.windowID == item.windowID)
    }
}
