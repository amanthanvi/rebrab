//
//  ProfileLayoutVerification.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

/// Compares a profile's applicable arrangement to read-only evidence. The caller removes only
/// exclusions it proved, so a missing item on a later read cannot disappear from the comparison.
nonisolated enum ProfileLayoutVerification {
    struct Expected: Equatable, Sendable {
        let displayID: UInt32
        let sections: [String: String]
        /// Each row is the order of its comparable keys from left to right.
        let tableOrder: [[String]]
        let drawnOrder: [[String]]
        /// Both hide and show requests, keyed by owner.
        let hiddenOwners: [String: Bool]
        let limits: Set<ProfileApplyResult.Limit>
        var recordedOrder: [String: [String]] = [:]
    }

    struct Sample: Equatable, Sendable {
        let displayID: UInt32
        let steady: Bool
        let sections: [String: String]
        /// The table value is larger for the item to the left.
        let positions: [String: Double]
        let drawnItems: [String]
        let hiddenOwners: [String: Bool]
        var recordedOrder: [String: [String]] = [:]
        var hidingPlanCoversAttempt = true
    }

    private enum Mismatch: Hashable {
        case section(String)
        case recordOrder(String)
        case tableOrder([String])
        case drawnOrder([String])
        case hiding(String)
    }

    private struct Comparison {
        var mismatches: Set<Mismatch> = []
        var complete = true

        var matches: Bool { complete && mismatches.isEmpty }
    }

    static func verdict(
        for expected: Expected, first: Sample?, afterSettle: Sample?, requiredRefusalProved: Bool = false
    ) -> ProfileApplyResult.LayoutVerdict {
        if requiredRefusalProved { return .failed(.requiredWriteRefused, limits: expected.limits) }
        let initial = compare(first, against: expected)
        guard afterSettle != nil else {
            return initial?.matches == true ? .applied(limits: expected.limits) : .unverified(limits: expected.limits)
        }
        if let settled = compare(afterSettle, against: expected) {
            if settled.matches { return .applied(limits: expected.limits) }
            if let initial, !initial.mismatches.isDisjoint(with: settled.mismatches) {
                return .failed(.arrangementMismatch, limits: expected.limits)
            }
        }
        return .unverified(limits: expected.limits)
    }

    private static func compare(_ sample: Sample?, against expected: Expected) -> Comparison? {
        guard let sample, sample.steady, sample.displayID == expected.displayID else { return nil }
        let drawnIndices = Dictionary(sample.drawnItems.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        var comparison = Comparison()
        for (key, section) in expected.sections {
            if let observed = sample.sections[key] {
                if observed != section { comparison.mismatches.insert(.section(key)) }
            } else {
                comparison.complete = false
            }
        }
        for (section, row) in expected.recordedOrder where sample.recordedOrder[section] != row {
            comparison.mismatches.insert(.recordOrder(section))
        }
        compareRows(expected.tableOrder, values: sample.positions.filter { $0.value.isFinite }, by: >, mismatch: Mismatch.tableOrder, into: &comparison)
        compareRows(expected.drawnOrder, values: drawnIndices, by: <, mismatch: Mismatch.drawnOrder, into: &comparison)
        for (owner, hidden) in expected.hiddenOwners where sample.hiddenOwners[owner] != hidden {
            if sample.hidingPlanCoversAttempt, sample.hiddenOwners[owner] != nil {
                comparison.mismatches.insert(.hiding(owner))
            } else {
                comparison.complete = false
            }
        }
        return comparison
    }

    private static func compareRows<T>(
        _ rows: [[String]], values: [String: T], by precedes: (T, T) -> Bool, mismatch: ([String]) -> Mismatch, into result: inout Comparison
    ) {
        for row in rows {
            let observed = row.compactMap { values[$0] }
            if row.count != observed.count {
                result.complete = false
            } else if !strictlyOrdered(observed, by: precedes) {
                result.mismatches.insert(mismatch(row))
            }
        }
    }

    private static func strictlyOrdered<T>(_ row: [T], by precedes: (T, T) -> Bool) -> Bool {
        zip(row, row.dropFirst()).allSatisfy { precedes($0, $1) }
    }
}
