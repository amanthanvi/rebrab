//
//  SettingsLink+ApprovalTransaction.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// One Privacy action at a time in the app: Add, Remove, the switch, End Menu Bar Access Now and Reset (#414, #415).
///
/// A write's observers run in the same turn, so an action could otherwise start another one halfway through its own
/// writes. The second is refused, typed, before it revokes, fences or writes anything.
@MainActor
final class PrivacyTransactions {
    static let shared = PrivacyTransactions()

    private(set) var isBusy = false

    /// Claims the one slot, or false when another action holds it.
    func begin() -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        return true
    }

    func end() {
        isBusy = false
    }
}

extension ApprovalsSettingsLink {
    /// Where an approvals action reads, writes and revokes. The app's own stores by default; scratch ones in a test.
    struct Context {
        var gate: SettingsURIApprovalGate = .shared
        var deputyGrants: SettingsURIDeputyGrants = .shared
        var consent: SettingsURIOrdinaryConsent = .shared
        var transactions: PrivacyTransactions = .shared
        /// The rows as admission reads them.
        var read: @MainActor () -> StoredApprovals = { StoredApprovals.read() }
        /// The switch as admission reads it.
        var isEnabled: @MainActor () -> Bool = { SettingsURIHandler.isEnabled() }
        var write: @MainActor (Any, Defaults.Key) throws -> Void = { Defaults.set($0, forKey: $1) }
        /// Tells the in-app pane and the settings process to read the approvals again.
        var publish: @MainActor () -> Void = { ApprovalsSettingsLink.notifyListChanged() }
        /// The ordinary holds and watches Remove, Off and Reset withdraw (#416).
        var registrations = PrivacyRegistrations()
    }

    /// Thrown once an action has had an effect it can't confirm: the person sees the target as unconfirmed, never as
    /// a plain error (#415).
    nonisolated struct UncertainEdit: LocalizedError, Equatable {
        var errorDescription: String? {
            String(localized: "Rebrab couldn’t confirm this change. Refresh Approved Apps to see where it stands.")
        }
    }

    /// The action as staged before any effect: what to revoke and fence, what to write, and what readback confirms.
    /// Which ordinary approval dialogs an action withdraws.
    private enum Fence {
        case none
        /// Every ordinary approval dialog is withdrawn (the switch off, or Reset).
        case advance
        /// Only an ordinary dialog that would write this row is withdrawn (Remove).
        case remove(String)
    }

    private struct Plan {
        var expected: StoredApprovals
        var expectedEnabled: Bool
        var writes: [(Defaults.Key, Any)]
        var revokes: Bool
        var resetsGate: Bool
        var fence: Fence
        /// The ordinary registrations withdrawn before the first write (#416).
        var scope: PrivacyRegistrations.Scope = .none
        var reason: String
    }

    /// Runs change in this turn: stage, revoke and fence, check the clear, write, read back, then accept the result
    /// before anything observes it. Staging may refuse before any side effect. A refusal is thrown (`EditError`).
    static func commit(
        _ change: Edit,
        context: Context = Context(),
        maximumLineBytes: Int = SettingsLinkMessage.replyLineLimit
    ) throws -> Data {
        guard context.transactions.begin() else { throw EditError.busy }
        var holdsSlot = true
        defer { if holdsSlot { context.transactions.end() } }
        let current = context.read()
        let plan = try prepare(
            change,
            current: current,
            isEnabled: context.isEnabled(),
            hasLiveProof: { context.registrations.hasOwner(in: .family($0)) },
            hasLiveGrant: { context.deputyGrants.holdsAny(forFamily: $0) },
            maximumLineBytes: maximumLineBytes
        )

        let generation = context.consent.generation
        let (receipt, cleared) = revokeAndFence(plan, context: context)
        guard cleared else {
            // Access already ended, so this is unconfirmed, not refused. Nothing was written.
            holdsSlot = false
            context.transactions.end()
            context.publish()
            return try encoded(.unconfirmed)
        }
        // Still before the first write: the ordinary holds and watches in scope go now (#416). What that leaves to
        // conceal is done once, on every exit, before the readback below.
        let withdrawal = context.registrations.withdraw(plan.scope)
        defer { withdrawal.reconcile() }

        var failure: (any Error)?
        for (key, value) in plan.writes {
            do {
                try context.write(value, key)
            } catch {
                failure = error
                break
            }
        }

        withdrawal.reconcile()
        // After every write, the concealment and whatever their observers did in this turn: what admission now reads,
        // the clear, and no ordinary owner left in scope.
        let final = context.read()
        let finalEnabled = context.isEnabled()
        let confirmed = failure == nil
            && final == plan.expected
            && finalEnabled == plan.expectedEnabled
            && receipt.map(context.deputyGrants.holds) != false
            && fenceTookEffect(plan.fence, consent: context.consent, generationBefore: generation)
            && !context.registrations.hasOwner(in: plan.scope)
        let reply = confirmed ? try? checkedCommitPayload(final.snapshot(isEnabled: finalEnabled), maximumLineBytes: maximumLineBytes) : nil
        // Accepted. Nothing published below can change what this action reports.
        holdsSlot = false
        context.transactions.end()
        context.publish()
        if failure != nil { throw UncertainEdit() }
        return try reply ?? encoded(.unconfirmed)
    }

    /// The convenience the existing callers use: the app's ordinary consent and transaction slot.
    static func commit(
        _ change: Edit,
        gate: SettingsURIApprovalGate = .shared,
        deputyGrants: SettingsURIDeputyGrants,
        maximumLineBytes: Int = SettingsLinkMessage.replyLineLimit,
        read: @escaping @MainActor () -> StoredApprovals = { StoredApprovals.read() },
        write: @escaping @MainActor (Any, Defaults.Key) -> Void = { Defaults.set($0, forKey: $1) }
    ) throws -> Data {
        let context = Context(gate: gate, deputyGrants: deputyGrants, read: read, write: { write($0, $1) })
        return try commit(change, context: context, maximumLineBytes: maximumLineBytes)
    }

    static func editInApp(_ change: Edit, context: Context = Context()) throws -> Outcome {
        let data = try commit(change, context: context)
        guard let outcome = SettingsLinkPayload.decode(Outcome.self, from: data) else {
            throw UncertainEdit()
        }
        return outcome
    }

    static func editInApp(_ change: Edit, gate: SettingsURIApprovalGate = .shared, deputyGrants: SettingsURIDeputyGrants) throws -> Outcome {
        try editInApp(change, context: Context(gate: gate, deputyGrants: deputyGrants))
    }

    /// Before the first write: ends Menu Bar Access on the store admission uses when the plan revokes, and withdraws
    /// ordinary dialogs. Whether the clear took; false when it didn't, so nothing may be written.
    private static func revokeAndFence(_ plan: Plan, context: Context) -> (SettingsURIDeputyGrants.ClearReceipt?, Bool) {
        guard plan.revokes else {
            fence(plan.fence, consent: context.consent)
            return (nil, true)
        }
        let before = context.deputyGrants.epoch
        let cleared = context.deputyGrants.clearWithReceipt(because: plan.reason)
        if plan.resetsGate { context.gate.reset() }
        fence(plan.fence, consent: context.consent)
        return (cleared, cleared.epoch > before && context.deputyGrants.holds(cleared))
    }

    private static func fence(_ fence: Fence, consent: SettingsURIOrdinaryConsent) {
        switch fence {
        case .none: break
        case .advance: consent.advance()
        case let .remove(identifier): consent.withdraw(affectedByRemoving: identifier)
        }
    }

    private static func fenceTookEffect(_ fence: Fence, consent: SettingsURIOrdinaryConsent, generationBefore: Int) -> Bool {
        switch fence {
        case .none, .remove: true
        case .advance: consent.generation > generationBefore
        }
    }

    private static func encoded(_ outcome: Outcome) throws -> Data {
        guard let data = SettingsLinkPayload.encode(outcome) else { throw SettingsRequestError.unreadable }
        return data
    }

    private static func prepare(
        _ change: Edit,
        current: StoredApprovals,
        isEnabled: Bool,
        hasLiveProof: (String) -> Bool,
        hasLiveGrant: (String) -> Bool,
        maximumLineBytes: Int
    ) throws -> Plan {
        var plan = Plan(
            expected: current,
            expectedEnabled: isEnabled,
            writes: [],
            revokes: true,
            resetsGate: true,
            fence: .none,
            reason: "the approvals list was changed in Privacy"
        )
        switch change {
        case let .add(bundleID, signingID, pin):
            // The app's own switch decides, whatever the pane showed (#414).
            guard isEnabled else { throw EditError.switchedOff }
            plan.expected = try added(bundleID, signingID: signingID, pin: pin, to: current)
            plan.writes = listWrites(plan.expected, membershipLast: true)
        case let .remove(bundleID):
            plan.expected = try removed(bundleID, from: current)
            plan.fence = .remove(bundleID)
            // A row no longer stored is removed again only while an ordinary owner of its family is still registered
            // (r3 §3). An equivalent row alone proves nothing.
            if current.members.contains(where: { $0.utf8.elementsEqual(bundleID.utf8) }) || hasLiveProof(bundleID) {
                plan.writes = listWrites(plan.expected, membershipLast: false)
                plan.scope = .family(bundleID)
            } else {
                // Without that proof a Remove still takes away what is left (#425): it ends a live Menu Bar Access
                // grant and clears the family's orphan pins. It writes no row and changes nothing else.
                let clearsPins = plan.expected != current
                guard hasLiveGrant(bundleID) || clearsPins else { throw EditError.notListed }
                plan.writes = clearsPins ? pinWrites(plan.expected) : []
                plan.resetsGate = false
            }
        case let .setSwitch(on):
            plan.expectedEnabled = on
            plan.writes = isEnabled == on ? [] : [(.settingsURIEnabled, on)]
            // On ends nothing. Off ends Menu Bar Access and withdraws ordinary dialogs, a repeated Off too.
            plan.revokes = !on
            plan.resetsGate = false
            plan.fence = on ? .none : .advance
            plan.scope = on ? .none : .allOrdinary
            plan.reason = "Let apps change settings was turned off"
        case .endAccess:
            plan.resetsGate = false
            plan.reason = "Menu Bar Access was ended in Privacy"
        }
        _ = try checkedCommitPayload(plan.expected.snapshot(isEnabled: plan.expectedEnabled), maximumLineBytes: maximumLineBytes)
        return plan
    }

    private static func added(_ bundleID: String, signingID: String, pin: Pin, to current: StoredApprovals) throws -> StoredApprovals {
        guard validIdentifier(bundleID), validIdentifier(signingID), pin.isValid else { throw EditError.invalid }
        guard !cannotBeApproved(bundleID), !cannotBeApproved(signingID) else { throw EditError.unapprovable }
        guard !current.members.contains(bundleID) else { throw EditError.alreadyAllowed }
        var next = current
        next.members.append(bundleID)
        switch pin {
        case let .team(team):
            next.teams[bundleID] = team
            next.hashes[bundleID] = nil
        case let .codeHash(hash):
            next.teams[bundleID] = nil
            next.hashes[bundleID] = hash
        }
        return next
    }

    private static func removed(_ bundleID: String, from current: StoredApprovals) throws -> StoredApprovals {
        var next = current
        let isLiteralMatch: (String) -> Bool = { $0.utf8.elementsEqual(bundleID.utf8) }
        guard next.members.contains(where: isLiteralMatch) || acceptsLiteralRemoval(bundleID) else { throw EditError.invalid }
        next.members.removeAll(where: isLiteralMatch)
        // The existing pin dictionaries use Swift String keys. Keep a shared pin while an equivalent row remains.
        if !next.members.contains(bundleID) {
            next.teams[bundleID] = nil
            next.hashes[bundleID] = nil
        }
        return next
    }

    /// Pins first on Add, so a row is never listed without its pin; membership first on Remove.
    private static func listWrites(_ next: StoredApprovals, membershipLast: Bool) -> [(Defaults.Key, Any)] {
        let membership: (Defaults.Key, Any) = (.settingsURIWhitelist, next.members)
        let pins = pinWrites(next)
        return membershipLast ? pins + [membership] : [membership] + pins
    }

    private static func pinWrites(_ next: StoredApprovals) -> [(Defaults.Key, Any)] {
        // Two string maps always encode.
        [
            (.settingsURISigningIdentities, (try? JSONEncoder().encode(next.teams)) ?? Data()),
            (.settingsURICodeHashes, (try? JSONEncoder().encode(next.hashes)) ?? Data()),
        ]
    }

    private static func checkedCommitPayload(_ snapshot: Snapshot, maximumLineBytes: Int) throws -> Data {
        guard let success = SettingsLinkPayload.encode(Outcome.committed(snapshot)) else {
            throw SettingsRequestError.unreadable
        }
        guard !SettingsLinkBudget.exceeds(payloadBytes: success.count, limit: maximumLineBytes) else { throw EditError.snapshotTooLarge }
        // UUIDs have a fixed encoded width, so a placeholder measures the actual reply envelope.
        let reply = SettingsLinkMessage.reply(id: UUID(), payload: success, failure: nil)
        guard SettingsLinkMessage.fits(reply.line, maximumLineBytes: maximumLineBytes) else { throw EditError.snapshotTooLarge }
        return success
    }

    private static func validIdentifier(_ identifier: String) -> Bool {
        acceptsLiteralRemoval(identifier)
    }

    private static func cannotBeApproved(_ identifier: String) -> Bool {
        SettingsURIApprovalGate.isUnapprovable(executableName: nil, signingIdentifier: identifier, isAppBundle: true)
    }
}
