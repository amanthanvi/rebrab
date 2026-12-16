//
//  MenuBarItemManager+CacheAcceptance.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

extension MenuBarItemManager {
    /// Whether live Accessibility trust remained intact and unchanged since `trustAtStart`
    /// (matching `BarReadRecord.Pass.settled()`, ONB-016 / wringer 02#9).
    static func isLiveTrustUnchanged(
        since trustAtStart: UInt64,
        trusted: Bool = BarReadGate.override?.trusted ?? AXHelpers.isProcessTrusted()
    ) -> Bool {
        AccessibilityTrustGeneration.current == trustAtStart && trusted
    }

    /// Evaluates whether an in-flight cache scan may be accepted for publication or unchanged
    /// completion: requires non-cancellation, matching `layoutPublication` generation, and no
    /// candidate owner recorded in `recentQuits` since `livenessQuitSeq` (wringer 02#8).
    ///
    /// Schedules a coalesced cache rerun when rejected for staleness (non-cancelled).
    func canAcceptCacheScan(
        candidates: [MenuBarItem],
        publicationGeneration: UInt64,
        livenessQuitSeq: UInt64
    ) -> Bool {
        guard !Task.isCancelled else { return false }
        guard layoutPublication.canPublish(generation: publicationGeneration),
              !recentQuits.hasDepartedCandidate(among: candidates, since: livenessQuitSeq)
        else {
            scheduleCoalescedCacheRerun()
            return false
        }
        return true
    }

    /// Returns the fresh Visible items eligible to advance `notShownStreaks` for an accepted scan,
    /// or `nil` when the scan is observation-only or spanned an Accessibility trust transition.
    func freshVisibleItemsForStreakAdvance(
        in cache: ItemCache,
        freshIdentifiers: Set<String>,
        observationOnly: Bool,
        trustAtStart: UInt64
    ) -> [MenuBarItem]? {
        guard !observationOnly, Self.isLiveTrustUnchanged(since: trustAtStart) else {
            return nil
        }
        return cache[.visible].filter { freshIdentifiers.contains($0.uniqueIdentifier) }
    }

    /// Injectable acceptance core for `uncheckedCacheItems` so unit tests can exercise both
    /// unchanged and published scan acceptance, first-seen quit rejection, trust-spanning scans,
    /// and not-shown streak progression deterministically without live AX walks.
    @discardableResult
    func acceptPreparedCacheScan(
        context: CacheContext,
        running: RunningApplicationSnapshot,
        publicationGeneration: UInt64,
        livenessQuitSeq: UInt64,
        trustAtStart: UInt64,
        freshIdentifiers: Set<String>,
        observationOnly: Bool
    ) -> Bool {
        guard canAcceptCacheScan(
            candidates: context.cache.managedItems,
            publicationGeneration: publicationGeneration,
            livenessQuitSeq: livenessQuitSeq
        ) else {
            return false
        }
        let freshVisible = freshVisibleItemsForStreakAdvance(
            in: context.cache,
            freshIdentifiers: freshIdentifiers,
            observationOnly: observationOnly,
            trustAtStart: trustAtStart
        )
        if itemCache == context.cache {
            finishUnchangedCache(
                context,
                running: running,
                observationOnly: observationOnly,
                freshVisibleForStreak: freshVisible
            )
            return true
        }
        var filtered = context
        filtered.cache = filtered.cache.retainingRunningOwners(
            processIDs: running.processIDs,
            bundleIdentifiers: running.bundleIdentifiers,
            withdrawnAppleItems: withdrawnAppleItems
        )
        publishItemCache(filtered.cache)
        if observationOnly {
            finishObservationOnlyScan()
        } else {
            let publishedFreshVisible = freshVisibleItemsForStreakAdvance(
                in: filtered.cache,
                freshIdentifiers: freshIdentifiers,
                observationOnly: false,
                trustAtStart: trustAtStart
            )
            finishPublishedCache(
                filtered,
                running: running,
                freshVisibleForStreak: publishedFreshVisible
            )
        }
        return true
    }

    /// Checks whether a cache pass may continue at `publicationGeneration`, scheduling a
    /// coalesced rerun when superseded (and never when cancelled).
    func canContinueCacheScan(publicationGeneration: UInt64) -> Bool {
        guard !Task.isCancelled else { return false }
        guard layoutPublication.canPublish(generation: publicationGeneration) else {
            scheduleCoalescedCacheRerun()
            return false
        }
        return true
    }

    /// Runs `pass` and clears `thisRead.read` when the pass is discarded so `cacheCycleState.note`
    /// never records a discarded scan's read.
    func runCacheCommitPass(
        into thisRead: inout BarReadRecord.Pass,
        _ pass: () async -> Bool
    ) async -> Bool {
        let accepted = await pass()
        if !accepted {
            thisRead.read = nil
        }
        return accepted
    }

    func recordAcceptedCachePIDs(from items: [MenuBarItem], resolveSourcePID: Bool) {
        guard resolveSourcePID else { return }
        cacheCycleState.cachedItemPIDs = Dictionary(
            uniqueKeysWithValues: items.compactMap { item in item.sourcePID.map { (item.windowID, $0) } }
        )
    }
}
