//
//  NotchSearchCommandTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCore
import Testing
@testable import Thaw

@MainActor
struct NotchSearchCommandTests {
    @Test("A notch module's command is an action row keyed by its module-scoped ID")
    func notchCommandRows() {
        let rows = SearchCommand.notchCommands([NotchHotkeyAction(id: "shelf.clear", title: "Clear Shelf") {}])
        #expect(rows.count == 1)
        #expect(rows[0].id == "notch:shelf.clear")
        #expect(rows[0].group == .actions)
        #expect(rows[0].title == "Clear Shelf")
    }

    @Test("With the suite off, search offers no notch rows")
    func noRowsWhileOff() {
        #expect(SearchCommand.notchCommands(NotchSuiteController().menuCommands).isEmpty)
    }
}
