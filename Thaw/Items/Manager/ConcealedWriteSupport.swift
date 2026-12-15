//
//  ConcealedWriteSupport.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// The latest queued concealed-order write per section (wringer 02#6, Carbon 5). A newer manual edit's write, or a
/// direct writer that writes the current record (ArrivalPlacement, ProfileApply), supersedes an older queued one.
struct ConcealedWriteTokenState {
    private(set) var tokens: [MenuBarSection.Name: UInt64] = [:]
    private var nextToken: UInt64 = 0

    mutating func issue(for section: MenuBarSection.Name) -> UInt64 {
        nextToken &+= 1
        tokens[section] = nextToken
        return nextToken
    }

    /// Supersedes the queued write of each section. Given a snapshot of tokens, only a section whose latest token is
    /// still the one noted then: a write queued after the snapshot (an edit made while an Organize undo held the lane)
    /// stays current.
    mutating func invalidate(sections: [MenuBarSection.Name], unlessNewerThan snapshot: [MenuBarSection.Name: UInt64]? = nil) {
        for section in sections where section != .visible {
            if let snapshot, tokens[section] != snapshot[section] { continue }
            _ = issue(for: section)
        }
    }

    func isCurrent(_ token: UInt64, for section: MenuBarSection.Name) -> Bool {
        tokens[section] == token
    }
}

/// Why a concealed order write wrote nothing once it had a plan.
enum ConcealedWriteDrop: Equatable, Sendable {
    /// Cancelled, writes off, MenuBarAgent ignoring positions, the controller replaced, or the screen locked.
    case cannotWriteNow
    /// The section is shown: revealed, or Hidden while Always Hidden is.
    case sectionShown
    /// A newer edit queued a write for the section, or an Organize undo was committed since. No writer with no token and
    /// no whole new layout's commit supersedes one (SF-1).
    case superseded
    /// The section changed after the plan was made: an explicit order (Organize) a newer edit outdates, or a queued
    /// edit's plan, which queues a fresh write instead.
    case sectionChanged
    /// Fewer than two members to order.
    case tooFewItems
    /// The walk that pairs the members failed.
    case barUnreadable
    /// A stale queued edit already re-queued `maxConcealedWriteRequeues` times; nothing is queued again.
    case requeueCapReached
    /// In the test host a write with no test store refuses rather than write the live table.
    case refusedInTestHost
}

/// What a concealed order write did.
enum ConcealedWriteResult: Equatable, Sendable {
    /// The keys it changed (none when the table already held the order).
    case wrote([String])
    /// It wrote the members its walk paired and queued a write for the newcomer that joined during the walk (lead
    /// ruling R, 12-08), or, with too few paired members to order, only queued that write.
    case wroteThenQueued([String])
    /// It refused before its plan (prepare's gates); a landing was told why.
    case skipped
    case dropped(ConcealedWriteDrop)

    /// What writeConcealedOrderNow answers: true once something was written, or the order was handed to a queued
    /// write, so ArrivalPlacement keeps its placement (ruling R).
    var wroteOrQueued: Bool {
        switch self {
        case let .wrote(changed): !changed.isEmpty
        case .wroteThenQueued: true
        case .skipped, .dropped: false
        }
    }
}

extension MenuBarItemManager {
    struct ConcealedOrderPlan {
        let cached: [MenuBarItem]
        let desiredOrder: [String]
        let members: Set<String>
        let sectionRevision: UInt64
    }

    struct ConcealedWriteTokenContext {
        let section: MenuBarSection.Name
        let controllerInstallation: ControllerInstallation
        let expectedSectionRevision: UInt64
        let enqueuedMembers: Set<String>
        let explicitOrder: [String]?
        let writeToken: UInt64?
        /// How many more times a stale write of this edit may be queued again (maxConcealedWriteRequeues at first).
        let requeuesLeft: Int
    }

    /// What one write did in the lane: the keys it changed, why it dropped, and whether a fresh write follows.
    struct ConcealedLaneOutcome {
        var changed: [String] = []
        var drop: ConcealedWriteDrop?
        /// A stale queued edit's write: queue a fresh one, within the cap.
        var requeue = false
        /// Ruling R: the walk's members were written and a newcomer that joined during the walk needs a write of its own.
        var newcomerQueued = false
    }

    enum ConcealedWriteValidation {
        case valid(any MenuBarSectionControlling)
        case invalid(ConcealedWriteDrop)
    }

    enum ConcealedStageOnePlan {
        case walk(ConcealedOrderPlan)
        case drop(ConcealedWriteDrop, requeue: Bool)
    }

    enum ConcealedStageThreePlan {
        case write(ConcealedOrderPlan)
        /// The members the walk paired, in the record's order, with a newcomer left for a queued write (ruling R).
        case writePaired(ConcealedOrderPlan)
        case drop(ConcealedWriteDrop, requeue: Bool)
    }

    /// How many times a stale queued edit's write is queued again before it gives up (lead sign-off, 12-08).
    static let maxConcealedWriteRequeues = 3

    /// The pairing a test drives the production entry point through. A task-local, so a queued write's Task inherits it,
    /// which makes it Sendable.
    typealias ConcealedOrderPairerSeam = @MainActor @Sendable (
        _ ordered: [MenuBarItem],
        _ cached: [MenuBarItem],
        _ store: PermittedPositionStore
    ) async -> SettledEdit.PairingList?

    #if DEBUG
    /// Test-only: receives a stale write's re-queue instead of queuing a write.
    @TaskLocal static var concealedWriteRequeueForTesting: (@MainActor @Sendable (MenuBarSection.Name) -> Void)?
    /// Test-only: the store a concealed write uses when its caller gives none (the entry point, a re-queue).
    @TaskLocal static var concealedWriteStoreForTesting: PermittedPositionStore?
    /// Test-only: the pairing a concealed write uses when its caller gives none.
    @TaskLocal static var concealedWritePairerForTesting: ConcealedOrderPairerSeam?
    /// Test-only: told each queued write's result, so a test sees a re-queued write land or give up.
    @TaskLocal static var concealedWriteResultForTesting: (@MainActor @Sendable (MenuBarSection.Name, ConcealedWriteResult) -> Void)?
    #endif

    /// The store a write with none given uses: a test's, else an explicit Layout edit's. In the test host that is only
    /// a test store (this seam's, or MenuBarPositionStoreProvider.testStore); with neither it is nil, so a test that
    /// reaches the live path can't write the real table (N6).
    func concealedWriteDefaultStore() -> PermittedPositionStore? {
        #if DEBUG
        if let store = Self.concealedWriteStoreForTesting { return store }
        if MenuBarPositionStoreProvider.testStore == nil, TestHosting.isActive(environment: ProcessInfo.processInfo.environment) {
            return nil
        }
        #endif
        return MenuBarPositionStoreProvider.forLayoutEdit
    }

    /// The pairing a write with none given uses: a test's, else the live walk (itemsToPair).
    func concealedWriteDefaultPairer() -> ConcealedOrderPairer {
        #if DEBUG
        if let pairer = Self.concealedWritePairerForTesting { return pairer }
        #endif
        return { [weak self] ordered, cached, store in
            await self?.itemsToPair(ordered, cached: cached, store: store)
        }
    }

    /// Reports a queued write's result to a test (Debug only).
    static func noteQueuedConcealedWrite(_ result: ConcealedWriteResult, in section: MenuBarSection.Name) {
        #if DEBUG
        concealedWriteResultForTesting?(section, result)
        #endif
    }
}
