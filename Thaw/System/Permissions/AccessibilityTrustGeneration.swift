//
//  AccessibilityTrustGeneration.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import os

/// Counts Accessibility transitions, lost or regained, while Rebrab runs (ONB-016). A bar read that a transition
/// overlapped can't stand for the bar: an app that refused the read mid-walk counts as answering with no items. So the
/// item cache notes the count a read began under (BarReadRecord.Pass), and a read that ended under another, or without
/// trust, isn't steady; nor is the last read once a transition comes after it (BarReadRecord.isSteady(atTrust:)).
/// PermissionWatch bumps it on each transition, and EventTap when macOS disabled a tap for want of trust.
nonisolated enum AccessibilityTrustGeneration {
    private static let shared = OSAllocatedUnfairLock(initialState: UInt64(0))

    /// Tests: a count of their own, so one test's transitions never reach another's reads.
    @TaskLocal static var forTesting: OSAllocatedUnfairLock<UInt64>?

    static var current: UInt64 {
        (forTesting ?? shared).withLock { $0 }
    }

    static func bump() {
        (forTesting ?? shared).withLock { $0 &+= 1 }
    }
}
