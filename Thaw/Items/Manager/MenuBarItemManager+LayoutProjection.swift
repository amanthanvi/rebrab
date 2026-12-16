//
//  MenuBarItemManager+LayoutProjection.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel

extension MenuBarItemManager {
    /// Publishes a cache from a scan pass, and lets the section controller read the bar once for this generation
    /// (HidingStateProviding.cacheDidPublish).
    func publishItemCache(_ cache: ItemCache) {
        let reading = BarObservation.shared.current
        ItemSiblingLabels.publish(cache.managedItems, snapshot: reading?.snapshot, table: reading?.table)
        itemCache = cache
        rulesController?.cacheDidPublish(cache)
        OwnerlessLog.note(cache)
    }

    /// An accepted scan whose cache equals the published one: the bar is looked at again all the same (a failed read is retried
    /// after its second, and an apply that settled shows), then the work a partial scan left to this one runs, or the overflow
    /// answer alone is asked again (refreshOverflowAnswer).
    func finishUnchangedCache(
        _ context: CacheContext,
        running: RunningApplicationSnapshot,
        observationOnly: Bool,
        freshVisibleForStreak: [MenuBarItem]? = nil
    ) {
        rulesController?.cacheDidPublish(itemCache)
        if Self.unchangedCacheOwesDeferredWork(observationOnly: observationOnly, awaitsFullScan: publishedCacheAwaitsFullScan) {
            MenuBarItemManager.diagLog.debug("Menu bar item cache unchanged; running the work a partial scan left to this one")
            finishPublishedCache(context, running: running, freshVisibleForStreak: freshVisibleForStreak)
        } else {
            if let freshVisibleForStreak {
                advanceItemsNotShownOnBar(using: freshVisibleForStreak)
            }
            MenuBarItemManager.diagLog.debug("Menu bar item cache unchanged; leaving the published cache alone")
            // A purge leaves the cache unchanged for every later scan, so the overflow answer is asked again here (#293).
            refreshOverflowAnswer()
            if !observationOnly, configuration.enableMenuBarItemOverflow {
                scheduleOverflowRebalance(cause: .cachePublished, reason: .externalChange)
            }
        }
    }

    /// The cache as Layout lists it, from the published one: the folded items in saved order (one overflow ordering, here and
    /// nowhere else), then the Visible items in the order the bar draws them once it has settled, or the authored order while an
    /// explicit edit waits for the bar (HidingStateProviding.layoutOrdered). The published `itemCache`, which the mirror and the
    /// arrival comparison read, is never changed by it.
    func layoutProjected(_ cache: ItemCache) -> ItemCache {
        var result = cache.orderingOverflowStack(savedOrder: savedSectionOrder)
        guard let controller = rulesController else { return result }
        let overflowBounds = cache.displayID.map { MenuBarItemAXProvider.nativeOverflowControlBounds(on: $0) } ?? []
        result[.visible] = controller.layoutOrdered(
            result[.visible],
            in: .visible,
            on: cache.displayID,
            isOverflowed: { AXCropRules.isContaminatedByNativeOverflow($0.bounds, overflowBounds: overflowBounds) }
        )
        return result
    }

    /// What the lists read, what the A–Z sort compares with and what a profile capture records: the published cache bucketed by
    /// the controller's current membership (a section change made since the last scan is in it), then projected
    /// (layoutProjected). One path, so they show the same order. Bucketing adds back each retained snapshot of an assigned
    /// key the cache doesn't hold, as `snapshot(for:)` publishes it (ownerless, no-process or as it is), which is what
    /// publication dropped. The sort, a capture and Under the Notch keep it, so a closed app keeps its slot; every list the
    /// user reads goes through `publishedListing` (#277, #282).
    func layoutListing(hider: (any HidingStateProviding)? = nil, allowsAlwaysHidden: Bool? = nil) -> ItemCache {
        guard let hider = hider ?? rulesController else { return layoutProjected(itemCache) }
        let rebucketed = MenuBarBackendProvider.current.rebucket(
            itemCache,
            hider: hider,
            allowsAlwaysHidden: allowsAlwaysHidden ?? configuration.isAlwaysHiddenSectionEnabled
        )
        let listing = appState?.spacerManager.listing(
            rebucketed, hider: hider, allowsAlwaysHidden: allowsAlwaysHidden ?? configuration.isAlwaysHiddenSectionEnabled
        ) ?? rebucketed
        return layoutProjected(listing)
    }

    /// `layoutListing`, kept to what publication published: Layout, Search, the Rebrab Bar, the Always Hidden panel and the
    /// Displays preview list this. Logic is in `MenuBarItemCache` (`publishedIdentifiers`, `keeping(identifiers:)`).
    func publishedListing(hider: (any HidingStateProviding)? = nil, allowsAlwaysHidden: Bool? = nil) -> ItemCache {
        let spacers = appState?.spacerManager.spacers.map(\.identifier) ?? []
        return layoutListing(hider: hider, allowsAlwaysHidden: allowsAlwaysHidden).keeping(identifiers: itemCache.publishedIdentifiers.union(spacers))
    }

    /// The start of a group-order pass. A group edit the user made starts from the order Layout lists (adoptListedOrder); a
    /// profile's groups (`MenuBarItemGroupManager.apply`, which a trigger can run with nobody at the keyboard) change no Visible
    /// order, so the record isn't taken from the bar, which may only have been shuffled by macOS since the user arranged it.
    func startGroupEdit(on controller: any MenuBarSectionControlling, groups: MenuBarItemGroupManager? = nil) {
        guard (groups ?? appState?.itemGroupManager)?.takeProfileApplyFlag() != true else { return }
        controller.adoptListedOrder()
    }
}
