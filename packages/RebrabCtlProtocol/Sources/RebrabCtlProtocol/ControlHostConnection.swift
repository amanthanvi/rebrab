//
//  ControlHostConnection.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import os

/// One already verified connection with its watches armed and a fresh greeting.
/// Transitions are atomic. The owner still orders live identity checks and effect
/// handoffs, supplies fresh continuous time and polls at both absolute deadlines.
public final class ControlHostConnection: Sendable {
    /// The owner compares credentials independently of the event URL. A match requires
    /// the original, event and current live peer tokens and effective user to agree.
    public enum Identity: Sendable {
        case matches
        case mismatch
        case missing
    }

    /// Carry this exact match through asynchronous work. Equal commands or reused
    /// connection descriptors never identify a continuation.
    public final class Match: Sendable {
        public let request: ControlRequest

        fileprivate init(_ request: ControlRequest) {
            self.request = request
        }
    }

    /// Identifies one immediate write and its readback. Keep it to name the
    /// predecessor of the next claim. It never admits a second write.
    public final class GrantWrite: Sendable {
        fileprivate let match: Match

        fileprivate init(_ match: Match) {
            self.match = match
        }
    }

    public enum GrantWriteResult: Sendable {
        /// The writer verified this step and needs a fresh claim for the next.
        case moreWritesRequired
        /// The writer verified the complete, effective grant after draining edits.
        case grantVerified
        /// The write or the resulting grant could not be verified. Stop here.
        case unconfirmed
    }

    /// Only the owner of the final handoff can report the action's result.
    public final class ApprovedAction: Sendable {
        fileprivate let match: Match

        fileprivate init(_ match: Match) {
            self.match = match
        }
    }

    public enum Terminal: Equatable, Sendable {
        case reply(ControlReply)
        case closeWithoutReply
    }

    private enum State: Sendable {
        case waiting
        case matched(Match, claimed: Bool)
        case writing(GrantWrite)
        case needsWrite(GrantWrite)
        case granted(GrantWrite)
        case dispatched(ApprovedAction)
        case terminal(Terminal)
        case taken

        mutating func withdraw() {
            if case .taken = self { return }
            self = .terminal(.closeWithoutReply)
        }

        static func decision(
            for requirement: ControlReply.Requirement,
            approval: ControlReply.Approval,
            outcome: ControlReply.Outcome,
            reason: ControlReply.DenialReason? = nil
        ) -> Self {
            let reply = ControlReply(for: requirement, approval: approval, outcome: outcome, reason: reason)
            return .terminal(reply.map(Terminal.reply) ?? .closeWithoutReply)
        }

        static func refusal(_ outcome: ControlReply.Outcome) -> Self {
            // Unevaluated refusals are valid for every command, even when none parsed.
            .decision(for: .noApprovalRequired, approval: .notEvaluated, outcome: outcome)
        }

        static func unresolved(_ write: GrantWrite) -> Self {
            .decision(for: write.match.request.requirement, approval: .notEvaluated, outcome: .unconfirmed)
        }

        static func approved(_ match: Match, _ outcome: ControlReply.Outcome) -> Self {
            .decision(for: match.request.requirement, approval: .approved, outcome: outcome)
        }
    }

    public let matchDeadline: ContinuousClock.Instant
    public let closeDeadline: ContinuousClock.Instant
    private let greeting: ControlGreeting
    private let stateLock = OSAllocatedUnfairLock(initialState: State.waiting)

    public init(greeting: ControlGreeting, acceptedAt: ContinuousClock.Instant) {
        self.greeting = greeting
        matchDeadline = acceptedAt + .seconds(10)
        closeDeadline = acceptedAt + .seconds(115)
    }

    /// The first event naming this nonce spends it, even if authentication or parsing fails.
    /// A successful match allows preflight only.
    public func receive(_ event: ControlURL, identity: Identity, at now: ContinuousClock.Instant) -> Match? {
        transition(at: now) { state in
            guard case .waiting = state else { return nil }

            let request: ControlRequest?
            switch event {
            case .ordinary:
                return nil
            case .invalid(let nonce):
                guard nonce == greeting.nonce else { return nil }
                request = nil
            case .request(let named, let parsed):
                guard named.nonce == greeting.nonce else { return nil }
                request = named == greeting ? parsed : nil
            }
            guard identity == .matches else {
                state = .refusal(.unidentified)
                return nil
            }
            guard let request else {
                state = .refusal(.invalid)
                return nil
            }
            let match = Match(request)
            state = .matched(match, claimed: false)
            return match
        }
    }

    /// Use only when no grant write is needed. Recheck live identity, any
    /// existing grant and all applicable gates immediately before this call.
    /// A true result admits one immediate handoff and marks an effect possible.
    /// It cannot authorize a delayed handoff or a sequence of writes.
    public func claim(_ match: Match, identity: Identity, at now: ContinuousClock.Instant) -> Bool {
        transition(at: now) { state in
            guard case .matched(let current, false) = state, current === match else { return false }
            guard identity == .matches else {
                state = .refusal(.unidentified)
                return false
            }
            state = .matched(match, claimed: true)
            return true
        }
    }

    /// After explicit consent, the ordinary writer rechecks ownership, live
    /// identity, revision and all gates before each individual mutation. Pass
    /// nil only for the first write. A returned claim makes that write possible
    /// even if a subsequent check fails. Perform the write outside this lock.
    public func claimGrantWrite(
        _ match: Match,
        after previous: GrantWrite? = nil,
        identity: Identity,
        at now: ContinuousClock.Instant
    ) -> GrantWrite? {
        transition(at: now) { state in
            switch state {
            case .matched(let current, false):
                guard current === match, previous == nil, match.request.command.allowsGrantWrites else { return nil }
                guard identity == .matches else {
                    state = .refusal(.unidentified)
                    return nil
                }
            case .needsWrite(let last):
                guard last.match === match, last === previous else { return nil }
                guard identity == .matches else {
                    state = .unresolved(last)
                    return nil
                }
            default:
                return nil
            }
            let write = GrantWrite(match)
            state = .writing(write)
            return write
        }
    }

    /// Returns true only for the first result of the outstanding write, including
    /// an unconfirmed result. A verified grant completes authorize immediately.
    /// Other commands still need a fresh claim before the action can start.
    public func finishGrantWrite(_ write: GrantWrite, result: GrantWriteResult, at now: ContinuousClock.Instant) -> Bool {
        transition(at: now) { state in
            guard case .writing(let current) = state, current === write else { return false }
            switch result {
            case .moreWritesRequired:
                state = .needsWrite(write)
            case .grantVerified:
                state = write.match.request.command == .authorize ? .approved(write.match, .granted) : .granted(write)
            case .unconfirmed:
                state = .unresolved(write)
            }
            return true
        }
    }

    /// Recheck the effective grant and all live gates at the actual handoff.
    /// Neither a write claim nor the grant readback authorizes this action.
    public func claim(
        _ match: Match,
        after grant: GrantWrite,
        identity: Identity,
        at now: ContinuousClock.Instant
    ) -> ApprovedAction? {
        transition(at: now) { state in
            guard case .granted(let current) = state, current === grant, grant.match === match else { return nil }
            guard identity == .matches else {
                state = .approved(match, .partial)
                return nil
            }
            let action = ApprovedAction(match)
            state = .dispatched(action)
            return action
        }
    }

    /// A refusal can rule out the action, but the grant already changed.
    public func finish(_ action: ApprovedAction, outcome: ControlReply.Outcome, at now: ContinuousClock.Instant) {
        transition(at: now) { state in
            guard case .dispatched(let current) = state, current === action else { return }
            switch outcome {
            case .applied, .partial, .ioFailure, .unconfirmed:
                state = .approved(action.match, outcome)
            case .invalid, .rejected, .unavailable, .busy, .denied, .needsApproval, .unidentified, .disabled:
                state = .approved(action.match, .partial)
            case .granted, .noRequest:
                state.withdraw()
            }
        }
    }

    /// For the no-write path, contradictions close the connection without a
    /// reply. Set verifiedNoEffects only for a rejection after handoff when
    /// the owner has ruled out every change. During grant work this call stops
    /// the request with the evidence so far. After dispatch use the ApprovedAction.
    public func finish(
        _ match: Match,
        approval: ControlReply.Approval,
        outcome: ControlReply.Outcome,
        reason: ControlReply.DenialReason? = nil,
        verifiedNoEffects: Bool = false,
        at now: ContinuousClock.Instant
    ) {
        transition(at: now) { state in
            let claimed: Bool
            switch state {
            case .writing(let write), .needsWrite(let write):
                if write.match === match { state = .unresolved(write) }
                return
            case .granted(let grant):
                if grant.match === match { state = .approved(match, .partial) }
                return
            case .matched(let current, let handedOff) where current === match:
                claimed = handedOff
            default:
                return
            }
            let consistent = verifiedNoEffects
                ? claimed && outcome == .rejected
                : outcome.requiresClaim == claimed
            guard outcome != .noRequest, consistent else {
                state.withdraw()
                return
            }
            state = .decision(for: match.request.requirement, approval: approval, outcome: outcome, reason: reason)
        }
    }

    /// Latch any client payload, EOF or invalidation immediately on the owner,
    /// before notifying other work. Drop even a reply still waiting for delivery.
    public func withdraw() {
        stateLock.withLock { $0.withdraw() }
    }

    /// Take at most one decision. The owner must also bound any flush by closeDeadline.
    public func takeTerminal(at now: ContinuousClock.Instant) -> Terminal? {
        transition(at: now) { state in
            guard case .terminal(let result) = state else { return nil }
            state = .taken
            return result
        }
    }

    // Keep expiry and the corresponding decision in one critical section.
    // No client callbacks, identity lookups, effect dispatch or I/O under this lock.
    private func transition<Result: Sendable>(
        at now: ContinuousClock.Instant,
        _ update: @Sendable (inout State) -> Result
    ) -> Result {
        stateLock.withLock { state in
            if now >= closeDeadline {
                state.withdraw()
            } else if now >= matchDeadline, case .waiting = state {
                state = .refusal(.noRequest)
            }
            return update(&state)
        }
    }
}

private extension ControlCommand {
    var allowsGrantWrites: Bool {
        switch self {
        case .authorize, .set, .toggleSetting, .toggleThawBar, .revealItem:
            true
        case .dumpItems, .restorePerAppHides, .toggleHidden, .toggleAlwaysHidden, .search,
             .toggleApplicationMenus, .toggleZenMode, .toggleLayoutEditor, .openSettings:
            false
        }
    }
}

private extension ControlReply.Outcome {
    var requiresClaim: Bool {
        switch self {
        case .applied, .granted, .partial, .unconfirmed, .ioFailure:
            true
        case .invalid, .rejected, .unavailable, .busy, .noRequest, .denied, .needsApproval, .unidentified, .disabled:
            false
        }
    }
}
