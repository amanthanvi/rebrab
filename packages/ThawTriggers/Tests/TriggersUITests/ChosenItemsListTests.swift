//
//  ChosenItemsListTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Testing
import TriggersCore
@testable import ThawTriggers

/// The editor's list of items to show opens by itself when the trigger already shows some.
@Suite("Chosen items list")
struct ChosenItemsListTests {
    @Test("Open when items are chosen, closed when none are")
    func startsExpanded() {
        #expect(ChosenItemsList.startsExpanded(chosenCount: 2))
        #expect(!ChosenItemsList.startsExpanded(chosenCount: 0))
    }
}

extension ChosenItemsListTests {
    @Test("Same-name items remain selectable by identity, including a temporarily missing selection")
    func choices() {
        let a = ThawItem(id: "app:one", name: "App", section: "visible", bundleId: "app")
        let b = ThawItem(id: "app:two", name: "App", section: "hidden", bundleId: "app")
        let missing = ItemTarget(id: "app:old", name: "Old")
        let rows = TriggerItemChoices([b, a, b], including: [missing])
        #expect(rows.targets.map(\.id) == ["app:one", "app:two", "app:old"])
        #expect(rows.label(for: rows.targets[0]) != rows.label(for: rows.targets[1]))
        #expect(rows.label(for: missing).contains("unavailable"))
        #expect(rows.matching(" APP:TWO ").map(\.id) == ["app:two"])
        #expect(rows.matching("  ") == rows.targets)
    }
}
