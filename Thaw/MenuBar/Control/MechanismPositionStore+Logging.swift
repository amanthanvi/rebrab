//
//  MechanismPositionStore+Logging.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3
//

import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel

extension MechanismPositionStore {
    /// Typed operation label for `write(_:...)` so item keys and bundle IDs can never enter write logs.
    nonisolated enum WriteOperation: Equatable, Sendable {
        case move(Placement)
        case moveCluster(count: Int, rightward: Bool)
        case orderItems(count: Int)
        case orderControlItems
        case patchEntries(count: Int)
        case breakTiedWeights

        /// Whether this writes the order a layout asked for, as a profile's required rows are, rather than Rebrab's own
        /// controls or a repair.
        var writesOrder: Bool {
            switch self {
            case .move, .moveCluster, .orderItems: true
            case .orderControlItems, .patchEntries, .breakTiedWeights: false
            }
        }

        var logLabel: String {
            switch self {
            case let .move(placement): "move \(placement.rawValue) anchor"
            case let .moveCluster(count, rightward): "move cluster \(count) key(s) \(rightward ? "after" : "before") anchor"
            case let .orderItems(count): "order \(count) items"
            case .orderControlItems: "order control items"
            case let .patchEntries(count): "patch \(count) entries"
            case .breakTiedWeights: "break tied weights"
            }
        }
    }

    nonisolated static func writeSummary(_ what: WriteOperation, writtenCount: Int) -> String {
        "\(what.logLabel): wrote \(writtenCount) key(s)"
    }

    nonisolated static func removedKeptSummary(keptCount: Int) -> String {
        "remove: kept \(keptCount) key(s) (on the bar, pinned, or awaiting restore)"
    }

    /// Allowlisted token for `UnnamedItems.Refusal`, never carrying item titles or bundle IDs.
    nonisolated static func unnamedRefusalLogToken(_ refusal: UnnamedItems.Refusal) -> String {
        switch refusal {
        case .sharedLocation: "shared-location"
        case let .countMismatch(drawn, keys): "count-mismatch(\(drawn)/\(keys))"
        case .inOverflow: "in-overflow"
        case .notDrawn: "not-drawn"
        case .orderMismatch: "order-mismatch"
        case .settling: "settling"
        case .renumbered: "renumbered"
        }
    }

    /// Stable reason token or domain#code for order-store errors without interpolating keys, paths, or descriptions.
    nonisolated static func errorSummary(_ error: any Error) -> String {
        if let preference = error as? PreferenceError {
            return preferenceErrorSummary(preference)
        }
        switch error {
        case is SwapWriteScope.Refused: return "swap-scope-refused"
        case is OrganizeWriteScope.Refused: return "organize-scope-refused"
        case is RespacesFixedKey: return "fixed-key-respaced"
        case is PassesOutsideKey: return "passes-outside-key"
        case is PassesUnknownItem: return "passes-unknown-item"
        case is UnnamedItemsRenumbered: return "unnamed-items-renumbered"
        case is JournalError: return "journal-error"
        default: return DiagnosticLogger.errorCode(error)
        }
    }

    private nonisolated static func preferenceErrorSummary(_ error: PreferenceError) -> String {
        switch error {
        case .accessDenied: "preference-access-denied"
        case .unsupported: "preference-unsupported"
        case .synchronizeFailed: "preference-synchronize-failed"
        case .conversion: "preference-conversion"
        }
    }
}
