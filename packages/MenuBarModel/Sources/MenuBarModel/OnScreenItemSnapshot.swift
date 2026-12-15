//
//  OnScreenItemSnapshot.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Observation

/// Holds the most recent on-screen menu bar items recorded by a cache pass,
/// together with when they were seen.
///
/// Consumers that need "the items as of the last settled enumeration" hold
/// this snapshot directly rather than reaching through the manager whose cache
/// pass produces it. Lives in MenuBarModel because both sides of the
/// engine/frontend split need it.
///
/// Observable through `items` alone, which is assigned only when the walk found something
/// different, so a follower wakes only when the bar changed.
@MainActor
@Observable
public final class OnScreenItemSnapshot {
    public private(set) var items: [MenuBarItem] = []
    @ObservationIgnored public private(set) var timestamp: ContinuousClock.Instant?

    /// Increases with each walk that read every owner; nil after a partial walk or before the first.
    @ObservationIgnored public private(set) var completedWalkGeneration: Int?
    @ObservationIgnored private var completedWalkCount = 0

    public init() {}

    /// Records a fresh enumeration of the on-screen bar. Pass true for
    /// fromCompleteWalk only when the walk read every running owner, without
    /// running out of time or being skipped.
    public func update(_ items: [MenuBarItem], fromCompleteWalk: Bool = false) {
        if items != self.items {
            self.items = items
        }
        timestamp = .now
        if fromCompleteWalk {
            completedWalkCount += 1
            completedWalkGeneration = completedWalkCount
        } else {
            completedWalkGeneration = nil
        }
    }
}
