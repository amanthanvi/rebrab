//
//  BarReadRecord.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

/// The last read of the bar the item cache took, numbered so a caller that coalesced into a
/// running read can tell it saw no new read, and marked when the read missed part of the bar.
nonisolated struct BarReadRecord: Equatable, Sendable {
    /// What one cache pass learned about its read, noted when the pass ends.
    struct Read: Equatable, Sendable {
        /// Whether every owner known to have items answered this read; a quick read can skip apps without items.
        var hasFreshKnownInventory: Bool
        /// The same, except for apps that aren't answering and whose items Thaw already holds.
        var hasSteadyKnownInventory: Bool
        /// Whether the pass filled the read's gaps from older cached items.
        var mergedWithOlderItems = false
        /// Whether an Accessibility transition came during the read, or trust was gone at its end (ONB-016).
        var spannedTrustChange = false
        /// The Accessibility transition count the read ended under (AccessibilityTrustGeneration).
        var trustGeneration: UInt64 = 0

        /// A fresh read is steady too, so steady only needs saying when it differs.
        init(hasFreshKnownInventory: Bool, hasSteadyKnownInventory: Bool? = nil, mergedWithOlderItems: Bool = false) {
            self.hasFreshKnownInventory = hasFreshKnownInventory
            self.hasSteadyKnownInventory = hasSteadyKnownInventory ?? hasFreshKnownInventory
            self.mergedWithOlderItems = mergedWithOlderItems
        }
    }

    /// Goes up by one with every read, so the same number means the same read.
    private(set) var generation: UInt64 = 0
    /// False until a first read, and after a read with stale owners or a merge with older items.
    private(set) var isComplete = false
    /// Complete, or missing only apps that aren't answering and whose items are already known.
    /// Enough for the settle; a write still needs isComplete, because that app's positions are old.
    private(set) var isSteady = false
    /// The Accessibility transition count the last read ended under.
    private(set) var trustGeneration: UInt64 = 0

    /// Nil, from a pass that ended before it read the bar, leaves the record as it was.
    mutating func note(_ read: Read?) {
        guard let read else { return }
        generation &+= 1
        isComplete = read.hasFreshKnownInventory && !read.mergedWithOlderItems && !read.spannedTrustChange
        isSteady = read.hasSteadyKnownInventory && !read.mergedWithOlderItems && !read.spannedTrustChange
        trustGeneration = read.trustGeneration
    }

    /// Steady, and no Accessibility transition since: a transition after a read leaves it unable to stand for the bar
    /// until a read that began after it ends (ONB-016).
    func isSteady(atTrust generation: UInt64) -> Bool {
        isSteady && trustGeneration == generation
    }

    /// A cache pass under way: the transition count it began under, and its read once it has one.
    struct Pass {
        let trustAtStart = AccessibilityTrustGeneration.current
        var read: Read?

        /// The read as noted at the pass's end: it spanned a trust change when the count moved since the pass began, or
        /// Accessibility is off now (read live, never a prompt; BarReadGate's override in tests).
        func settled(trusted: Bool = BarReadGate.override?.trusted ?? AXHelpers.isProcessTrusted()) -> Read? {
            guard var read else { return nil }
            let now = AccessibilityTrustGeneration.current
            read.spannedTrustChange = now != trustAtStart || !trusted
            read.trustGeneration = now
            return read
        }
    }
}
