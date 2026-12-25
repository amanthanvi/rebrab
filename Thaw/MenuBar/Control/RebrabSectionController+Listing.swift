//
//  RebrabSectionController+Listing.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Combine
import CoreGraphics
import Foundation
import MenuBarModel

/// What the controller keeps to list Visible items the way the bar draws them (layoutOrdered): the last observation of the bar,
/// and the last explicit Layout edit that changed the Visible order.
struct LayoutListingState {
    /// What the bar drew when the cache was last published, nil when it couldn't be read.
    var drawn: DrawnObservation?
    /// Where the items given are on the bar, from the scan pass's shared read (BarObservation): no read on the main actor.
    /// Tests give their own.
    var read: @MainActor ([MenuBarItem]) -> BarRead? = { BarObservation.shared.barRead(of: $0) }
    /// The bounds of a display. Tests give their own.
    var displayBounds: (CGDirectDisplayID) -> CGRect = { CGDisplayBounds($0) }
    /// The cache the observation was taken for: the items at the last accepted scan.
    var lastCache: MenuBarItemCache?
    /// Tells Layout, search and the Rebrab Bar to list again, and nothing else: `layoutChanges` also calls drift correction off
    /// and reconciles the stand-ins.
    let changes = PassthroughSubject<Void, Never>()
    /// When a read last failed: another is not tried for a second, so a bar that can't be read isn't asked again by every pass.
    var failedReadAt: ContinuousClock.Instant?
    /// When the last explicit edit that changed the Visible order was committed.
    var visibleEditAt: ContinuousClock.Instant?
    /// Ends the pending state when the apply has settled.
    var watch: Task<Void, Never>?
    /// The clock. Tests move it.
    var now: @MainActor () -> ContinuousClock.Instant = { .now }
}

extension RebrabSectionController {
    /// How long after an explicit edit its order stands for the bar whatever the apply says: the gap between the commit and the
    /// apply being scheduled.
    nonisolated static let authoredOrderBridge: Duration = .seconds(2)
    /// How long an explicit edit's order can stand for the bar at most, in case an apply flag sticks.
    nonisolated static let authoredOrderLimit: Duration = .seconds(30)
    /// How often the pending state is looked at.
    nonisolated static let pendingPoll: Duration = .milliseconds(500)

    // MARK: Observing the bar

    /// Reads the bar once for this accepted scan, whether or not the cache changed (an equal cache is a new look at the bar), and
    /// keeps what it draws (DrawnObservation). One read per pass, whatever number of listings follow; a failed read isn't
    /// repeated for a second.
    func cacheDidPublish(_ cache: MenuBarItemCache) {
        let previousCache = listing.lastCache
        let previousDrawn = listing.drawn
        listing.lastCache = cache
        // An item assigned before launch with no snapshot gets one at the first publication that lists it. The launch's
        // applications can all run before the first walk lists it, and once its app is concealed no walk lists it
        // again, so a concealed relaunch had nothing to publish (#262). Refreshing stays with applications.
        retainMissing(cache.managedItems)
        reconcileAppleArrivals(cache.managedItems)
        rememberZenItems(cache.managedItems)
        noteStandInCandidates(cache)
        observeBar(of: cache)
        // A read can recover without changing a single cached item. Otherwise the new
        // cache or the end of a pending edit already tells the views to list again.
        if listing.visibleEditAt == nil, previousDrawn != listing.drawn, previousCache == cache {
            listing.changes.send()
        }
    }

    private func observeBar(of cache: MenuBarItemCache) {
        let items = cache.managedItems
        guard !items.isEmpty else { return listing.drawn = nil }
        if let failed = listing.failedReadAt, failed.duration(to: listing.now()) < .seconds(1) { return listing.drawn = nil }
        let observation = DrawnObservation.make(items: cache[.visible], displayID: cache.displayID, read: listing.read(items), displayBounds: listing.displayBounds)
        listing.failedReadAt = observation == nil ? listing.now() : nil
        listing.drawn = observation
    }

    /// The identifiers of the items drawn, left to right: where an item that was never assigned takes its Visible slot from when
    /// it first leaves Visible (SectionLayoutRecord.setSection). Empty when it isn't known what the bar draws.
    func drawnOrder() -> [String] {
        listing.drawn?.order ?? []
    }

    // MARK: Explicit edits waiting for the bar

    /// Whether an explicit Layout edit's Visible order is still waiting for the bar. It is while the apply is in flight (the
    /// context's answer: the apply slot, the pending flag, the profile's order hold), and for a short bridge after the commit, until
    /// the apply is scheduled; and never for more than `authoredOrderLimit`.
    var isAuthoredOrderPending: Bool {
        guard let edited = listing.visibleEditAt else { return false }
        let age = edited.duration(to: listing.now())
        guard age < Self.authoredOrderLimit else { return false }
        return age < Self.authoredOrderBridge || (context?.isOrderApplyPending ?? false)
    }

    /// An explicit edit changed the Visible order: it is listed as authored until the apply settles.
    func noteVisibleEdit() {
        listing.visibleEditAt = listing.now()
        listing.watch?.cancel()
        listing.watch = Task { @MainActor [weak self] in
            while let self, self.listing.visibleEditAt != nil {
                try? await Task.sleep(for: Self.pendingPoll)
                if Task.isCancelled { return }
                if self.endPendingIfSettled() { return }
            }
        }
    }

    /// Ends the pending state if the apply has settled, and tells Layout to list the bar's order again. True when it ended.
    @discardableResult
    func endPendingIfSettled() -> Bool {
        guard listing.visibleEditAt != nil, !isAuthoredOrderPending else { return false }
        listing.visibleEditAt = nil
        // The settled scan's observation first, so the first listing after the apply uses the post-apply bar: the pass's shared
        // read now, then a new one taken off the main actor, listed again once it lands unless another edit is pending by then.
        if let cache = listing.lastCache { observeBar(of: cache) }
        listing.changes.send()
        Task { @MainActor [weak self] in
            await BarObservation.shared.refresh()
            guard let self, listing.visibleEditAt == nil, let cache = listing.lastCache else { return }
            listing.failedReadAt = nil
            observeBar(of: cache)
            listing.changes.send()
        }
        return true
    }

    // MARK: An explicit edit starts from what Layout lists

    /// Puts the record's recorded Visible items in the order Layout lists (the settled drawn order) before an explicit edit changes
    /// it, so a ⌘-drag made since the last edit is kept and the edit is made to what the user sees. Not while an apply is pending
    /// (Layout then lists the authored order) or when it isn't known what the bar draws. True when the record changed.
    @discardableResult
    func adoptListed(into record: inout SectionLayoutRecord) -> Bool {
        guard let drawn = listing.drawn, !isAuthoredOrderPending, context?.isOrderApplyPending != true else { return false }
        return record.adoptObserved([.visible: drawn.order])
    }

    /// The same, as an edit of its own: a group edit (applyGroupOrderToLiveSections) is the user's, and applies the record.
    func adoptListedOrder() {
        commit(reapply: false) { self.adoptListed(into: &$0) }
    }

    // MARK: Layout's listing

    func layoutOrdered(
        _ items: [MenuBarItem],
        in section: MenuBarSectionName,
        on displayID: CGDirectDisplayID?,
        isOverflowed: (MenuBarItem) -> Bool
    ) -> [MenuBarItem] {
        guard section == .visible else { return items }
        let members = record.members(of: .visible)
        let rank = Dictionary(members.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let overflowHidden = overflowHiddenIdentifiers
        let bar = Self.stableByLeadingEdge(items)
        guard let observed = listing.drawn, observed.displayID == displayID, !isAuthoredOrderPending else {
            let authored = Self.rankedInPlace(bar) { item in
                isOverflowed(item) || overflowHidden.contains(SectionLayoutRecord.key(item.uniqueIdentifier)) ? nil : rank[item.canonicalIdentifier]
            }
            // Folded frames are piled on the arrow: the folded items take recorded order among their own slots, unrecorded after.
            return Self.rankedInPlace(authored) { isOverflowed($0) ? rank[$0.canonicalIdentifier] ?? .max : nil }
        }
        // The drawn items take the order of the one read that said which they are (not the frames of the cache they are listed
        // from, which may be an earlier scan's): the slots they hold are permuted to it, the others stay at their frames.
        let drawnOrder = Dictionary(observed.order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let settled = Self.rankedInPlace(bar) { drawnOrder[$0.uniqueIdentifier] }
        return Self.besideRecordedNeighbours(settled, members: members) { rank[$0.canonicalIdentifier] != nil && !observed.isDrawn($0) }
    }

    /// The items by leading edge, equal ones in the order given.
    static func stableByLeadingEdge(_ items: [MenuBarItem]) -> [MenuBarItem] {
        items.enumerated().sorted { ($0.element.bounds.minX, $0.offset) < ($1.element.bounds.minX, $1.offset) }.map(\.element)
    }

    /// The items with those that have a rank reordered by it among the positions the ranked ones hold; the unranked stay put.
    /// The same slot permutation as `MenuBarItem.orderingOverflowStack` (which does it for the items folded behind the arrow, by
    /// saved order), kept separate because that one's rank is a saved-order index and sorts the unknown last.
    static func rankedInPlace<Element>(_ items: [Element], rank: (Element) -> Int?) -> [Element] {
        let slots = items.indices.filter { rank(items[$0]) != nil }
        // Equal ranks keep their order: the sort is made stable by the position, not left to the library.
        let ranked = slots.enumerated().sorted { (rank(items[$0.element]) ?? 0, $0.offset) < (rank(items[$1.element]) ?? 0, $1.offset) }.map { items[$0.element] }
        var result = items
        for (slot, item) in zip(slots, ranked) { result[slot] = item }
        return result
    }

    /// The bar's order, with each item `isMoved` takes (a recorded item that isn't drawn: its frame is parked at x = −1 or
    /// stacked on the arrow, which says nothing about where it belongs) put after its nearest recorded predecessor that is listed,
    /// else before its nearest recorded successor, else where its frame puts it. Taken in recorded order, so a later one can
    /// follow an earlier one.
    static func besideRecordedNeighbours(_ bar: [MenuBarItem], members: [String], isMoved: (MenuBarItem) -> Bool) -> [MenuBarItem] {
        let moved = Set(bar.filter(isMoved).map(\.uniqueIdentifier))
        guard !moved.isEmpty else { return bar }
        let position = Dictionary(members.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        var listed = bar.filter { !moved.contains($0.uniqueIdentifier) }
        for item in bar.filter({ moved.contains($0.uniqueIdentifier) }).sorted(by: { (position[$0.canonicalIdentifier] ?? 0) < (position[$1.canonicalIdentifier] ?? 0) }) {
            func index(of key: String) -> Int? { listed.firstIndex { $0.canonicalIdentifier == key } }
            let rank = position[item.canonicalIdentifier] ?? 0
            if let after = members[..<rank].reversed().lazy.compactMap(index(of:)).first {
                listed.insert(item, at: after + 1)
            } else if let before = members[(rank + 1)...].lazy.compactMap(index(of:)).first {
                listed.insert(item, at: before)
            } else {
                listed.insert(item, at: min(bar.firstIndex { $0.uniqueIdentifier == item.uniqueIdentifier } ?? listed.count, listed.count))
            }
        }
        return listed
    }
}
