//
//  OrderTableWriter.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel

nonisolated enum OrderPolicyLimit: Hashable, Sendable {
    case manualVisible
    case macOSOverflow
    case unlistedAppleItem
    case testingWriteScope
    case tooFewComparableItems
    case unorderableOrUnpairableItem
    case presentationOrRevealHold
}

nonisolated struct OrderPolicyExclusion: Hashable, Sendable {
    enum Scope: Hashable, Sendable {
        case identifier(String)
        case key(ItemKey)
        case section(MenuBarSectionName)
    }

    let limit: OrderPolicyLimit
    let scope: Scope
}

/// Evidence from one order-table request, including possible mutations that could not be read back.
nonisolated struct OrderWriteOutcome: Sendable {
    enum Disposition: Equatable, Sendable {
        case alreadyMatched
        case committed
        /// An automatic pass held back while the bar is hidden; it tries again later.
        case deferred
        /// Nothing was written. Why goes to the log; the verdict needs only which keys (requested, planned).
        case refused
        case unconfirmed
    }

    let disposition: Disposition
    /// What the caller asked to write, so a refusal before any plan still names its keys (A-S3).
    var operation: MechanismPositionStore.WriteOperation?
    var requested: [ItemKey] = []
    var exclusions: Set<OrderPolicyExclusion> = []
    var planned: [PositionChange] = []
    var committed: [PositionChange] = []
    var possiblyTouched: [PositionChange] = []
    var swapWrittenItems: [String] = []
    var swapRefusal: (reason: String, items: [String])?
    var renumbered: MechanismPositionStore.UnnamedItemsRenumbered?
    var journalRevision: MenuBarMechanism.JournalRevision?
    var errorDescription: String?
}

extension MenuBarMechanism {
    /// The journal read associated with a writer's locked transaction, when it supplies one.
    nonisolated struct JournalRevision: Sendable {
        let sequence: UInt64
        let signature: JournalStore.FileSignature?
        let result: Result<Journal, any Error>
        let hasQuarantined: Bool
    }
}

extension MechanismPositionStore {
    // MARK: Writing

    /// Runs one rank-checked write. Returns the keys written, or [] when the
    /// write was refused, unnecessary or failed.
    /// requested names the keys the caller means to write, for the record of a refusal that comes before any plan.
    @discardableResult
    func write(
        _ what: WriteOperation,
        requested: [ItemKey] = [],
        rankScope: Set<ItemKey>? = nil,
        originals: ((PositionTable) -> PositionTable)? = nil,
        arriving: ((PositionTable) -> [String: String])? = nil,
        plan: (PositionTable) throws -> [PositionChange]
    ) -> [String] {
        var outcome = writeOutcome(what) { allowance, auth in
            try mechanism.control.table.write(
                plan: { try Self.swapScoped($0, plan: plan, arriving: arriving, allowance: allowance) },
                rankScope: rankScope,
                originals: originals,
                authorizeBeforeWrite: auth
            )
        }
        outcome.operation = what
        outcome.requested = requested
        LayoutApplyReport.current?.noteOutcome(outcome)
        return outcome.committed.map(\.key.rawValue)
    }

    fileprivate func writeOutcome(
        _ what: WriteOperation,
        authorization: PressAuthorization? = nil,
        operation: (SwapAllowance, @escaping @Sendable () throws -> Void) throws -> PositionTableStore.Outcome
    ) -> OrderWriteOutcome {
        guard mechanism.canWriteTable else {
            diagLog.debug("\(what.logLabel): table not writable (grant, stand-down or unsupported)")
            return OrderWriteOutcome(disposition: .refused)
        }
        guard PositionWriteHold.current?.isValid == true else {
            diagLog.warning("\(what.logLabel): refused, no current lane hold")
            return OrderWriteOutcome(disposition: .refused)
        }
        switch HiddenBarGate.isExempt ? .write : HiddenBarGate.decision(barDrawn: HiddenBarGate.isBarDrawn(mechanism), isExplicit: ExplicitLayoutEdit.isActive) {
        case .write: break
        case .skip:
            diagLog.debug("\(what.logLabel): skipped while the menu bar is hidden")
            return OrderWriteOutcome(disposition: .deferred)
        case .refuse:
            diagLog.info("\(what.logLabel): refused while the menu bar is hidden")
            postHiddenBarRefusal()
            SwapLandingReport.noteRefused(String(localized: "the menu bar is hidden"), items: SwapWriteScope.arriving)
            return OrderWriteOutcome(disposition: .refused)
        }
        let allowance = SwapAllowance(), trust = underLockTrustGuard()
        let auth: @Sendable () throws -> Void = { [standDown = mechanism.standDownSignal] in
            try trust()
            if standDown.isRaised { throw WriteError.unauthorized("control suspended") }
            if authorization?.isStillAuthorized == false { throw WriteError.unauthorized("presentation expired") }
        }
        var writesBeforeError: [PositionChange] = []
        do {
            let result = try mechanism.withAccess(.table, authorizeBeforeRetry: auth) {
                do {
                    return try operation(allowance, auth)
                } catch let evidence as WriteErrorEvidence {
                    writesBeforeError += evidence.possiblyTouched
                    throw evidence
                }
            }
            return didWrite(result.changes, beforeError: writesBeforeError, allowance: allowance, what: what)
        } catch {
            return refusedWrite(error, beforeError: writesBeforeError, allowance: allowance, what: what)
        }
    }

    private func didWrite(
        _ changes: [PositionChange], beforeError: [PositionChange], allowance: SwapAllowance, what: WriteOperation
    ) -> OrderWriteOutcome {
        let swapItems = Array(allowance.items(in: changes))
        SwapLandingReport.noteWritten(swapItems)
        invalidateSnapshot()
        if !changes.isEmpty || !beforeError.isEmpty {
            mechanism.noteJournalChanged()
            if mechanism === MenuBarMechanism.shared { SwapController.noteWrittenByEdit() }
            diagLog.info(Self.writeSummary(what, writtenCount: changes.count))
            NotificationCenter.default.post(name: .menuBarLayoutTableDidChange, object: nil)
        }
        return OrderWriteOutcome(
            disposition: changes.isEmpty ? .alreadyMatched : .committed,
            planned: beforeError + changes,
            committed: changes,
            possiblyTouched: beforeError + changes,
            swapWrittenItems: swapItems
        )
    }

    private func refusedWrite(
        _ error: any Error, beforeError: [PositionChange], allowance: SwapAllowance, what: WriteOperation
    ) -> OrderWriteOutcome {
        let evidence = error as? WriteErrorEvidence
        let underlying = evidence?.underlying ?? error
        diagLog.warning("\(what.logLabel) not written: \(Self.errorSummary(underlying))")
        let reason = Self.swapRefusalReason(underlying)
        let items = Array(allowance.byKey.values)
        SwapLandingReport.noteRefused(reason, items: items)
        if underlying is JournalError || !beforeError.isEmpty { mechanism.noteJournalChanged() }
        if !beforeError.isEmpty { invalidateSnapshot() }
        let renumbered = underlying as? UnnamedItemsRenumbered
        if let renumbered { reportRenumbered(renumbered, allowance: allowance) }
        return OrderWriteOutcome(
            disposition: beforeError.isEmpty ? .refused : .unconfirmed,
            planned: beforeError + (evidence?.planned ?? []),
            possiblyTouched: beforeError,
            swapRefusal: (reason, items),
            renumbered: renumbered,
            errorDescription: Self.errorSummary(underlying)
        )
    }
}

extension OrderWriteOrigin {
    /// Limited to a user-requested, single-item presentation or the matching journaled undo.
    /// No other order writer inherits this permission.
    static func mayPresent(_ key: ItemKey) -> Bool {
        TemporaryPosition.canPlace(key) && key.location != ownLocation && !isAppleOwned(key)
            && TestingWriteScope.allowsKey(key.rawValue, scope: TestingWriteScope.locations, ownLocation: ownLocation)
            && !SwapWriteScope.active && !OrganizeWriteScope.active
            && DriftCorrectionScope.live == nil && ProfileOrderScope.apple == nil
    }
}

extension PermittedPositionStore {
    /// Only the journaled undo may write while the menu bar is hidden. Manual arrangement
    /// and exclusive maintenance leave it pending until Automatic control resumes.
    func present(
        _ operation: PositionPresentation, authorization: PressAuthorization? = nil, permit: borrowing StoreWritePermit
    ) -> Bool {
        guard permit.door == .repairLane(.itemMove), permit.isCurrent, let hold = permit.writeHold,
              let store = base as? MechanismPositionStore,
              Defaults.integer(forKey: .menuBarArrangementMode) == MenuBarArrangementMode.automatic.rawValue,
              MenuBarControlSession.shared.activeExclusiveOperation == nil, MenuBarControlSession.restoring == 0
        else { return false }
        let restoring: Bool
        switch operation {
        case let .open(position):
            guard let authorization, authorization.isStillAuthorized, authorization.deputy == nil,
                  case let .item(key, _) = authorization.scope, key == position.identifier,
                  OrderWriteOrigin.mayPresent(position.key)
            else { return false }
            restoring = false
        case let .close(position, _):
            guard OrderWriteOrigin.mayPresent(position.key) else { return false }
            restoring = true
        }
        StoreWriteAudit.note(permit, write: "temporaryPosition")
        let outcome = PositionWriteHold.$current.withValue(hold) {
            HiddenBarGate.$isExempt.withValue(restoring) {
                store.writeOutcome(.patchEntries(count: 1), authorization: authorization) { _, auth in
                    try store.mechanism.control.table.present(operation, authorizeBeforeWrite: auth)
                }
            }
        }
        if restoring, outcome.disposition == .alreadyMatched { store.mechanism.noteJournalChanged() }
        return outcome.disposition == .committed
    }
}
