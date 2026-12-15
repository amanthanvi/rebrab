//
//  SearchPerformanceTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Combine
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// Opt in with TEST_RUNNER_REBRAB_SEARCH_BENCH=1. Measure synchronous work per keystroke,
/// excluding drawing, disk scans and menu bar reads.
@MainActor
@Suite("Search performance", .serialized, .scratchDefaults, .enabled(if: ProcessInfo.processInfo.environment["REBRAB_SEARCH_BENCH"] == "1"))
struct SearchPerformanceTests {
    private let queries = ["b", "ba", "bat", "batt", "batery", "battery", "cl", "clock", "wifi", "zzzqq"]

    @Test("Typing in Search and Layout", arguments: [24, 165])
    func items(count: Int) {
        let titles = ["Battery", "Clock", "Wi-Fi", "Music", "Network", "Calendar", "Clipboard", "Display"]
        let items = (0 ..< count).map { LayoutEditorWorld.item("\(titles[$0 % titles.count]) \($0)") }
        Defaults.set(Dictionary(uniqueKeysWithValues: items.map { ($0.uniqueIdentifier, $0.title ?? "") }), forKey: .menuBarItemCustomNames)
        var inventory = MenuBarItemCache(displayID: nil)
        inventory[.visible] = items
        let apps = (0 ..< 200).map { index in
            let name = "\(titles[index % titles.count]) Tool \(index)"
            return SearchAppCatalog.command(named: name, at: URL(fileURLWithPath: "/Applications/\(name).app"))
        }
        let model = MenuBarSearchModel()
        model.commandSource = { SearchCommand.actionCommands + apps }
        measure("open-\(count)", queries: [""]) { _ in
            let fresh = MenuBarSearchModel()
            fresh.refresh(from: inventory)
            return fresh.results.count
        }
        measure("menu-\(count)", queries: queries) { query in
            model.searchText = query
            model.refresh(from: inventory)
            return model.results.count
        }
        let world = LayoutEditorWorld()
        world.seat(items, in: .visible)
        let panel = MenuBarSearchPanel(windowNotifications: NotificationCenter())
        panel.performSetup(with: world.appState, displayInvalidations: PassthroughSubject<Void, Never>(), workspaceNotifications: NotificationCenter())
        panel.model.isAccessibilityTrusted = { true }
        panel.model.commandSource = model.commandSource
        measure("relist-\(count)", queries: queries) { query in
            panel.model.searchText = query
            panel.relistResults()
            return panel.model.results.count
        }
        measure("panel-\(count)", queries: queries) { query in
            panel.model.searchText = query
            panel.relistResults(reusingInventory: true)
            return panel.model.results.count
        }
        let search = LayoutItemSearch()
        measure("layout-\(count)", queries: queries) { query in
            LayoutItemList.sections(from: [.visible: items], order: [.visible], query: query, search: search).first?.rows.count ?? 0
        }
    }

    @Test("Typing in Settings")
    func settings() {
        let model = SearchModel()
        measure("settings", queries: ["s", "sh", "sho", "show", "hidden", "spacing", "layout", "profile", "shortcut", "zzzqq"]) { query in
            model.searchText = query
            return model.displayedGroups.count
        }
    }

    private func measure(_ name: String, queries: [String], run: (String) -> Int) {
        let clock = ContinuousClock()
        var samples = [Duration]()
        var total = 0
        for round in 0 ..< 6 {
            for query in queries {
                let duration = clock.measure { total += run(query) }
                if round > 0 { samples.append(duration) }
            }
        }
        samples.sort()
        print("search-bench \(name) n=\(samples.count) median=\(samples[samples.count / 2]) p95=\(samples[samples.count * 95 / 100]) rows=\(total)")
        #expect(total > 0)
    }
}
