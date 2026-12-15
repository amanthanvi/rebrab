//
//  MechanismPositionStore+Cluster.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarControl
import MenuBarControlCore
import MenuBarModel

/// A same-app cluster written across a divider in one write, its paired keys checked under the lock as a move's
/// are (ADR 0014, M2 notes).
extension MechanismPositionStore {
    func moveClusterAcrossDivider(
        _ items: [MenuBarItem],
        to destination: MoveDestination,
        liveItems: [MenuBarItem]
    ) -> Bool {
        guard items.allSatisfy(OrderWriteOrigin.mayPlan) else { return false }
        return editing(targets: items + [destination.targetItem], failed: false, attempt: {
            moveClusterOnce(items, to: destination, liveItems: liveItems)
        })
    }

    private func moveClusterOnce(_ items: [MenuBarItem], to destination: MoveDestination, liveItems: [MenuBarItem]) -> Bool {
        guard let table = readTable() else { return false }
        guard let anchor = resolve(destination.targetItem, in: table, peers: liveItems) else {
            reportUnnamedRefusals(for: [destination.targetItem], in: table, peers: liveItems)
            return false
        }
        let cluster = keys(of: MenuBarItem.sortByLeadingEdge(items), in: table, peers: liveItems).filter { $0 != anchor }
        let stamps = unnamed.stamps(for: cluster + [anchor])
        guard cluster.count == items.count, !cluster.isEmpty else {
            reportUnnamedRefusals(for: items, in: table, peers: liveItems)
            return false
        }
        let present = scope(liveItems, in: table, plus: cluster + [anchor])
        let what = WriteOperation.moveCluster(count: cluster.count, rightward: destination.isRightward)
        let arriving = { self.swapArrivingKeys(items, in: $0, peers: liveItems) }
        let written = write(what, rankScope: present, arriving: arriving) { current in
            try requireUnrenumbered(stamps, in: current)
            var working = current
            if destination.isRightward {
                var previous = anchor
                for key in cluster {
                    working = try working.applying(PositionPlanner.move(key, .after, previous, in: working, present: present))
                    previous = key
                }
            } else {
                var next = anchor
                for key in cluster.reversed() {
                    working = try working.applying(PositionPlanner.move(key, .before, next, in: working, present: present))
                    next = key
                }
            }
            return try Self.refusingUnwritable(working.changedKeys(comparedTo: current).sorted().map {
                PositionChange(key: $0, from: current[$0], to: working[$0])
            })
        }
        return !written.isEmpty
    }
}
