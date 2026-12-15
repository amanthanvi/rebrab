//
//  MechanismPositionStore+Refusals.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControlCore
import MenuBarModel

/// Why a Layout edit left an app's unnamed item where it was (ADR 0014, Inventory and identity): Layout says so
/// rather than the item snapping back unexplained.
extension MechanismPositionStore {
    /// Posted on the main actor with a `LayoutBarFeedbackCenter.Refusal` as its object.
    nonisolated static let unnamedItemRefused = Notification.Name("RebrabUnnamedItemRefused")

    /// Where refusals are posted: the default center, or a test's own, so one suite's refusals don't reach another's.
    @TaskLocal static var refusalCenter = NotificationCenter.default

    /// Process lookup for pairing and renumbered-app notices. Tests override it to simulate recycled PIDs (Sol S1, S2).
    @TaskLocal static var runningAppForPID: (@MainActor (Int32) -> (bundleID: String?, localizedName: String?)?)?

    /// Resolves a running process's bundle ID and localized name for PID verification.
    static func lookupRunningApp(pid: Int32) -> (bundleID: String?, localizedName: String?)? {
        guard pid > 0 else { return nil }
        if let override = runningAppForPID { return override(pid) }
        return NSRunningApplication(processIdentifier: pid).map { ($0.bundleIdentifier, $0.localizedName) }
    }

    /// Live Accessibility trust guard for under-lock table writes (wringer 01#6, Opus R16).
    func underLockTrustGuard() -> @Sendable () throws -> Void {
        LiveAccessibilityTrust.makeUnderLockGuard(isTrusted: mechanism.isAccessibilityTrusted)
    }

    /// Tells Layout why the items the user moved in this explicit edit have no key to write, for those whose
    /// app has Item-N keys and no certain pairing with its drawn items. Nothing outside an explicit edit.
    func reportUnnamedRefusals(for items: [MenuBarItem], in table: PositionTable, peers: [MenuBarItem]) {
        guard ExplicitLayoutEdit.isActive, let snapshot = barSnapshot() else { return }
        for item in items where resolve(item, in: table, peers: peers) == nil {
            guard let refusal = unnamedKey(of: item, at: Self.locationCandidates(for: item), snapshot: snapshot, table: table)?.refusal
            else { continue }
            diagLog.info("item not moved: its app's keys can't be paired with its drawn items (\(Self.unnamedRefusalLogToken(refusal)))")
            let notice = Self.layoutRefusal(itemName: MenuBarItemDisplayName.displayName(for: item), reason: refusal)
            postRefusal(notice.naming(items: [item.uniqueIdentifier], owners: item.tag.namespace.bundleIdentifier.map { [$0] } ?? []))
            if SwapWriteScope.arriving.contains(item.canonicalIdentifier) {
                SwapLandingReport.noteRefused(String(localized: "its app’s items can’t be told apart"), items: [item.canonicalIdentifier])
            }
            return
        }
    }

    /// The changes of a plan the writer running now may make. A swap's landing changes the arriving items' keys and
    /// nothing else: a plan that reaches any other key, a respace or a per-item move included, is refused whole
    /// (SwapWriteScope.Refused), before anything is trimmed. An automatic pass, and the testing write scope, leave the
    /// keys that aren't theirs alone.
    static func permittedChanges(_ changes: [PositionChange]) throws -> [PositionChange] {
        try SwapWriteScope.check(changes.map(\.key.rawValue))
        try OrganizeWriteScope.check(changes.map(\.key.rawValue))
        if let protection = SpacerOrderProtection.current {
            let blocked = changes.map(\.key).filter { protection.forbids($0, ownLocation: OrderWriteOrigin.ownLocation) }
            guard blocked.isEmpty else { throw RespacesFixedKey(keys: blocked) }
        }
        return TestingWriteScope.allowedChanges(OrderWriteOrigin.allowedChanges(changes))
    }

    /// One planning pass of a write, under the writer lock (round 6 on #62). Under a swap's landing the keys it may change
    /// are the arriving items' as this write's own pairing resolves them now (arriving), not as any earlier read did: a
    /// positional key that has passed to a sibling since is the sibling's, and stays fixed.
    static func swapScoped(
        _ current: PositionTable,
        plan: (PositionTable) throws -> [PositionChange],
        arriving: ((PositionTable) -> [String: String])?,
        allowance: SwapAllowance
    ) throws -> [PositionChange] {
        allowance.byKey = SwapWriteScope.active ? arriving?(current) ?? [:] : [:]
        // Under Organize the named items' keys, as this write's pairing resolves them now (OrganizeWriteScope).
        let organized = OrganizeWriteScope.active ? arriving.map { Set($0(current).keys) } : nil
        return try SwapWriteScope.$keys.withValue(Set(allowance.byKey.keys)) {
            try OrganizeWriteScope.$locked.withValue(organized) { try permittedChanges(plan(current)) }
        }
    }

    /// The arriving items among items, by the keys this write's pairing gives them in table: an item whose key isn't
    /// certain (ambiguous, or its app renumbered) has none, so nothing may write it.
    func swapArrivingKeys(_ items: [MenuBarItem], in table: PositionTable, peers: [MenuBarItem]) -> [String: String] {
        var byKey: [String: String] = [:]
        for item in items where SwapWriteScope.arriving.contains(item.canonicalIdentifier) || OrganizeWriteScope.isNamed(item) {
            if let key = resolve(item, in: table, peers: peers) { byKey[key.rawValue] = item.canonicalIdentifier }
        }
        return byKey
    }

    /// Why a write was refused, in the swap's words (SwapController.landingText).
    static func swapRefusalReason(_ error: any Error) -> String {
        switch error {
        case is SwapWriteScope.Refused, is RespacesFixedKey:
            String(localized: "placing it would have moved other items")
        case is PassesOutsideKey:
            String(localized: "placing it would have passed another item")
        case is PassesUnknownItem:
            String(localized: "an item Rebrab can’t place stands next to it")
        case is UnnamedItemsRenumbered:
            String(localized: "its app renumbered its items")
        default:
            String(localized: "the order couldn’t be written")
        }
    }

    /// Tells Layout the bar is hidden (HiddenBarGate.refusal), once for an edit that would write several times: not
    /// again within two seconds.
    func postHiddenBarRefusal() {
        // Told now or within the last two seconds: a landing's own caller doesn't tell it again.
        SwapLandingReport.notePosted()
        if let last = hiddenBarRefusedAt, last.duration(to: .now) < .seconds(2) { return }
        hiddenBarRefusedAt = .now
        postRefusal(HiddenBarGate.refusal)
    }

    /// Tells Layout, or, inside an edit (editing), keeps it until the edit's last attempt.
    func postRefusal(_ refusal: LayoutBarFeedbackCenter.Refusal) {
        SwapLandingReport.notePosted()
        if unnamed.deferred != nil {
            unnamed.deferred?.append(refusal)
        } else {
            Self.refusalCenter.post(name: Self.unnamedItemRefused, object: refusal)
        }
    }

    /// What Layout shows for an unnamed item it couldn't move.
    nonisolated static func layoutRefusal(itemName: String, reason: UnnamedItems.Refusal) -> LayoutBarFeedbackCenter.Refusal {
        LayoutBarFeedbackCenter.Refusal(
            title: String(
                localized: "Couldn’t move “\(itemName)”",
                comment: "Title shown when an unnamed menu bar item couldn't be moved"
            ),
            message: explanation(for: reason)
        )
    }

    nonisolated static func explanation(for reason: UnnamedItems.Refusal) -> String {
        let unnamed = String(
            localized: "Its app doesn’t give its menu bar items names Rebrab can read, so Rebrab tells them apart by where they’re drawn.",
            comment: "First sentence of the explanation when an unnamed menu bar item couldn't be moved"
        )
        let why = switch reason {
        case .sharedLocation:
            String(
                localized: "Two running copies of the app share those numbers, so their items can’t be told apart.",
                comment: "Why an unnamed menu bar item couldn't be moved: two copies of its app run"
            )
        case .countMismatch:
            String(
                localized: "macOS remembers a different number of its items than the app shows now, so they can’t be matched.",
                comment: "Why an unnamed menu bar item couldn't be moved: the app shows another number of items than macOS remembers"
            )
        case .inOverflow:
            String(
                localized: "Some of them are behind the menu bar’s overflow, where their order is unknown.",
                comment: "Why an unnamed menu bar item couldn't be moved: some of the app's items are in the overflow"
            )
        case .notDrawn:
            String(
                localized: "None of them is on the menu bar right now, so their order can’t be read. Show them, then try again.",
                comment: "Why an unnamed menu bar item couldn't be moved: none of the app's items is drawn (hidden)"
            )
        case .orderMismatch:
            String(
                localized: "macOS’s saved order for them doesn’t match where the menu bar draws them.",
                comment: "Why an unnamed menu bar item couldn't be moved: the saved order and the bar disagree"
            )
        case .settling:
            String(
                localized: "The menu bar hasn’t caught up with the last change yet. Try again in a moment.",
                comment: "Why an unnamed menu bar item couldn't be moved: macOS hasn't laid out the bar yet"
            )
        case .renumbered:
            String(
                localized: "The app just restarted or changed its items, which can renumber them. Try again.",
                comment: "Why an unnamed menu bar item couldn't be moved: the app renumbered its items"
            )
        }
        // Two copies of the app is no question of names.
        return reason == .sharedLocation ? why : "\(unnamed) \(why)"
    }

    /// Refuses a plan whose keys were resolved by pairing (unnamedKey) when that pairing no longer holds under
    /// the writer's lock: stamps are the records the plan's own keys were paired under, captured when the plan
    /// chose them. Refused when two keys at one location were paired under different reads, or when, on a fresh
    /// read of the bar (one per write, reused by its retries) or the table read under the lock (current), the
    /// app has another process or number of items, orders its keys differently, or doesn't pair them at all.
    func requireUnrenumbered(_ stamps: [ItemKey: UnnamedPairing.Stamp], in current: PositionTable) throws {
        guard !stamps.isEmpty else { return }
        let byLocation = Dictionary(grouping: stamps.values, by: \.location)
        let split = byLocation.filter { Set($0.value).count > 1 }.compactMap(\.value.first)
        guard split.isEmpty else { throw UnnamedItemsRenumbered(stamps: split) }
        if unnamed.lockedBar == nil { unnamed.lockedBar = try? mechanism.control.reader.snapshot() }
        guard let fresh = unnamed.lockedBar else {
            throw UnnamedItemsRenumbered(stamps: byLocation.values.compactMap(\.first).sorted { $0.location < $1.location })
        }
        let changed = byLocation.values.compactMap(\.first).filter { !$0.holds(on: fresh, in: current) }
        guard changed.isEmpty else { throw UnnamedItemsRenumbered(stamps: changed.sorted { $0.location < $1.location }) }
    }

    /// Tells Layout that an edit's write was refused because an app's items may have been renumbered since they
    /// were paired. Nothing outside an explicit edit.
    func reportRenumbered(_ error: UnnamedItemsRenumbered, allowance: SwapAllowance? = nil) {
        guard ExplicitLayoutEdit.isActive, let stamp = error.stamps.first else { return }
        let liveApp = Self.lookupRunningApp(pid: stamp.ownerPID)
        // Compare live bundle IDs ONLY against a captured bundle ID; a location string (which may be a bare
        // executable name) never stands in for a bundle ID, so a recycled PID cannot adopt another app's name (Sol S1, S2).
        let liveMatchesStamp: Bool = if let stampedBundle = stamp.ownerBundleID, let liveApp {
            liveApp.bundleID == stampedBundle
        } else {
            false
        }
        let name = (liveMatchesStamp ? liveApp?.localizedName : nil) ?? stamp.ownerDisplayName ?? stamp.location
        var notice = Self.layoutRefusal(itemName: name, reason: .renumbered)
        // Carry original owner/item identity from pairing or the write's allowance map rather than guessing
        // from unrelated running apps sharing an executable basename or a recycled PID (Sol S2, Opus N2).
        let allowanceItems = allowance?.byKey.compactMap { key, itemID in
            ItemKey(key).location == stamp.location ? itemID : nil
        } ?? []
        let items = ([stamp.itemIdentifier].compactMap { $0 }) + allowanceItems
        let verifiedLiveBundle = liveMatchesStamp ? liveApp?.bundleID : nil
        let owners = [stamp.ownerBundleID ?? verifiedLiveBundle, stamp.location].compactMap { $0 }
        notice = notice.naming(items: items, owners: owners)
        // A swap's landing fails closed for an owner it can't resolve; any other refusal screens by what it names.
        notice.screenTarget?.failClosedWhenOwnerUnresolved = SwapWriteScope.active
        postRefusal(notice)
    }

    struct UnnamedItemsRenumbered: Error {
        var stamps: [UnnamedPairing.Stamp]
    }
}

/// The store's pairing state: the mappings of the last bar and table read, and what each app looked like then.
/// A later read whose app relaunched or changed its items refuses once (UnnamedItems).
struct UnnamedPairing {
    /// What a key was paired under: its app's process and item count and the location's key order at that read.
    struct Stamp: Hashable {
        var location: String
        var ownerPID: Int32
        var drawnCount: Int
        var keyOrder: [ItemKey]
        /// Original item, bundle, and display name captured at pairing time for swap refusal screening (excluded from
        /// equality/hashing so sibling items paired in the same read still collapse in `requireUnrenumbered`).
        var itemIdentifier: String?
        var ownerBundleID: String?
        var ownerDisplayName: String?

        init(
            location: String,
            mapping: UnnamedItems.Mapping,
            itemIdentifier: String? = nil,
            ownerBundleID: String? = nil,
            ownerDisplayName: String? = nil
        ) {
            self.location = location
            ownerPID = mapping.ownerPID ?? 0
            drawnCount = mapping.drawnCount
            keyOrder = mapping.keyOrder
            self.itemIdentifier = itemIdentifier
            self.ownerBundleID = ownerBundleID
            self.ownerDisplayName = ownerDisplayName
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.location == rhs.location
                && lhs.ownerPID == rhs.ownerPID
                && lhs.drawnCount == rhs.drawnCount
                && lhs.keyOrder == rhs.keyOrder
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(location)
            hasher.combine(ownerPID)
            hasher.combine(drawnCount)
            hasher.combine(keyOrder)
        }

        /// Whether the pairing still holds on bar with table: same process, same number of items, the same key
        /// order, and the two still pair (no overflow, no overlap, no interleaving the bar doesn't show).
        func holds(on bar: MenuBarSnapshot, in table: PositionTable) -> Bool {
            let mapping = UnnamedItems.mapping(at: location, snapshot: bar, table: table)
            return mapping.refusal == nil && mapping.ownerPID == ownerPID && mapping.drawnCount == drawnCount && mapping.keyOrder == keyOrder
        }
    }

    var cache: (readAt: ContinuousClock.Instant, snapshot: MenuBarSnapshot, table: PositionTable, mappings: [String: UnnamedItems.Mapping])?
    var observations: [String: UnnamedItems.Observation] = [:]
    /// The keys resolved by pairing in the edit running now, and what they were paired under (beginEdit resets it).
    var paired: [ItemKey: Stamp] = [:]
    /// The bar read the edit running now plans from, when it was pinned, and the one its write checks under the lock.
    var pinned: MenuBarSnapshot?
    var pinnedAt: ContinuousClock.Instant?
    var lockedBar: MenuBarSnapshot?
    /// What Layout is to be told once the edit running now has made its last attempt; nil outside an edit.
    var deferred: [LayoutBarFeedbackCenter.Refusal]?
    /// When the last edit's settling targets will have stood, until its caller takes it (takeSettleDeadline).
    var settleDeadline: ContinuousClock.Instant?
    /// The last edit's refusals, kept while its caller may retry; told if the retry can't read the bar.
    var pendingRefusals: [LayoutBarFeedbackCenter.Refusal] = []
    /// The locations whose pairing refused as settling in the edit running now: the only apps it waits for.
    var settling: Set<String> = []
    /// The records keys were paired under, for the keys that were paired.
    func stamps(for keys: some Sequence<ItemKey>) -> [ItemKey: Stamp] {
        Dictionary(keys.compactMap { key in paired[key].map { (key, $0) } }, uniquingKeysWith: { first, _ in first })
    }
}

/// Whether the edit running now is the retry SettledEdit runs after the settle wait: it never asks for another.
enum SettleRetryScope {
    @TaskLocal static var isRetry = false
}

/// The items a fresh walk listed, while an edit runs on that walk (SettledEdit). Every owner the edit names answered
/// it, so an item it doesn't list isn't drawn, whatever its cached frame says; an app too slow to answer, which the
/// edit doesn't name, has its items treated as not drawn too, which only takes them out of the plan. The store pairs
/// no unlisted item by position (unnamedKey) and doesn't count it as on the bar (isDrawn). By name it resolves only
/// where the name can't be a sibling's (unlistedNameHolds: one Item-N key at its location, or listed in macOS's
/// overflow on the edit's bar read), so an overflowed Item-N item still anchors an order. Items known by their own
/// names (named keys, retained concealed items with named keys) resolve by them as before. A cached namesake the
/// walk doesn't list leaves a listed item unambiguous unless it may still exist (namesakeMayRemain: at the item's
/// place, or unless the bar read draws exactly as many items of the two processes as the walk lists for their app; an
/// unlisted item, or no bar read, keeps it ambiguous). Rebrab's own items, the collapsed stand-in divider among them, are never unlisted.
/// MenuBarAgent's own (`.menuBarAgent` items, known by the bar read's identifiers, never paired) are unlisted only when
/// the walk listed MenuBarAgent's named items and no unnamed extra of its; even then one stays drawn while the edit's
/// bar read still shows it (barStillShows). With no bar read nothing is written. Without a walk (nil), nothing changes.
nonisolated enum WalkedScope {
    @TaskLocal static var listed: Listed?

    struct Listed: Sendable {
        /// The walked tags, by window: an item is listed only as the walk had it, its window and its title.
        private let tags: [CGWindowID: [MenuBarItemTag]]
        /// Whether the walk listed MenuBarAgent's own named items, and no unnamed extra of its (which the reconciler
        /// may not have re-seated), so an item of its that the walk doesn't list may be gone.
        let listsMenuBarAgent: Bool

        /// How many items the walk listed for each app.
        private let counts: [MenuBarItemTag.Namespace: Int]

        init(_ walked: [MenuBarItem]) {
            tags = Dictionary(grouping: walked, by: \.windowID).mapValues { $0.map(\.tag) }
            counts = Dictionary(grouping: walked, by: \.tag.namespace).mapValues(\.count)
            listsMenuBarAgent = walked.contains { $0.tag.namespace == .menuBarAgent && !$0.tag.isUnnamedMenuBarAgentExtra }
                && !walked.contains(where: \.tag.isUnnamedMenuBarAgentExtra)
        }

        /// Whether the walk listed one of MenuBarAgent's own items under this bar identifier: raw, or a Chrono control's
        /// stable identity, which is how the walk titles a pinned Control Center control.
        func listsSystemItem(titled identifier: String) -> Bool {
            let stable = ChronoControlIdentity.stableIdentity(forAXIdentifier: identifier)
            return tags.values.contains { $0.contains { $0.namespace == .menuBarAgent && ($0.title == identifier || $0.title == stable) } }
        }

        func count(of namespace: MenuBarItemTag.Namespace) -> Int {
            counts[namespace] ?? 0
        }

        func contains(_ item: MenuBarItem) -> Bool {
            tags[item.windowID]?.contains { $0.matchesIgnoringWindowID(item.tag) } == true
        }
    }

    /// Whether item is one the walk the edit running now pairs from doesn't list; false without a walk.
    static func isUnlisted(_ item: MenuBarItem) -> Bool {
        guard let listed, item.tag.namespace != .menuBarAgent || listed.listsMenuBarAgent,
              (item.sourcePID ?? item.ownerPID) != ProcessInfo.processInfo.processIdentifier
        else { return false }
        return !listed.contains(item)
    }
}

/// The arriving items' keys one write under a swap's landing may change, as its pairing resolved them under the lock, each
/// with the item's canonical identifier: what a refusal names, and what a write that lands clears.
@MainActor
final class SwapAllowance {
    var byKey: [String: String] = [:]

    func items(in changes: [PositionChange]) -> [String] {
        changes.compactMap { byKey[$0.key.rawValue] }
    }
}
