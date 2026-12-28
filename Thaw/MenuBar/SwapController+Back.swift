//
//  SwapController+Back.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

// MARK: Swap back

extension SwapController {
    func swapBack(_ env: SwapEnvironment) -> Bool {
        let generation = generation
        let landing = landing
        let task = Task { [weak self] in
            guard let self else { return }
            await swapBack(env, generation: generation, stopping: landing)
        }
        restoring = task
        Task { [weak self] in
            await task.value
            if self?.restoring == task { self?.restoring = nil }
        }
        return true
    }

    private func swapBack(_ env: SwapEnvironment, generation: Int, stopping landing: Task<Void, Never>?) async {
        if let landing {
            // A swap back while the swap lands: stop it (its own task, no shared apply). Its memory was saved first.
            landing.cancel()
            await landing.value
            if self.landing == landing { self.landing = nil }
        }
        guard isCurrent(generation), await canSwapBack(env, generation: generation), await editsSettled(env, generation: generation),
              let leave = await env.enterLane()
        else { return }
        let back = await commitBack(env, generation: generation)
        leave()
        switch back {
        case .stopped:
            return
        case .unsaved:
            // Committed, but the record doesn't read back as traded: the swap stays, Swapped, for the next press (R462 F1).
            env.show("exclamationmark.triangle", Self.backUnsavedText)
        case .unrecorded:
            isSwapped = false
            env.show("exclamationmark.triangle", Self.unverifiedBackText)
        case let .traded(memory, sectionMap, kept):
            // The record read back as traded: the swap is over, so its memory goes with the flag, and nothing a quit in
            // the confirmation below leaves has to be proved again (R462 B1). The confirmation works from `memory`.
            isSwapped = false
            SwapMemory.clear()
            // No order is written: the departing items' values never changed. Confirmed when each is drawn again where it was.
            let expected = SwapSections.expectedBack(memory, sectionMap: sectionMap)
            guard let seen = await confirmBack(env, expected: expected, generation: generation) else { return }
            let visible = MenuBarSectionName.visible.rawValue
            let text = Self.backText(
                memory,
                kept: kept,
                seen: seen,
                unchecked: memory.unconfirmable.filter { sectionMap[$0] == visible },
                isScreened: env.isScreened,
                isAppScreened: env.isAppScreened,
                name: env.name,
                appName: env.appName
            )
            env.show(text == Self.swappedBackText ? "arrow.left.arrow.right.circle" : "exclamationmark.triangle", text)
        }
    }

    /// What a swap back committed: nothing (stopped, or refused and said), a commit the saved record doesn't hold, the two
    /// groups traded with no memory to go by, or the trade with the memory it was worked out from, the sections it
    /// committed, and what it left where it was.
    private enum Back {
        case stopped
        case unsaved
        case unrecorded
        case traded(SwapMemory, sectionMap: [String: String], kept: Set<String>)
    }

    /// The user's edits still on their way, before the trade: a Layout edit still applying is waited for, as a swap waits,
    /// rather than cancelled under it (refused, said, if it doesn't end), and a ⌘-drag's membership reading still
    /// scheduled is let finish, since it moves items the user dropped.
    private func editsSettled(_ env: SwapEnvironment, generation: Int) async -> Bool {
        guard await layoutEditEnded(env, generation: generation) else {
            if isCurrent(generation) { env.show("arrow.left.arrow.right", Self.layoutEditText) }
            return false
        }
        await env.membershipSettled()
        return isCurrent(generation)
    }

    /// In the lane: the trade worked out from the layout now and committed, the gate checked again before it and after any
    /// read. The phase is saved before the commit, so a quit right after it is reconciled at the next press by what it
    /// changes.
    private func commitBack(_ env: SwapEnvironment, generation: Int) async -> Back {
        guard isCurrent(generation) else { return .stopped }
        guard env.revealLockAllows() else {
            env.show("lock", Self.hiddenLockedText)
            return .stopped
        }
        guard !refusesForLayoutApply(env) else { return .stopped }
        // Stage what a pending explicit Layout apply moved; persist it to SwapMemory only with an authorized commit,
        // and restore the pending apply if this swap back refuses or stops before committing.
        let preparedMoved = env.prepare()
        var committed = false
        defer { if !committed { env.restorePrepared(preparedMoved, !isCurrent(generation)) } }
        guard let kept = await keptByUnreadGrab(env, generation: generation), isCurrent(generation) else { return .stopped }
        guard env.revealLockAllows() else {
            env.show("lock", Self.hiddenLockedText)
            return .stopped
        }
        guard !refusesForLayoutApply(env) else { return .stopped }
        guard let layout = env.layout() else {
            env.show("arrow.left.arrow.right", Self.notReadyText)
            return .stopped
        }
        let result = commitBackLayout(layout, kept: kept, preparedMoved: preparedMoved, env: env)
        if case .stopped = result { return .stopped }
        committed = true
        return result
    }

    /// Plans the trade against ``layout`` and performs the final authorization check immediately before persisting
    /// ``SwapMemory`` and committing membership on both `.unrecorded` and `.traded` paths.
    private func commitBackLayout(_ layout: SwapLayout, kept: Set<String>, preparedMoved: Set<String>, env: SwapEnvironment) -> Back {
        let state = SwapMemory.loadState()
        // Corrupt or newer bytes are kept as they are, and nothing is traded around them (wringer 01#3).
        if let reason = Self.unusableReason(state) {
            env.show("exclamationmark.triangle", Self.keptText(reason))
            return .stopped
        }
        guard let memory = state.memory else {
            // Swapped by an older version, or with no memory: the two groups are traded back as the saved record holds
            // them (R462 F2), with no order written and no baseline to confirm them by, so it says to check.
            guard let base = Self.unrecordedBase(layout, saved: env.savedRecord()) else {
                env.show("exclamationmark.triangle", Self.keptText(Self.savedRecordUnreadReason))
                return .stopped
            }
            let traded = Self.groupsTraded(base, canHide: env.canHide)
            guard env.commitIfAuthorized(traded) != nil else {
                env.show("lock", Self.hiddenLockedText)
                return .stopped
            }
            return env.verifyCommitted(SwapSections.TradeBack(sectionMap: traded.sectionMap, order: traded.order)) ? .unrecorded : .unsaved
        }
        let stagedMoved = Set(preparedMoved.map(MenuBarItemTag.canonicalPersistentIdentifier))
        let trade = SwapSections.tradeBack(
            memory, sectionMap: layout.sectionMap, order: layout.order, keeping: kept.union(stagedMoved), canHide: env.canHide
        )
        let changed = trade.sectionMap.filter { layout.sectionMap[$0.key] != $0.value }
        let nextLayout = SwapLayout(sectionMap: trade.sectionMap, order: trade.order)
        guard env.commitIfAuthorized(nextLayout, persistBeforeApply: {
            SwapMemory.update {
                $0.movedByUser.formUnion(stagedMoved)
                $0.phase = .swappingBack
                $0.tradedBack = changed
                $0.tradedBackMap = trade.sectionMap
                $0.tradedBackOrder = trade.order
            }
        }) != nil else {
            env.show("lock", Self.hiddenLockedText)
            return .stopped
        }
        guard env.verifyCommitted(trade) else {
            markSwapped()
            return .unsaved
        }
        return .traded(memory, sectionMap: trade.sectionMap, kept: kept)
    }

    /// Whether a layout apply started since the press (a profile, a restore, Rebuild, a reset): said, and nothing commits.
    func refusesForLayoutApply(_ env: SwapEnvironment) -> Bool {
        guard env.layoutApplying() else { return false }
        env.show("arrow.left.arrow.right", Self.layoutApplyingText)
        return true
    }

    /// Whether the bar can be read and the layout is there; says why not.
    private func canSwapBack(_ env: SwapEnvironment, generation: Int) async -> Bool {
        let readable = await env.barReadable()
        guard isCurrent(generation) else { return false }
        guard readable else {
            env.show("eye.slash", Self.barHiddenText)
            return false
        }
        guard env.layout() != nil else {
            env.show("arrow.left.arrow.right", Self.notReadyText)
            return false
        }
        return true
    }

    /// After a ⌘-drag whose grabbed item couldn't be read: the arriving items whose drawn order against their neighbours
    /// changed since the landing's read, one of which may be the dragged one, so they stay where they are; every arriving
    /// item when no order was read before the grab. Empty without such a drag; nil, said, when the bar can't be read now,
    /// or when stopped.
    private func keptByUnreadGrab(_ env: SwapEnvironment, generation: Int) async -> Set<String>? {
        let kept = await Self.unreadGrabKept(env)
        guard isCurrent(generation) else { return nil }
        guard let kept else {
            env.show("eye.slash", Self.barHiddenText)
            return nil
        }
        return kept
    }

    /// The arriving items an unread grab may have moved (keptByUnreadGrab); nil when the bar's order can't be read now.
    static func unreadGrabKept(_ env: SwapEnvironment) async -> Set<String>? {
        guard let memory = SwapMemory.load(), memory.unknownGrab else { return [] }
        // The bar's reads are by canonical identifier.
        let arriving = Set(SwapSections.arriving(memory).map(MenuBarItemTag.canonicalPersistentIdentifier))
        guard let landed = memory.landedOrder else { return arriving }
        guard let now = await env.drawnOrder() else { return nil }
        return SwapSections.reordered(before: landed, now: now, among: arriving)
    }

    /// What the swap back could confirm, item by item (confirmBack).
    struct Seen {
        /// Not drawn again.
        var missing: Set<String> = []
        /// Inline before the swap, in macOS's overflow now.
        var overflowed: Set<String> = []
        /// No longer held by the item cache: the app quit.
        var uncached: Set<String> = []
        /// Expected items that couldn't be checked because no read of the bar succeeded, kept by ID so display-time
        /// screening omits locked items without leaking their count.
        var unreadItems: Set<String> = []
    }

    /// Polls, up to 16 times (4 s), until each expected item is drawn again where it was before the swap: inline if it was inline,
    /// either way if it was in macOS's overflow. Nil when stopped.
    private func confirmBack(_ env: SwapEnvironment, expected: [String: SwapPlace], generation: Int) async -> Seen? {
        var pending = expected
        var last: [String: SwapPlace]?
        for _ in 0 ..< 16 where !pending.isEmpty {
            try? await Task.sleep(for: confirmPause)
            guard isCurrent(generation) else { return nil }
            if let read = await env.drawn(Set(pending.keys)) {
                pending = pending.filter { read[$0.key]?.satisfies($0.value) != true }
                last = read
            }
            guard isCurrent(generation) else { return nil }
        }
        guard let last else { return Seen(unreadItems: Set(pending.keys)) }
        var seen = Seen()
        for (item, before) in pending {
            switch last[item] {
            case nil: seen.uncached.insert(item)
            case .overflow where before == .inline: seen.overflowed.insert(item)
            default: seen.missing.insert(item)
            }
        }
        return seen
    }

    /// The two groups traded back as they are, for a swap with no memory: an older version's.
    static func groupsTraded(_ layout: SwapLayout, canHide: (String) -> Bool) -> SwapLayout {
        let order = MenuBarManager.transmutedOrder(layout.order, canHide: canHide)
        return SwapLayout(sectionMap: MenuBarManager.sectionMap(for: order), order: order)
    }

    static var swappedBackText: String {
        String(localized: "Swapped back")
    }

    static var hiddenLockedText: String {
        String(localized: "Hidden is locked")
    }

    static var backUnsavedText: String {
        String(localized: "Rebrab couldn’t save the swapped-back sections, so it kept the swap. Swap back again in a moment.")
    }

    static var unverifiedBackText: String {
        String(localized: "Swapped back. Rebrab had no record of this swap, so check where your items are.")
    }

    /// What a swap back says: "Swapped back", then each unscreened thing it couldn't confirm or left where it was,
    /// plus at most one generic note covering any screened (locked) items or apps across all buckets so feedback never
    /// reveals how many locked items were involved (Sol S3).
    static func backText(
        _ memory: SwapMemory,
        kept: Set<String>,
        seen: Seen,
        unchecked: Set<String>,
        isScreened: (String) -> Bool = { _ in false },
        isAppScreened: (String) -> Bool = { _ in false },
        name: (String) -> String,
        appName: (String, String) -> String = { _, fallback in fallback }
    ) -> String {
        var hasScreened = false
        func unscreened(_ set: Set<String>) -> Set<String> {
            let kept = set.filter { !isScreened($0) }
            if kept.count != set.count { hasScreened = true }
            return kept
        }
        let openUnread = unscreened(seen.unreadItems)
        let missing = unscreened(seen.missing), overflowed = unscreened(seen.overflowed)
        let uncached = unscreened(seen.uncached), openUnchecked = unscreened(unchecked), openKept = unscreened(kept)
        let openUnnamed = memory.unnamedApps.filter { !isAppScreened($0.key) }
        if openUnnamed.count != memory.unnamedApps.count { hasScreened = true }

        var notes: [String] = []
        if openUnread.count == 1 { notes.append(String(localized: "Rebrab couldn’t read the menu bar, so it couldn’t check that 1 item is shown again.")) }
        if openUnread.count > 1 { notes.append(String(localized: "Rebrab couldn’t read the menu bar, so it couldn’t check that \(openUnread.count) items are shown again.")) }
        if missing.count == 1 { notes.append(String(localized: "1 item isn’t shown yet.")) }
        if missing.count > 1 { notes.append(String(localized: "\(missing.count) items aren’t shown yet.")) }
        notes += backNamedNotes(overflowed: overflowed, uncached: uncached, unchecked: openUnchecked, unnamedApps: openUnnamed, kept: openKept, hadLandedOrder: memory.landedOrder != nil, name: name, appName: appName)
        if hasScreened { notes.append(String(localized: "A locked item couldn’t be confirmed or stayed where it was.")) }
        guard !notes.isEmpty else { return swappedBackText }
        return String(localized: "Swapped back.") + " " + notes.joined(separator: " ")
    }

    private static func backNamedNotes(overflowed: Set<String>, uncached: Set<String>, unchecked: Set<String>, unnamedApps: [String: String], kept: Set<String>, hadLandedOrder: Bool, name: (String) -> String, appName: (String, String) -> String) -> [String] {
        let keptNotes = !hadLandedOrder
            ? named(kept, name: name, one: { String(localized: "\($0) stayed where it is: an item dragged while swapped couldn’t be read before Rebrab saw the bar’s order.") }, many: { String(localized: "\($0) stayed where they are: an item dragged while swapped couldn’t be read before Rebrab saw the bar’s order.") })
            : named(kept, name: name, one: { String(localized: "\($0) stayed where it is: an item dragged while swapped couldn’t be read, and its order changed.") }, many: { String(localized: "\($0) stayed where they are: an item dragged while swapped couldn’t be read, and their order changed.") })
        return named(overflowed, name: name, one: { String(localized: "\($0) came back behind the menu bar’s overflow.") }, many: { String(localized: "\($0) came back behind the menu bar’s overflow.") })
            + named(uncached, name: name, one: { String(localized: "\($0) isn’t running now.") }, many: { String(localized: "\($0) aren’t running now.") })
            + named(unchecked, name: name, one: { String(localized: "Rebrab couldn’t check where \($0) is: it wasn’t running when you swapped.") }, many: { String(localized: "Rebrab couldn’t check where \($0) are: they weren’t running when you swapped.") })
            + named(Set(unnamedApps.map { appName($0.key, $0.value) }), name: { $0 }, one: { String(localized: "\($0) kept its items where they were: one was dragged while swapped, and Rebrab can’t tell which.") }, many: { String(localized: "\($0) kept their items where they were: some were dragged while swapped, and Rebrab can’t tell which.") })
            + keptNotes
    }

    /// One note naming items: one's wording for one, many's for several, listed by name.
    private static func named(_ items: Set<String>, name: (String) -> String, one: (String) -> String, many: (String) -> String) -> [String] {
        let names = items.map(name).sorted()
        guard let first = names.first else { return [] }
        return [names.count == 1 ? one(first) : many(names.formatted(.list(type: .and)))]
    }
}

// MARK: The user's moves

extension SwapController {
    /// When the user last committed a Layout edit: a landing that began before it yields (userOrderedVisible).
    static var lastLayoutEdit: ContinuousClock.Instant?

    /// A Layout edit committed (OverflowOrderPolicy.commitPaneOrder): what it moved is the user's, whether or not a write
    /// then changes a row, and a landing still converging yields to it.
    static func noteLayoutCommit(moved: Set<String>) {
        lastLayoutEdit = .now
        UserMoveLog.note(moved)
        noteMovedByUser(moved)
    }

    /// Called by the order writer after each write: an explicit edit that isn't the swap's own is the user's (Layout), and
    /// the items it moved keep their place.
    static func noteWrittenByEdit() {
        guard ExplicitLayoutEdit.isActive, !SwapWriteScope.active, !EditScope.moved.isEmpty else { return }
        noteMovedByUser(EditScope.moved)
    }

    /// Items the user moved while swapped, kept whenever a memory exists.
    static func noteMovedByUser(_ identifiers: Set<String>) {
        guard !identifiers.isEmpty else { return }
        SwapMemory.update { $0.movedByUser.formUnion(identifiers.map(MenuBarItemTag.canonicalPersistentIdentifier)) }
    }

    /// A ⌘-drag while swapped, with what it grabbed: each item's identifier and app name, and whether it is unnamed (an
    /// Item-N key, which can name another item later). Nil when the grab couldn't be read, even from where it was
    /// grabbed. A named item keeps its place; an unnamed one's app keeps all its items where they are; after an unread
    /// grab the swap back keeps the arriving items whose order changed (keptByUnreadGrab).
    static func noteDrag(grabbed: [(identifier: String, appName: String, isUnnamed: Bool)]?) {
        guard let grabbed, !grabbed.isEmpty else {
            SwapMemory.update { $0.unknownGrab = true }
            return
        }
        noteMovedByUser(Set(grabbed.filter { !$0.isUnnamed }.map(\.identifier)))
        let unnamed = grabbed.filter(\.isUnnamed)
        guard !unnamed.isEmpty else { return }
        SwapMemory.update { memory in
            for item in unnamed { memory.unnamedApps[SwapSections.app(of: item.identifier)] = item.appName }
        }
    }
}
