//
//  SwapEnvironment.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The swap's landing, for the writer (MechanismPositionStore): its writes aren't the user's moves, and they may change
/// only the arriving items' keys (rounds 5 and 6 on #62). Outside a landing, nothing. A new app's first icon placed at
/// the New Items marker writes under the same allowlist, its arriving item the icon (ArrivalPlacement, MB-SEC-041).
nonisolated enum SwapWriteScope {
    @TaskLocal static var active = false
    /// The arriving items, by canonical identifier: what the landing places.
    @TaskLocal static var arriving: Set<String> = []
    /// The order-table keys the write running now may change under a landing: the arriving items' keys as that write's
    /// own pairing resolves them under the writer lock (MechanismPositionStore.write). A plan that would change any
    /// other key, a respace included, is refused and writes nothing.
    @TaskLocal static var keys: Set<String> = []

    /// Whether the writer running now may change key: any outside a landing, only the arriving items' inside one.
    static func allows(_ key: String) -> Bool {
        !active || keys.contains(key)
    }

    /// Runs body outside a landing: automatic work it starts writes as any automatic pass does
    /// (ExplicitLayoutEdit.automaticTask).
    static func outside<Result>(_ body: () throws -> Result) rethrows -> Result {
        try $active.withValue(false) { try $arriving.withValue([]) { try $keys.withValue([], operation: body) } }
    }

    /// A landing's write would have changed keys outside its allowlist.
    nonisolated struct Refused: Error, CustomStringConvertible {
        var keys: [String]

        var description: String {
            "the swap writes only the arriving items' keys; this plan changes \(keys.sorted())"
        }
    }

    /// Throws Refused when changes include a key the landing may not change.
    static func check(_ keys: some Sequence<String>) throws {
        let outside = keys.filter { !allows($0) }
        guard outside.isEmpty else { throw Refused(keys: outside) }
    }
}

/// What the writer refused while a landing wrote, by the arriving item's canonical identifier, with why
/// (MechanismPositionStore): the landing's result carries it, so the swap's message names them. A refusal the writer
/// can't attribute to an arriving item isn't noted; the landing then says only that the order isn't shown yet.
@MainActor
final class SwapLandingReport {
    @TaskLocal static var current: SwapLandingReport?

    private(set) var refused: [String: String] = [:]
    /// Arriving items a write placed, by canonical identifier: what the store actually wrote (MB-SEC-041).
    private(set) var placed: Set<String> = []
    /// Whether the store told Layout itself why it refused (the hidden bar, an unnamed item): no one tells it again.
    private(set) var posted = false

    /// A refusal of item; the latest reason for it stands until a write places it.
    func note(_ item: String, _ reason: String) {
        refused[item] = reason
    }

    /// Items a write placed since: their refusals were temporary.
    func clear(_ items: some Sequence<String>) {
        for item in items {
            refused[item] = nil
            placed.insert(item)
        }
    }

    /// A write that didn't happen, for these arriving items, in the landing running now: noted unless the writer already
    /// said why, whose reason is the more exact.
    static func noteSkipped(_ reason: String, items: some Sequence<String>) {
        guard let current else { return }
        for item in items where current.refused[item] == nil {
            current.note(item, reason)
        }
    }

    /// The store told Layout why, in the landing running now.
    static func notePosted() {
        current?.posted = true
    }

    /// A refusal of these arriving items, the ones the refused write was to place, in the landing running now.
    static func noteRefused(_ reason: String, items: some Sequence<String>) {
        guard let current else { return }
        for item in items {
            current.note(item, reason)
        }
    }

    /// Arriving items a write in the landing running now placed.
    static func noteWritten(_ items: some Sequence<String>) {
        current?.clear(items)
    }
}

/// How a landing ended: whether the bar shows the arriving order, and what the writer refused.
nonisolated struct SwapLanding: Equatable, Sendable {
    var confirmed: Bool
    /// Each arriving item the writer refused to place, by canonical identifier, with why.
    var refused: [String: String] = [:]
    /// Each arriving item a write placed, by canonical identifier.
    var placed: Set<String> = []
    /// The landing stopped for the user's own order (a ⌘-drag, a Layout edit): theirs stands.
    var yielded = false
    /// The store told Layout why it refused (SwapLandingReport.posted).
    var posted = false
    /// The bar already showed the arrival where it goes: nothing written (MB-SEC-041).
    var alreadyThere = false

    static let done = SwapLanding(confirmed: true)
}

/// Where the bar draws an item, as a swap reads it: inline on the bar, collapsed into macOS's overflow, or not at all.
nonisolated enum SwapPlace: String, Codable, Sendable {
    case inline
    case overflow
    case hidden

    /// Whether an item drawn here now is back where it was drawn before the swap: an item that was inline must be inline
    /// again; one that was in the overflow may be either.
    func satisfies(_ before: SwapPlace) -> Bool {
        switch before {
        case .inline: self == .inline
        case .overflow: self != .hidden
        case .hidden: true
        }
    }
}

/// The sections and their order, as a swap reads and commits them.
nonisolated struct SwapLayout: Equatable {
    var sectionMap: [String: String]
    var order: [String: [String]]
}

/// The section record as last saved, which a trade back with no swap memory trades (R462 F2).
nonisolated enum SwapSavedRecord: Equatable {
    /// The running layout stands for it: the running controller's record is the one saved, or none was ever saved.
    case running
    /// The saved record's sections and order, which the running controller's no longer are: a commit whose save was
    /// dropped, such as a trade back's, changed only the running one.
    case saved(SwapLayout)
    /// A record was saved, but it can't be read.
    case unreadable
}

/// What the swap reads from and does to the app, so a test drives the toggle against fakes.
@MainActor
struct SwapEnvironment {
    /// Whether the reveal lock still allows the swap it authorized, right before its memory is saved and it commits
    /// (MB-SEC-056). A lock turned on while the swap waited refuses.
    var revealLockAllows: @MainActor () -> Bool = { true }
    /// Whether Zen Mode is off, right before a swap's memory is saved and it commits (MB-REV-016). A swap pressed before
    /// Zen began, or queued behind a swap back, doesn't show Hidden's items once it has.
    var zenAllowsSwapIn: @MainActor () -> Bool = { true }
    /// While the saved layout is held (#474), whether a newer version saved it; nil when it isn't held. Nothing commits.
    var layoutHeld: @MainActor () -> Bool? = { nil }
    /// The sections and order now; nil while they can't be read.
    var layout: @MainActor () -> SwapLayout?
    /// Whether an item may go to Hidden (macOS pins some at the right).
    var canHide: @MainActor (String) -> Bool
    /// Whether a layout is being applied: a profile, a backup restore, Rebuild Saved Layout or a layout reset. A swap
    /// pressed meanwhile is refused.
    var layoutApplying: @MainActor () -> Bool
    /// Whether an explicit Layout edit's order apply is pending: the user's edit, which a swap doesn't trade around.
    var layoutEditPending: @MainActor () -> Bool
    /// Whether MenuBarAgent's bar can be read: not while macOS auto-hides it.
    var barReadable: @MainActor () async -> Bool
    /// For each of the items the item cache holds, where the bar draws it now. An item the cache doesn't hold has no
    /// entry. Nil when the bar can't be read.
    var drawn: @MainActor (Set<String>) async -> [String: SwapPlace]?
    /// Visible's items as the bar draws them now, left to right; nil when the bar can't be read.
    var drawnOrder: @MainActor () async -> [String]?
    /// An item's name, for a message.
    var name: @MainActor (String) -> String
    /// An app's name, for a swap-back note naming apps with unnamed dragged items.
    var appName: @MainActor (_ bundleID: String, _ fallback: String) -> String = { _, fallback in fallback }
    /// Whether an item is behind a reveal lock now, so feedback screens it as data before formatting (Sol S3).
    var isScreened: @MainActor (String) -> Bool = { _ in false }
    /// Whether an app has any item behind a reveal lock now, so feedback screens it as data before formatting (Sol S3).
    var isAppScreened: @MainActor (String) -> Bool = { _ in false }
    /// Waits for the membership reading a ⌘-drag scheduled, so a swap back or a trade back reads the sections it left.
    var membershipSettled: @MainActor () async -> Void
    /// Takes the lane profile applies, restores and Rebuild commit in, and returns how to give it back; nil when the
    /// wait was cancelled.
    var enterLane: @MainActor () async -> (@MainActor () -> Void)?
    /// Closes reveals and stops a pending section-order apply; returns what a pending explicit Layout apply moved.
    var prepare: @MainActor () -> Set<String>
    /// Restores a pending explicit Layout apply paused by ``prepare`` when a swap or swap back exits without committing.
    /// `stopped` is true when a layout apply cancelled the swap (`stop()`), so resumption waits until the lane clears
    /// and runs only if no replacement layout committed.
    var restorePrepared: @MainActor (_ moved: Set<String>, _ stopped: Bool) -> Void = { _, _ in }
    /// Commits sections and order at once, and returns a runner for the work that follows, inside the same edit.
    var commit: @MainActor (SwapLayout) -> (@escaping @MainActor () async -> Void) -> Task<Void, Never>
    /// Prepares the commit scope (position-table read), then rechecks authorization immediately before invoking
    /// ``persistBeforeApply`` and committing membership. Nil falls back to checking ``revealLockAllows`` right before
    /// ``persistBeforeApply`` and ``commit``.
    var commitAuthorized: (@MainActor (
        SwapLayout,
        @MainActor () -> Void
    ) -> ((@escaping @MainActor () async -> Void) -> Task<Void, Never>)?)?
    /// Whether the section record, read back from where it is saved, holds this trade back's membership and order, right
    /// after it committed: a swap's memory goes only then (wringer 01#3). No default, so nothing can pass it unasked.
    var verifyCommitted: @MainActor (SwapSections.TradeBack) -> Bool
    /// The section record as last saved: a trade back with no memory trades it, not the running controller's layout,
    /// which a trade back whose save was dropped already traded (R462 F2). `.running` for a controller that saves no
    /// record of its own.
    var savedRecord: @MainActor () -> SwapSavedRecord = { .running }
    /// Writes Visible's order as a Layout edit moving only the items arriving from Hidden, in the caller's task, and
    /// changing no other key (SwapWriteScope); whether the bar then shows it, and what the writer refused.
    var applyArrivingOrder: @MainActor (Set<String>) async -> SwapLanding
    /// Says what happened (RebrabHUD).
    var show: @MainActor (_ symbol: String, _ text: String) -> Void

    /// Runs the final authorization boundary immediately before persisting swap memory and committing membership.
    func commitIfAuthorized(
        _ layout: SwapLayout,
        persistBeforeApply: @MainActor () -> Void = {}
    ) -> ((@escaping @MainActor () async -> Void) -> Task<Void, Never>)? {
        if let commitAuthorized {
            return commitAuthorized(layout, persistBeforeApply)
        }
        guard revealLockAllows() else { return nil }
        persistBeforeApply()
        return commit(layout)
    }
}
