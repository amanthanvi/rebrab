//
//  ChosenItemsListTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Testing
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
