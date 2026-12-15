//
//  StoreWritePermit.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel

/// Proof that a caller was let in before it writes the position table.
///
/// The table has one writer at a time, and the repair lane is the door that
/// guarantees it (ADR 0014, Writer): every write function asks for one of
/// these, so a write that did not come through the lane does not compile. It
/// cannot be copied, so it cannot be kept and spent after the door has closed.
/// It carries the lane hold as a token the store checks at each write, so a
/// holder the lane gave up on as stale has its later writes refused.
struct StoreWritePermit: ~Copyable {
    /// How the holder got in.
    enum Door: Equatable, CustomStringConvertible {
        /// Admitted by ``RepairLane`` for a pass or an edit.
        case repairLane(RepairOrchestrator.Work)
        /// A move, inside the move permit and holding the lane, see
        /// ``SimpleSemaphore/withStoreWritePermit(hold:isolation:_:)``.
        case moveMutation

        var description: String {
            switch self {
            case let .repairLane(work): "repairLane(\(work.rawValue))"
            case .moveMutation: "moveMutation"
            }
        }
    }

    let door: Door

    /// The lane hold, as the token the store checks. Nil when the lane that
    /// admitted the hold is gone, and then nothing is written.
    let writeHold: PositionWriteHold?

    fileprivate init(door: Door, writeHold: PositionWriteHold?) {
        self.door = door
        self.writeHold = writeHold
    }

    /// For a pass the lane has admitted.
    init(_ hold: RepairLane.Hold) {
        self.init(door: .repairLane(hold.work), writeHold: hold.writeHold)
    }

    /// Whether the store may still take a write under this permit. A permit
    /// without a hold (its lane is gone) may not.
    @MainActor
    var isCurrent: Bool {
        writeHold?.isValid ?? false
    }
}

extension SimpleSemaphore {
    /// Runs an operation inside one permit of this semaphore and hands it the
    /// right to write the position table for as long as it holds that permit.
    func withStoreWritePermit<Result: Sendable>(
        hold: PositionWriteHold? = nil,
        isolation: isolated (any Actor)? = #isolation,
        _ operation: (borrowing StoreWritePermit) async throws -> Result
    ) async throws -> Result {
        try await withPermit(isolation: isolation) {
            try await operation(StoreWritePermit(door: .moveMutation, writeHold: hold))
        }
    }
}

/// Counts position-table writes by the door they came through.
@MainActor
enum StoreWriteAudit {
    private static let diagLog = DiagLog(category: "StoreWriteAudit")

    private(set) static var counts: [String: Int] = [:]

    static func note(_ permit: borrowing StoreWritePermit, write _: String) {
        counts[permit.door.description, default: 0] += 1
    }

    /// Every write so far, whatever door it came through.
    static var totalWrites: Int {
        counts.values.reduce(0, +)
    }
}
