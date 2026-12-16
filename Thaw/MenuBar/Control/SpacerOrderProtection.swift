//
//  SpacerOrderProtection.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControlCore
import Synchronization

/// Keeps a withdrawn spacer's table weight out of concealed writes until it has a live seat again.
nonisolated final class SpacerOrderProtection: Sendable {
    @TaskLocal static var current: SpacerOrderProtection?

    private struct ProtectedSeats: Sendable {
        var ids: Set<UUID> = []
        var keys: Set<ItemKey> = []
        var committedCorrection = false
        var committedOtherChange = false
    }

    private let seats = Mutex(ProtectedSeats())

    var onlyCorrection: Bool { seats.withLock { $0.committedCorrection && !$0.committedOtherChange } }
    var protectedIDs: Set<UUID> { seats.withLock { $0.ids } }

    func noteCommit(_ receipt: SpacerAssignmentResolver.Result, changed: Bool) {
        seats.withLock {
            $0.ids.formUnion(receipt.concealed)
            if receipt.onlyCorrectedSpacers { $0.committedCorrection = true }
            if changed, !receipt.onlyCorrectedSpacers { $0.committedOtherChange = true }
        }
    }

    /// A concealed write carries the commit's evidence without adding its own decisions to the edit.
    func childForConcealedWrite() -> SpacerOrderProtection {
        let child = SpacerOrderProtection()
        let protected = seats.withLock { ($0.ids, $0.keys) }
        child.protect(protected.0, resolvedKeys: protected.1)
        return child
    }

    func protect(_ ids: Set<UUID>, resolvedKeys: Set<ItemKey> = []) {
        seats.withLock {
            $0.ids.formUnion(ids)
            $0.keys.formUnion(resolvedKeys)
        }
    }

    func forbids(_ key: ItemKey, ownLocation: String?) -> Bool {
        seats.withLock { seats in
            if seats.keys.contains(key) { return true }
            guard !seats.ids.isEmpty, case let .status(location, name) = key, location == ownLocation else { return false }
            if let id = MenuBarSpacerIdentity.currentID(in: name) ?? MenuBarSpacerIdentity.legacyID(in: name) {
                return seats.ids.contains(id)
            }
            // A positional own key cannot prove which AppKit item owns it. AX window IDs can be synthetic.
            return key.isPositionallyNamed || name.isEmpty
        }
    }
}
