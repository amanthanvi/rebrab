//
//  AppConditionNameTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import TriggersCore

/// A picked app is named as the Finder names it, without the ".app" the Finder adds when it shows
/// extensions, so "Visual Studio Code" stays itself and a Dev copy reads differently from the release.
@Suite("Picked app names")
struct AppConditionNameTests {
    @Test("The Finder's name loses a trailing .app, in any case")
    func finderNameLosesExtension() {
        #expect(AppCondition.displayName(finderName: "RebrabGateA.app") == "RebrabGateA")
        #expect(AppCondition.displayName(finderName: "Some Tool.APP") == "Some Tool")
    }

    @Test("A Finder name without .app is kept whole")
    func finderNameKept() {
        #expect(AppCondition.displayName(finderName: "Visual Studio Code") == "Visual Studio Code")
        #expect(AppCondition.displayName(finderName: "Rebrab Dev") == "Rebrab Dev")
        #expect(AppCondition.displayName(finderName: "tool") == "tool")
    }
}
