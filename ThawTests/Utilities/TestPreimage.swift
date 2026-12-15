//
//  TestPreimage.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import Thaw

@MainActor
extension LayoutBackups {
    /// A valid layout to save as the backup a hosted Restore or Rebuild takes of what it replaces. A capture in a test
    /// host lists no items, and a capture that finds nothing on a layout that has one is refused (wringer 03#6).
    static func testPreimage(_ order: [String: [String]] = ["visible": ["com.example.preimage:P"]]) -> LayoutBackup {
        backup(itemSectionMap: [:], itemOrder: order, pinnedHidden: [], pinnedAlwaysHidden: [], table: nil, reason: .beforeRestore, build: "test")
    }

    /// Runs body with requests told of each backup it asks for, every one saved from requests' seed: testPreimage()
    /// unless the caller seeded its own.
    static func withTestPreimage<T>(_ requests: BackupRequests = BackupRequests(), _ body: () async throws -> T) async rethrows -> T {
        if requests.seed == nil { requests.seed = testPreimage() }
        return try await $asked.withValue(requests) { try await body() }
    }
}
