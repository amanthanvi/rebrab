//
//  MenuBarItemManager+CachePublication.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarModel

extension MenuBarItemManager {
    /// What a complete scan does once the cache it read is published: the saved-order mirror, unseen
    /// hosts and overflow balancing, none of which a partial scan may do.
    func finishPublishedCache(
        _ context: CacheContext,
        running: RunningApplicationSnapshot,
        freshVisibleForStreak: [MenuBarItem]? = nil
    ) {
        publishedCacheAwaitsFullScan = false
        if let freshVisibleForStreak {
            advanceItemsNotShownOnBar(using: freshVisibleForStreak)
        }

        // Reset isRestoringItemOrder if it's been stuck for too long (10 seconds).
        // This prevents stale flags from blocking saves after user manual moves.
        if isRestoringItemOrder, let timestamp = isRestoringItemOrderTimestamp, timestamp.duration(to: .now) > .seconds(10) {
            MenuBarItemManager.diagLog.debug("Resetting stale isRestoringItemOrder flag (timeout)")
            isRestoringItemOrder = false
            isRestoringItemOrderTimestamp = nil
        }

        mirrorSavedSectionOrderIfSettled(from: context.cache, controlItems: context.controlItems)
        noteUnseenMenuBarHosts(in: context.cache, running: running)

        MenuBarItemManager.diagLog.debug("Updated menu bar item cache: visible=\(context.cache[.visible].count), hidden=\(context.cache[.hidden].count), alwaysHidden=\(context.cache[.alwaysHidden].count)")
        Self.noteOwnersLeft(in: context.cache.managedItems)

        // Layout's warning and the Rebrab Bar's listing follow macOS's overflow (M2 S3).
        if let appState { appState.nativeOverflowPresence.refresh(from: appState) }
        // Rebalance external item floods here; coalesce tasks so assertion reflow cannot trigger rebalance thrashing.
        if configuration.enableMenuBarItemOverflow == true {
            scheduleOverflowRebalance(cause: .cachePublished, reason: .externalChange)
        }
    }

    /// The owners of the last published cache's items, for noteOwnersLeft(in:).
    private static var lastOwners: Set<String>?

    /// Logs the owners whose items left the bar since the last published scan, with whether the assertion in force
    /// allows each (StandardAllowListHider+Diagnostics).
    static func noteOwnersLeft(in items: [MenuBarItem]) {
        let owners = Set(items.compactMap(\.tag.namespace.bundleIdentifier))
        defer { lastOwners = owners }
        guard let lastOwners else { return }
        StandardAllowListHider.logItemsLeft(owners: lastOwners.subtracting(owners))
    }

    /// Asks macOS's overflow again after an accepted scan that found the published cache unchanged, or an observation-only
    /// scan that publishes without the full pass (#293), for the presence's answers alone: Layout's items pill, the Rebrab
    /// Bar's folded rows and the Displays preview, and a concealed click's folded set. A quit app's items leave the cache by a
    /// purge (`purgeItems`, `purgeDepartedOwners`), not a publication, so every later scan of that bar finds it unchanged, and
    /// the answer from before the quit stood until some scan changed the cache.
    ///
    /// The look reads the store's cached bar read, which the scan's shared read seeds, and the chevron probe's memo (2 s),
    /// which a newer good read of the display that disagrees with it overrides while no cached read answers (#306). When
    /// either is missing (the memo usually is, since only a warm or a capture refreshes it), it warms off the main actor, at
    /// most once a second per display: an Accessibility walk of MenuBarAgent's extras bar, and with no » found, the strip
    /// hit-test at most once per absence cooldown. The override adds a warm only while a failed read (`.noRead`) is cached:
    /// there a good read from before it, newer than the memo and disagreeing, takes away the memo's answer. A change of the answer brings the folded listing with it
    /// (AppSectionControlContext.nativeOverflowDidChange); an unchanged answer lists nothing.
    ///
    /// A test that installs a controller (RulesController.override) refreshes only the presence it installs, never the app's.
    func refreshOverflowAnswer() {
        guard let presence = RulesController.override.map(\.presence) ?? appState?.nativeOverflowPresence,
              let controller = rulesController
        else { return }
        presence.refresh(displays: Set(NSScreen.screens.map(\.displayID)), from: controller)
    }

    /// An observation-only scan that changed the cache, after publishing it: the full pass is owed to the next complete
    /// scan, and the overflow answer is asked again now rather than a scan later (#293).
    func finishObservationOnlyScan() {
        publishedCacheAwaitsFullScan = true
        refreshOverflowAnswer()
    }

    /// Whether a complete scan that finds the published cache unchanged still owes the work a partial scan left it.
    static nonisolated func unchangedCacheOwesDeferredWork(observationOnly: Bool, awaitsFullScan: Bool) -> Bool {
        !observationOnly && awaitsFullScan
    }
}
