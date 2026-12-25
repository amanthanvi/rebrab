//
//  PermittedPositionStore.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel

/// The position table as the app sees it: anyone may read, a write needs a
/// ``StoreWritePermit``.
///
/// It wraps whichever store the arrangement mode selects, so Manual's refusal
/// to reorder still applies underneath. Nothing here decides whether a write
/// should happen; it only checks that the caller was let in.
@MainActor
struct PermittedPositionStore {
    let base: any MenuBarPositionStoring

    /// The wrapped store's settle deadline (MenuBarPositionStoring.takeSettleDeadline).
    func takeSettleDeadline() -> ContinuousClock.Instant? {
        base.takeSettleDeadline()
    }

    /// Whether the wrapped store pairs items by position (MenuBarPositionStoring.needsFreshWalk).
    func needsFreshWalk(for items: [MenuBarItem]) -> Bool {
        base.needsFreshWalk(for: items)
    }

    func endRetry() {
        base.endRetry()
    }

    init(wrapping base: any MenuBarPositionStoring) {
        self.base = base
    }

    /// Whether ordering writes are refused underneath, as in manual arrangement.
    var refusesOrdering: Bool {
        base is ReadOnlyPositionStore
    }

    // MARK: Reading

    func currentPositions() -> [String: Int] {
        base.currentPositions()
    }

    func readPositions() -> [String: Int] {
        base.readPositions()
    }

    func readRawPositions() -> [String: Double] {
        base.readRawPositions()
    }

    func ownIconPlacement() -> [String: Double]? {
        base.ownIconPlacement()
    }

    func positionsDomainIsAccessible() -> Bool {
        base.positionsDomainIsAccessible()
    }

    func resolveKey(
        for item: MenuBarItem,
        existingKeys: [String],
        positions: [String: Int],
        liveItems: [MenuBarItem]
    ) -> String? {
        base.resolveKey(for: item, existingKeys: existingKeys, positions: positions, liveItems: liveItems)
    }

    func parseStatusKey(_ key: String) -> PositionStatusKey? {
        base.parseStatusKey(key)
    }

    func isParkedWeight(_ weight: Int) -> Bool {
        base.isParkedWeight(weight)
    }

    func isProvenAbsent(_ key: String) -> Bool {
        base.isProvenAbsent(key)
    }

    // MARK: Writing

    /// Runs one write under the permit's hold, or answers refused once the lane gave that hold to another.
    private func write<Answer>(
        _ name: String,
        permit: borrowing StoreWritePermit,
        refused: Answer,
        _ body: () -> Answer
    ) -> Answer {
        guard permit.isCurrent else {
            Self.refuse(name)
            return refused
        }
        StoreWriteAudit.note(permit, write: name)
        return PositionWriteHold.$current.withValue(permit.writeHold) { body() }
    }

    @discardableResult
    func move(
        item: MenuBarItem,
        to destination: MoveDestination,
        liveItems: [MenuBarItem],
        experimentalSystemItemHiding: Bool,
        permit: borrowing StoreWritePermit
    ) -> Bool {
        write("move", permit: permit, refused: false) {
            base.move(
                item: item,
                to: destination,
                liveItems: liveItems,
                experimentalSystemItemHiding: experimentalSystemItemHiding
            )
        }
    }

    @discardableResult
    func move(
        item: MenuBarItem,
        to destination: MoveDestination,
        liveItems: [MenuBarItem],
        experimentalSystemItemHiding: Bool,
        mayRewriteAroundUnplaceableItems: Bool,
        permit: borrowing StoreWritePermit
    ) -> Bool {
        write("move", permit: permit, refused: false) {
            base.move(
                item: item,
                to: destination,
                liveItems: liveItems,
                experimentalSystemItemHiding: experimentalSystemItemHiding,
                mayRewriteAroundUnplaceableItems: mayRewriteAroundUnplaceableItems
            )
        }
    }

    func applyOrder(
        desiredOrder: [String],
        liveItems: [MenuBarItem],
        experimentalSystemItemHiding: Bool,
        permit: borrowing StoreWritePermit
    ) -> [String] {
        write("applyOrder", permit: permit, refused: []) {
            base.applyOrder(
                desiredOrder: desiredOrder,
                liveItems: liveItems,
                experimentalSystemItemHiding: experimentalSystemItemHiding
            )
        }
    }

    func applyOrder(
        desiredOrder: [String],
        liveItems: [MenuBarItem],
        experimentalSystemItemHiding: Bool,
        mayRewriteAroundUnplaceableItems: Bool,
        permit: borrowing StoreWritePermit
    ) -> [String] {
        write("applyOrder", permit: permit, refused: []) {
            base.applyOrder(
                desiredOrder: desiredOrder,
                liveItems: liveItems,
                experimentalSystemItemHiding: experimentalSystemItemHiding,
                mayRewriteAroundUnplaceableItems: mayRewriteAroundUnplaceableItems
            )
        }
    }

    func respaceOrder(
        desiredOrder: [String],
        liveItems: [MenuBarItem],
        experimentalSystemItemHiding: Bool,
        permit: borrowing StoreWritePermit
    ) -> [String] {
        write("respaceOrder", permit: permit, refused: []) {
            base.respaceOrder(
                desiredOrder: desiredOrder,
                liveItems: liveItems,
                experimentalSystemItemHiding: experimentalSystemItemHiding
            )
        }
    }

    func respaceOrder(
        desiredOrder: [String],
        liveItems: [MenuBarItem],
        experimentalSystemItemHiding: Bool,
        mayRewriteAroundUnplaceableItems: Bool,
        permit: borrowing StoreWritePermit
    ) -> [String] {
        write("respaceOrder", permit: permit, refused: []) {
            base.respaceOrder(
                desiredOrder: desiredOrder,
                liveItems: liveItems,
                experimentalSystemItemHiding: experimentalSystemItemHiding,
                mayRewriteAroundUnplaceableItems: mayRewriteAroundUnplaceableItems
            )
        }
    }

    func breakTiedSiblingWeights(
        liveItems: [MenuBarItem],
        permit: borrowing StoreWritePermit
    ) -> [String] {
        write("breakTiedSiblingWeights", permit: permit, refused: []) {
            base.breakTiedSiblingWeights(liveItems: liveItems)
        }
    }

    func applyControlItemOrder(
        desiredOrder: [MenuBarItem],
        opaqueVisibleKeys: [String],
        liveItems: [MenuBarItem],
        permit: borrowing StoreWritePermit
    ) -> [String] {
        write("applyControlItemOrder", permit: permit, refused: []) {
            base.applyControlItemOrder(
                desiredOrder: desiredOrder,
                opaqueVisibleKeys: opaqueVisibleKeys,
                liveItems: liveItems
            )
        }
    }

    static let diagLog = DiagLog(category: "PermittedPositionStore")

    static func refuse(_ write: String) {
        diagLog.warning("\(write) refused: the lane gave this writer's hold to another")
    }

    /// Carries a same-app cluster across the divider destination names in one write.
    func moveClusterAcrossDivider(
        _ items: [MenuBarItem],
        to destination: MoveDestination,
        liveItems: [MenuBarItem],
        permit: borrowing StoreWritePermit
    ) -> Bool {
        write("moveClusterAcrossDivider", permit: permit, refused: false) {
            base.moveClusterAcrossDivider(items, to: destination, liveItems: liveItems)
        }
    }
}
