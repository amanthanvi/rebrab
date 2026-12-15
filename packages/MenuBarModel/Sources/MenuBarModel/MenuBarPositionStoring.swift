//
//  MenuBarPositionStoring.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

/// A parsed status: key from the preferred-position table.
public struct PositionStatusKey: Equatable, Sendable {
    /// The owning app's bundle identifier, or the display name it registered
    /// under. The key alone cannot say which of the two it holds.
    public let owner: String

    /// The item identifier, matching the item's tag.title.
    public let identifier: String

    public init(owner: String, identifier: String) {
        self.owner = owner
        self.identifier = identifier
    }
}

/// The preferred-position table the menu bar host sorts by, and the rules for
/// reading it.
///
/// Writes here are cursor-free and work while the bar is concealed, so move
/// paths prefer them over the drag engine. The host rewrites the file
/// continuously, so callers re-read before writing.
@MainActor
public protocol MenuBarPositionStoring: Sendable {
    // MARK: Reading

    /// The host's current sort weights, keyed as the host keys them.
    func currentPositions() -> [String: Int]

    /// The key item is stored under, or nil when the table has no slot for it.
    ///
    /// Resolution needs the surrounding context because a key names its owner
    /// ambiguously: existingKeys and liveItems are what disambiguate an
    /// item from a sibling registered under the same owner.
    func resolveKey(
        for item: MenuBarItem,
        existingKeys: [String],
        positions: [String: Int],
        liveItems: [MenuBarItem]
    ) -> String?

    /// Parses status:<owner>::<identifier>, or nil when the key is a
    /// module: key or otherwise not in that form.
    func parseStatusKey(_ key: String) -> PositionStatusKey?

    /// Whether weight is one the hiding backend parks items at, rather than
    /// an ordinary position on the bar.
    func isParkedWeight(_ weight: Int) -> Bool

    /// When the last edit's targets refused only because an app's order hadn't stood long enough yet, the instant
    /// it will have: the caller sleeps until then, walks the bar again and runs the edit once more. Taken once.
    func takeSettleDeadline() -> ContinuousClock.Instant?

    /// Whether an edit of items must pair from a list walked just before it (an app known only by position).
    func needsFreshWalk(for items: [MenuBarItem]) -> Bool

    /// Ends the retry a takeSettleDeadline caller ran (or gave up on): refusals kept for it are told, then forgotten.
    func endRetry()

    // MARK: Writing

    /// Writes item's weight so the host sorts it into destination,
    /// reporting whether a write was made.
    @discardableResult
    func move(
        item: MenuBarItem,
        to destination: MoveDestination,
        liveItems: [MenuBarItem],
        experimentalSystemItemHiding: Bool
    ) -> Bool

    /// move(item:to:liveItems:experimentalSystemItemHiding:) with authority
    /// over segments that contain an item whose position key cannot be
    /// resolved. See
    /// applyOrder(desiredOrder:liveItems:experimentalSystemItemHiding:mayRewriteAroundUnplaceableItems:):
    /// without the authority the move's segment-respace rung declines and the
    /// caller falls back to the cursor-using drag.
    @discardableResult
    func move(
        item: MenuBarItem,
        to destination: MoveDestination,
        liveItems: [MenuBarItem],
        experimentalSystemItemHiding: Bool,
        mayRewriteAroundUnplaceableItems: Bool
    ) -> Bool

    /// Rewrites weights so the host sorts liveItems into desiredOrder,
    /// returning the keys written. Empty means nothing needed changing.
    func applyOrder(
        desiredOrder: [String],
        liveItems: [MenuBarItem],
        experimentalSystemItemHiding: Bool
    ) -> [String]

    /// Spreads desiredOrder's weights back out after they have bunched up.
    ///
    /// Repeated midpoint writes run out of room between neighbours, at which
    /// point a group reads as interleaved even though the order is right.
    /// Respacing restores the gaps without changing the sequence.
    func respaceOrder(
        desiredOrder: [String],
        liveItems: [MenuBarItem],
        experimentalSystemItemHiding: Bool
    ) -> [String]

    /// applyOrder(desiredOrder:liveItems:experimentalSystemItemHiding:)
    /// with authority over segments that contain an item whose position key
    /// cannot be resolved.
    ///
    /// Declined by default, since rewriting around such an item moves its
    /// neighbours. Callers answering an explicit request pass true.
    func applyOrder(
        desiredOrder: [String],
        liveItems: [MenuBarItem],
        experimentalSystemItemHiding: Bool,
        mayRewriteAroundUnplaceableItems: Bool
    ) -> [String]

    /// respaceOrder(desiredOrder:liveItems:experimentalSystemItemHiding:)
    /// with authority over segments that contain an item whose position key
    /// cannot be resolved. See
    /// applyOrder(desiredOrder:liveItems:experimentalSystemItemHiding:mayRewriteAroundUnplaceableItems:).
    func respaceOrder(
        desiredOrder: [String],
        liveItems: [MenuBarItem],
        experimentalSystemItemHiding: Bool,
        mayRewriteAroundUnplaceableItems: Bool
    ) -> [String]

    /// Breaks a weight shared by two or more live icons of one app.
    ///
    /// Tied icons swap places between passes. The leading icon keeps the
    /// weight and the rest step away in rendered order. Returns the keys written.
    func breakTiedSiblingWeights(liveItems: [MenuBarItem]) -> [String]

    /// Carries a same-app cluster across the section divider destination
    /// names in one write, so the cluster never splits. Reports whether a
    /// write was made.
    @discardableResult
    func moveClusterAcrossDivider(
        _ items: [MenuBarItem],
        to destination: MoveDestination,
        liveItems: [MenuBarItem]
    ) -> Bool

    /// Orders Thaw's own control items, naming opaqueVisibleKeys so the
    /// permutation does not hand their slots away.
    func applyControlItemOrder(
        desiredOrder: [MenuBarItem],
        opaqueVisibleKeys: [String],
        liveItems: [MenuBarItem]
    ) -> [String]

    /// Whether this process may reach the host's position table. Without
    /// consent cfprefsd refuses every read, so callers skip the store path.
    func positionsDomainIsAccessible() -> Bool
    /// Reads the table rounded to whole points: a read-only view, for callers
    /// that prune it rather than sort by it. Writes go through
    /// patchPositions(_:hold:) and removePositions(_:hold:), never back
    /// through this view.
    func readPositions() -> [String: Int]

    /// The table's raw values, half points included, for a caller that must
    /// put values back exactly (a rollback).
    func readRawPositions() -> [String: Double]

    /// Values for the app's own keys that bring its icon onto a full bar from
    /// macOS's overflow, without moving anyone else's item; nil when the icon
    /// is drawn or there is no slot for it.
    func ownIconPlacement() -> [String: Double]?

    /// Writes the named entries and nothing else, as raw values, so entries a
    /// caller does not name keep their values exactly (half points included).
    /// The hold must still be the writer's: a hold taken over as stale is
    /// refused. Returns the keys written.
    ///
    /// Synchronous: the caller already holds the write lane (waiting for it
    /// is where a write suspends), and the store's own writer holds the
    /// cross-process lock only from its read to its read-back.
    func patchPositions(_ values: [String: Double], hold: PositionWriteHold) throws -> [String]

    /// Deletes the named entries. Leaving a key out of a write never deletes
    /// it; this is the only way to. Returns the keys removed.
    func removePositions(_ keys: Set<String>, hold: PositionWriteHold) throws -> [String]

    // MARK: Keys proven to name no icon

    /// Whether key has been settled as naming nothing that renders.
    ///
    /// Recovering such a key would re-materialize a phantom item, so the
    /// recovery paths consult this before reserving a slot for one.
    func isProvenAbsent(_ key: String) -> Bool

    /// Records a capture pass, returning the keys it retired.
    ///
    /// seen clears prior strikes; blank adds one. A key is only settled
    /// after repeat evidence, because an app that is merely slow to draw would
    /// otherwise lose its position.
    @discardableResult
    func recordAbsenceEvidence(seen: Set<String>, blank: Set<String>) -> Set<String>

    /// Forgets everything settled this launch.
    func resetAbsenceEvidence()
}

/// Proof that a writer holds the app's one write lane, checked by the store
/// at each write (ADR 0014, Writer). A hold the lane has since given to
/// someone else, as a stale takeover does, fails the check.
public struct PositionWriteHold: Sendable, CustomStringConvertible {
    /// What holds the lane, for the log.
    public let label: String
    private let isCurrent: @MainActor @Sendable () -> Bool

    public init(label: String, isCurrent: @escaping @MainActor @Sendable () -> Bool) {
        self.label = label
        self.isCurrent = isCurrent
    }

    /// Whether the lane is still this writer's.
    @MainActor
    public var isValid: Bool {
        isCurrent()
    }

    /// Throws when the lane is no longer this writer's.
    @MainActor
    public func check() throws {
        guard isCurrent() else { throw PositionWriteRefusal.staleHold(label) }
    }

    public var description: String {
        "hold(\(label))"
    }

    /// The hold of the write running in this task, for store methods whose
    /// signature carries none (the ordering writes). The app's permitted store
    /// sets it around each write it forwards.
    @TaskLocal public static var current: PositionWriteHold?

    /// Whether a write running now may go ahead: no hold is in force, or the one in force is still valid.
    @MainActor
    public static var currentIsValid: Bool {
        current?.isValid ?? true
    }
}

/// Why a store refused a write.
public enum PositionWriteRefusal: Error, Equatable, Sendable {
    /// The hold was taken over; its holder's later writes are refused.
    case staleHold(String)
    /// The store cannot write this way.
    case unsupported
}

public extension MenuBarPositionStoring {
    /// Stores that keep no history of the bar never ask for a wait.
    func takeSettleDeadline() -> ContinuousClock.Instant? {
        nil
    }

    /// Stores that pair nothing by position need no walk first.
    func needsFreshWalk(for _: [MenuBarItem]) -> Bool {
        false
    }

    /// Stores that never ask for a wait keep nothing for a retry.
    func endRetry() { /* Nothing kept. */ }

    /// Stores that keep whole points have no other values.
    func readRawPositions() -> [String: Double] {
        readPositions().mapValues(Double.init)
    }

    /// Stores without a bar to read have no placement to offer.
    func ownIconPlacement() -> [String: Double]? {
        nil
    }

    /// In-memory and test stores have no patch path; they refuse.
    func patchPositions(_: [String: Double], hold _: PositionWriteHold) throws -> [String] {
        throw PositionWriteRefusal.unsupported
    }

    /// In-memory and test stores have no remove path; they refuse.
    func removePositions(_: Set<String>, hold _: PositionWriteHold) throws -> [String] {
        throw PositionWriteRefusal.unsupported
    }

    /// In-memory and test stores are always reachable; only the runtime store
    /// over the protected group container can be denied.
    func positionsDomainIsAccessible() -> Bool {
        true
    }

    /// In-memory and test stores have no cluster write; they decline it.
    @discardableResult
    func moveClusterAcrossDivider(
        _: [MenuBarItem],
        to _: MoveDestination,
        liveItems _: [MenuBarItem]
    ) -> Bool {
        false
    }

    /// Default authority: decline, which older published conformers must keep
    /// meaning.
    func applyOrder(
        desiredOrder: [String],
        liveItems: [MenuBarItem],
        experimentalSystemItemHiding: Bool,
        mayRewriteAroundUnplaceableItems _: Bool
    ) -> [String] {
        applyOrder(
            desiredOrder: desiredOrder,
            liveItems: liveItems,
            experimentalSystemItemHiding: experimentalSystemItemHiding
        )
    }

    /// See the applyOrder default above.
    func respaceOrder(
        desiredOrder: [String],
        liveItems: [MenuBarItem],
        experimentalSystemItemHiding: Bool,
        mayRewriteAroundUnplaceableItems _: Bool
    ) -> [String] {
        respaceOrder(
            desiredOrder: desiredOrder,
            liveItems: liveItems,
            experimentalSystemItemHiding: experimentalSystemItemHiding
        )
    }

    /// See the applyOrder default above.
    @discardableResult
    func move(
        item: MenuBarItem,
        to destination: MoveDestination,
        liveItems: [MenuBarItem],
        experimentalSystemItemHiding: Bool,
        mayRewriteAroundUnplaceableItems _: Bool
    ) -> Bool {
        move(
            item: item,
            to: destination,
            liveItems: liveItems,
            experimentalSystemItemHiding: experimentalSystemItemHiding
        )
    }
}
