//
//  AppleVisibilityJournalTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import MenuBarControlCore

struct AppleVisibilityJournalTests {
    @Test func versionFiveHasNoAppleSwitchesAndRetainsTrackedEntries() throws {
        var journal = Journal()
        journal.recordTrackedWrite(bundleID: "one.app", previous: true, written: false)
        let data = try JSONEncoder().encode(journal)
        var old = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        old.removeValue(forKey: "appleSwitches")
        old["version"] = 5
        let loaded = try JSONDecoder().decode(Journal.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(loaded.appleHides.isEmpty)
        #expect(loaded.perAppHidden == ["one.app"])
        #expect(!loaded.isEmpty)
    }

    @Test func pendingAppleHideSurvivesRestartWithoutJoiningTrackedApplications() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = JournalStore(url: directory.appendingPathComponent("journal.json"), lock: MechanismLock.at(directory.appendingPathComponent("lock")))
        var journal = Journal()
        journal.recordAppleHide(.weather, original: nil)
        try store.save(journal)
        let loaded = try store.load()
        #expect(loaded.version == 6)
        #expect(loaded.appleHides[.weather]?.confirmed == false)
        #expect(loaded.appleHides[.weather]?.original == nil)
        #expect(loaded.perAppHidden.isEmpty && !loaded.isEmpty)
        try store.update { $0.confirmAppleHide(.weather) }
        #expect(try store.load().appleHides[.weather]?.confirmed == true)
        try store.update { $0.removeAppleHide(.weather) }
        #expect(try store.load().isEmpty)
    }
}
