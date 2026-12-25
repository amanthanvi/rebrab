//
//  MechanismPositionStore+Testing.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
@testable import Thaw

extension MenuBarController {
    /// A controller that keeps its journal and lock in directory and needs no grants.
    static func scratch(
        _ directory: URL, preferences: any PreferenceStore = InMemoryPreferences(), reader: (any BarReading)? = nil
    ) -> MenuBarController {
        MenuBarController(
            stateDirectory: directory, preferences: preferences, home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: reader, requiresGrants: false
        )
    }
}

extension InMemoryPreferences {
    /// Preferences that hold only this order table.
    convenience init(table: [String: Double]) {
        self.init([.menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(table.mapValues(PlistValue.real))]])
    }

    /// The order table, read as another process would; empty when it can't be read.
    var orderTable: [String: Double] {
        (try? PositionTable(plist: externalRead(PositionTable.preferenceKey, in: .menuBar(home: "/nonexistent"))))?
            .raw.compactMapValues(\.number) ?? [:]
    }

    /// Sets one key in the order table, as another writer would.
    func setOrderValue(_ value: Double, forKey key: String) {
        let container = PreferenceContainer.menuBar(home: "/nonexistent")
        guard case var .dictionary(entries)? = externalRead(PositionTable.preferenceKey, in: container) else { return }
        entries[key] = .real(value)
        try? write(.dictionary(entries), forKey: PositionTable.preferenceKey, in: container)
    }
}

extension MechanismPositionStore {
    /// A store over this order table in a scratch folder of its own, which the caller removes.
    static func scratch(
        _ prefix: String, table: [String: Double], reader: any BarReading
    ) -> (MechanismPositionStore, InMemoryPreferences, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "\(prefix)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let preferences = InMemoryPreferences(table: table)
        let control = MenuBarController.scratch(directory, preferences: preferences, reader: reader)
        return (MechanismPositionStore(mechanism: MenuBarMechanism(testing: control)), preferences, directory)
    }
}

/// Runs body as a writer holding the repair lane does.
@MainActor
func holding<T>(_ body: () throws -> T) rethrows -> T {
    try PositionWriteHold.$current.withValue(PositionWriteHold(label: "test") { true }, operation: body)
}
