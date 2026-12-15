//
//  Eventually.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

/// Whether condition held within limit, checked every 25 ms: a bounded poll for something a test expects to land or
/// happen, so a slow runner gets until the deadline, and a condition that never holds still fails there (#303 closure,
/// item 4). A wait that is itself setup, such as letting a hold elapse, or that checks something didn't happen, stays a
/// fixed sleep.
@MainActor
func eventually(within limit: Duration = .seconds(5), _ condition: () -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now + limit
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try await Task.sleep(for: .milliseconds(25))
    }
    return true
}
