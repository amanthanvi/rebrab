//
//  BartenderDisplaySetImportTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

@MainActor
@Suite("Preset display combination migration")
struct BartenderDisplaySetImportTests {
    private let laptop = "A0000000-0000-4000-8000-000000000001"
    private let studio = "B0000000-0000-4000-8000-000000000002"

    private func read(_ presets: [[String: Any]]) throws -> MenuBarAppImport {
        let domain: [String: Any] = [
            "GoldenGateProfileSchemaVersion": 1,
            "GoldenGateProfiles": presets,
        ]
        let screens = [
            NewDisplayBarSeed.Screen(uuid: laptop, name: "Laptop", hasNotch: true),
            NewDisplayBarSeed.Screen(uuid: studio, name: "Studio", hasNotch: false),
        ]
        return try Bartender7Fixtures.makeImport(domain: domain, environment: .init(screens: screens)).appImport(as: .bartender7)
    }

    @Test("A reordered combination is the same claim, independent of the menu bar display")
    func precedence() throws {
        var result = try read([
            ["id": "Earlier", "automaticDisplayIdentifiers": [studio.lowercased(), laptop]],
            ["id": "Laptop", "automaticDisplayIdentifiers": [laptop]],
            ["id": "Desk", "automaticDisplayIdentifiers": [laptop, studio]],
        ])
        let entries = result.bundle.entries
        try #require(entries.count == 3)
        #expect(entries.map(\.associatedDisplayUUID) == [nil, laptop, nil])
        #expect(entries.compactMap(\.associatedDisplaySet).count == 1)
        #expect(entries[2].associatedDisplaySet?.identifiers == [laptop, studio])
        #expect(entries[2].associatedDisplaySet?.label == "Laptop + Studio")
        #expect(result.report.outcome(for: "Earlier: automatic displays") == .notImported(reason: .displayTaken))
        #expect(result.report.outcome(for: "Desk: automatic displays")?.isImported == true)
        #expect(MenuBarAppImportPreview(result).profiles.map(\.followsDisplaySet) == [false, false, true])
        result.leaveAutomaticSwitchingForReview()
        #expect(result.bundle.entries.compactMap(\.associatedDisplaySet).isEmpty)
        #expect(result.report.outcome(for: "Desk: automatic displays") == .notImported(reason: .setAfterSetup))
        #expect(MenuBarAppImportPreview(result).profiles.allSatisfy { !$0.followsDisplaySet && !$0.followsDisplay })
    }

    @Test("A malformed combination never turns into a single display assignment")
    func malformed() throws {
        for bad: Any in [[laptop, NSNull()] as [Any], [laptop, laptop.lowercased()], [laptop, "unknown"], true, [laptop, ""]] {
            let result = try read([["id": "Desk", "automaticDisplayIdentifiers": bad]])
            let entry = try #require(result.bundle.entries.first)
            #expect(entry.associatedDisplayUUID == nil && entry.associatedDisplaySet == nil)
            #expect(result.report.outcome(for: "Desk: automatic displays") == .notImported(reason: .invalidDisplays))
        }
    }
}
