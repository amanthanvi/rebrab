//
//  ItemListLockTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// MB-SEC-056 (council round 3, finding 10): the item list names every app's items, so its shared writer writes nothing
/// while a lock is on, for Tools and rebrab://dump-items alike.
@MainActor
@Suite("The item list and the reveal lock", .serialized, .scratchDefaults)
struct ItemListLockTests {
    @Test("Writing or saving the item list throws while a reveal lock is on")
    func refusesWhileLocked() throws {
        UserDefaults.standard.set(true, forKey: RevealGate.Settings.hiddenKey)
        defer { UserDefaults.standard.removeObject(forKey: RevealGate.Settings.hiddenKey) }
        #expect(throws: (any Error).self) { try MaintenanceTools.writeItemList() }
        let destination = FileManager.default.temporaryDirectory.appending(path: "ItemListLockTests-\(UUID().uuidString).json")
        var wrote = false
        #expect(throws: (any Error).self) {
            try MaintenanceTools.saveItemList(to: destination) { _ in wrote = true }
        }
        #expect(!wrote)
    }
}
