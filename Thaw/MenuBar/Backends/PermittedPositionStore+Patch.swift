//
//  PermittedPositionStore+Patch.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

/// The two writes that name their keys (ADR 0014, Writer): patch and remove,
/// and the rollback built on them.
extension PermittedPositionStore {
    /// Writes the named entries only (ADR 0014, Writer): entries not named
    /// keep their values exactly. Refused once the lane gave the hold away.
    @discardableResult
    func patchPositions(_ values: [String: Double], permit: borrowing StoreWritePermit) -> [String] {
        guard let hold = permit.writeHold, permit.isCurrent else {
            Self.refuse("patchPositions")
            return []
        }
        StoreWriteAudit.note(permit, write: "patchPositions")
        do {
            return try base.patchPositions(values, hold: hold)
        } catch {
            Self.diagLog.warning("patchPositions refused: \(error)")
            return []
        }
    }

    /// Deletes the named entries: the only way an entry leaves the table.
    @discardableResult
    func removePositions(_ keys: Set<String>, permit: borrowing StoreWritePermit) -> [String] {
        guard !keys.isEmpty else { return [] }
        guard let hold = permit.writeHold, permit.isCurrent else {
            Self.refuse("removePositions")
            return []
        }
        StoreWriteAudit.note(permit, write: "removePositions")
        do {
            return try base.removePositions(keys, hold: hold)
        } catch {
            Self.diagLog.warning("removePositions refused: \(error)")
            return []
        }
    }

    /// Undoes a write: the keys it changed get their earlier values back, and
    /// the keys it added are removed. Nothing else is touched, a key another
    /// process added since included. The removal is skipped when the patch is refused.
    func rollBack(_ changed: [String], to before: [String: Double], permit: borrowing StoreWritePermit) {
        // The raw earlier values, so a half point MenuBarAgent wrote comes back exactly.
        let patch = Dictionary(changed.compactMap { key in before[key].map { (key, $0) } }, uniquingKeysWith: { first, _ in first })
        let added = Set(changed.filter { before[$0] == nil })
        // A patch with nothing left to change is fine; only a refused one stops the removal.
        guard let hold = permit.writeHold, permit.isCurrent else {
            Self.refuse("rollBack")
            return
        }
        StoreWriteAudit.note(permit, write: "rollBack")
        do {
            // Recorded values, put back with no bar read: not held back while the bar is hidden (HiddenBarGate).
            if !patch.isEmpty { _ = try HiddenBarGate.$isExempt.withValue(true) { try base.patchPositions(patch, hold: hold) } }
            if !added.isEmpty { _ = try base.removePositions(added, hold: hold) }
        } catch {
            Self.diagLog.warning("rollBack stopped: \(error)")
        }
    }
}
