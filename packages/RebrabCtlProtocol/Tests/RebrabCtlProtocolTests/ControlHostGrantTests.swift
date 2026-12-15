//
//  ControlHostGrantTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import RebrabCtlProtocol
import Testing

extension ControlHostConnectionTests {
    private func expectDecision(
        _ host: ControlHostConnection,
        _ match: ControlHostConnection.Match,
        _ approval: ControlReply.Approval,
        _ outcome: ControlReply.Outcome,
        exit: Int32
    ) throws {
        let reply = try #require(ControlReply(for: match.request.requirement, approval: approval, outcome: outcome))
        #expect(host.takeTerminal(at: start) == .reply(reply))
        #expect(ControlResult(decoding: reply.encoded, for: match.request.requirement).exitCode == exit)
        #expect(host.takeTerminal(at: start) == nil)
    }

    @Test("Every grant write and the single action need separate, ordered claims", arguments: [
        "set?key=x&value=y", "toggle-setting?key=x", "toggle-thawbar", "reveal-item?bundle=org.test",
    ])
    func grantThenAction(command: String) throws {
        let host = try connection()
        let request = try match(host, command)
        var previous: ControlHostConnection.GrantWrite?
        for _ in 0..<4 {
            let step = try #require(host.claimGrantWrite(request, after: previous, identity: .matches, at: start))
            #expect(host.claimGrantWrite(request, after: previous, identity: .matches, at: start) == nil)
            #expect(host.claimGrantWrite(request, after: step, identity: .matches, at: start) == nil)
            #expect(host.claim(request, after: step, identity: .matches, at: start) == nil)
            #expect(!host.claim(request, identity: .matches, at: start))
            try #require(host.finishGrantWrite(step, result: .moreWritesRequired, at: start))
            #expect(!host.finishGrantWrite(step, result: .grantVerified, at: start))
            #expect(host.claimGrantWrite(request, after: previous, identity: .matches, at: start) == nil)
            #expect(host.claim(request, after: step, identity: .matches, at: start) == nil)
            previous = step
        }
        let last = try #require(host.claimGrantWrite(request, after: previous, identity: .matches, at: start))
        try #require(host.finishGrantWrite(last, result: .grantVerified, at: start))
        #expect(host.claimGrantWrite(request, after: last, identity: .matches, at: start) == nil)
        #expect(!host.claim(request, identity: .matches, at: start))
        let action = try #require(host.claim(request, after: last, identity: .matches, at: start))
        #expect(host.claim(request, after: last, identity: .matches, at: start) == nil)
        #expect(!host.finishGrantWrite(last, result: .unconfirmed, at: start))
        host.finish(request, approval: .approved, outcome: .applied, at: start)
        #expect(host.takeTerminal(at: start) == nil)
        host.finish(action, outcome: .applied, at: start)
        host.finish(action, outcome: .rejected, at: start)
        try expectDecision(host, request, .approved, .applied, exit: 0)
    }

    @Test("Authorize ends at the verified grant without offering an action")
    func authorizeOnly() throws {
        let host = try connection()
        let request = try match(host, "authorize")
        let step = try #require(host.claimGrantWrite(request, identity: .matches, at: start))
        try #require(host.finishGrantWrite(step, result: .grantVerified, at: start))
        #expect(host.claim(request, after: step, identity: .matches, at: start) == nil)
        #expect(!host.claim(request, identity: .matches, at: start))
        #expect(!host.finishGrantWrite(step, result: .unconfirmed, at: start))
        try expectDecision(host, request, .approved, .granted, exit: 0)
    }

    @Test("A deputy, a trusted restore and plain actions have no ordinary grant writes", arguments: [
        "dump-items", "restore-per-app-hides?build=com.amanthanvi.rebrab",
        "toggle-hidden", "toggle-always-hidden", "search", "toggle-application-menus",
        "toggle-zen-mode", "toggle-layout-editor", "open-settings",
    ])
    func noGrantAuthority(command: String) throws {
        let host = try connection()
        let request = try match(host, command)
        #expect(host.claimGrantWrite(request, identity: .matches, at: start) == nil)
        try #require(host.claim(request, identity: .matches, at: start))
        #expect(host.claimGrantWrite(request, identity: .matches, at: start) == nil)
        let approval: ControlReply.Approval = command == "dump-items" ? .approved : .notRequired
        host.finish(request, approval: approval, outcome: .applied, at: start)
        try expectDecision(host, request, approval, .applied, exit: 0)
    }

    @Test("An uncertain write stops the request and cannot become success or a retryable failure",
          arguments: ["authorize", "toggle-thawbar"])
    func uncertainWrite(command: String) throws {
        let host = try connection()
        let request = try match(host, command)
        let step = try #require(host.claimGrantWrite(request, identity: .matches, at: start))
        try #require(host.finishGrantWrite(step, result: .unconfirmed, at: start))
        #expect(!host.finishGrantWrite(step, result: .grantVerified, at: start))
        #expect(host.claimGrantWrite(request, after: step, identity: .matches, at: start) == nil)
        #expect(host.claim(request, after: step, identity: .matches, at: start) == nil)
        host.finish(request, approval: .notEvaluated, outcome: .busy, at: start)
        try expectDecision(host, request, .notEvaluated, .unconfirmed, exit: 74)
    }

    @Test("Later failures cannot erase a possible write or a verified new grant",
          arguments: [ControlReply.Outcome.busy, .rejected, .disabled, .unavailable, .denied, .unidentified])
    func grantThenRefusal(outcome: ControlReply.Outcome) throws {
        for phase in 0...3 {
            let host = try connection()
            let request = try match(host, "toggle-thawbar")
            let step = try #require(host.claimGrantWrite(request, identity: .matches, at: start))
            if phase > 0 {
                let result: ControlHostConnection.GrantWriteResult = phase == 1 ? .moreWritesRequired : .grantVerified
                try #require(host.finishGrantWrite(step, result: result, at: start))
            }
            if phase == 3 {
                let action = try #require(host.claim(request, after: step, identity: .matches, at: start))
                host.finish(action, outcome: outcome, at: start)
            } else {
                host.finish(request, approval: .notEvaluated, outcome: outcome, verifiedNoEffects: outcome == .rejected, at: start)
            }
            #expect(host.claim(request, after: step, identity: .matches, at: start) == nil)
            if phase < 2 {
                try expectDecision(host, request, .notEvaluated, .unconfirmed, exit: 74)
            } else {
                try expectDecision(host, request, .approved, .partial, exit: 74)
            }
        }
    }
}

extension ControlHostConnectionTests {
    @Test("Neither a previous step nor an identical connection can supply the current write's result or claim")
    func staleGrantCallbacks() throws {
        let host = try connection()
        let other = try connection()
        let request = try match(host, "toggle-thawbar")
        let foreign = try match(other, "toggle-thawbar")
        let unrelated = try #require(other.claimGrantWrite(foreign, identity: .matches, at: start))
        #expect(host.claimGrantWrite(foreign, identity: .missing, at: start) == nil)
        #expect(host.claimGrantWrite(request, after: unrelated, identity: .matches, at: start) == nil)
        let first = try #require(host.claimGrantWrite(request, identity: .matches, at: start))
        #expect(!host.finishGrantWrite(unrelated, result: .grantVerified, at: start))
        try #require(host.finishGrantWrite(first, result: .moreWritesRequired, at: start))
        #expect(host.claimGrantWrite(request, after: unrelated, identity: .missing, at: start) == nil)
        #expect(host.claimGrantWrite(foreign, after: first, identity: .matches, at: start) == nil)
        let last = try #require(host.claimGrantWrite(request, after: first, identity: .matches, at: start))
        #expect(!host.finishGrantWrite(first, result: .grantVerified, at: start))
        #expect(!host.finishGrantWrite(first, result: .unconfirmed, at: start))
        host.finish(foreign, approval: .notEvaluated, outcome: .busy, at: start)
        try #require(host.finishGrantWrite(last, result: .grantVerified, at: start))
        try #require(other.finishGrantWrite(unrelated, result: .grantVerified, at: start))
        #expect(host.claim(request, after: first, identity: .matches, at: start) == nil)
        #expect(host.claim(request, after: unrelated, identity: .missing, at: start) == nil)
        #expect(host.claim(foreign, after: last, identity: .matches, at: start) == nil)
        let action = try #require(host.claim(request, after: last, identity: .matches, at: start))
        let stale = try #require(other.claim(foreign, after: unrelated, identity: .matches, at: start))
        host.finish(stale, outcome: .applied, at: start)
        #expect(host.takeTerminal(at: start) == nil)
        host.finish(action, outcome: .unconfirmed, at: start)
        try expectDecision(host, request, .approved, .unconfirmed, exit: 74)
    }

    @Test("Identity loss refuses the first write and preserves evidence at each later claim",
          arguments: [ControlHostConnection.Identity.missing, .mismatch])
    func grantIdentity(identity: ControlHostConnection.Identity) throws {
        let initial = try connection()
        let pending = try match(initial, "authorize")
        #expect(initial.claimGrantWrite(pending, identity: identity, at: start) == nil)
        #expect(initial.claimGrantWrite(pending, identity: .matches, at: start) == nil)
        try expectDecision(initial, pending, .notEvaluated, .unidentified, exit: 77)

        let host = try connection()
        let request = try match(host, "toggle-thawbar")
        let step = try #require(host.claimGrantWrite(request, identity: .matches, at: start))
        try #require(host.finishGrantWrite(step, result: .moreWritesRequired, at: start))
        #expect(host.claimGrantWrite(request, after: step, identity: identity, at: start) == nil)
        #expect(host.claimGrantWrite(request, after: step, identity: .matches, at: start) == nil)
        try expectDecision(host, request, .notEvaluated, .unconfirmed, exit: 74)

        let approved = try connection()
        let command = try match(approved, "toggle-thawbar")
        let grant = try #require(approved.claimGrantWrite(command, identity: .matches, at: start))
        try #require(approved.finishGrantWrite(grant, result: .grantVerified, at: start))
        #expect(approved.claim(command, after: grant, identity: identity, at: start) == nil)
        #expect(approved.claim(command, after: grant, identity: .matches, at: start) == nil)
        try expectDecision(approved, command, .approved, .partial, exit: 74)
    }

    @Test("No success without a verified grant and a distinct action handoff", arguments: ["authorize", "toggle-thawbar"])
    func prematureSuccess(command: String) throws {
        let host = try connection()
        let request = try match(host, command)
        let step = try #require(host.claimGrantWrite(request, identity: .matches, at: start))
        let success: ControlReply.Outcome = command == "authorize" ? .granted : .applied
        host.finish(request, approval: .approved, outcome: success, at: start)
        #expect(!host.finishGrantWrite(step, result: .grantVerified, at: start))
        try expectDecision(host, request, .notEvaluated, .unconfirmed, exit: 74)
    }

    @Test("After a new grant only an action outcome can complete the command",
          arguments: [ControlReply.Outcome.partial, .ioFailure, .unconfirmed, .granted, .noRequest])
    func actionEvidence(outcome: ControlReply.Outcome) throws {
        let host = try connection()
        let request = try match(host, "toggle-thawbar")
        let grant = try #require(host.claimGrantWrite(request, identity: .matches, at: start))
        try #require(host.finishGrantWrite(grant, result: .grantVerified, at: start))
        let action = try #require(host.claim(request, after: grant, identity: .matches, at: start))
        host.finish(action, outcome: outcome, at: start)
        host.finish(action, outcome: .applied, at: start)
        if outcome == .granted || outcome == .noRequest {
            #expect(host.takeTerminal(at: start) == .closeWithoutReply)
        } else {
            try expectDecision(host, request, .approved, outcome, exit: 74)
        }
    }

    @Test("Withdrawal or the absolute deadline wins at each write, readback, handoff and delivery",
          arguments: [false, true], 0...6)
    func interruptedGrant(expire: Bool, boundary: Int) throws {
        let host = try connection()
        let request = try match(host, "toggle-thawbar")
        let last = host.closeDeadline - .nanoseconds(1)
        func time(_ step: Int) -> ContinuousClock.Instant {
            if step == boundary && !expire { host.withdraw() }
            return expire && step == boundary ? host.closeDeadline : last
        }

        let first = host.claimGrantWrite(request, identity: .matches, at: time(0))
        #expect((first != nil) == (boundary > 0))
        if let first {
            let finished = host.finishGrantWrite(first, result: .moreWritesRequired, at: time(1))
            #expect(finished == (boundary > 1))
            let next = host.claimGrantWrite(request, after: first, identity: .matches, at: time(2))
            #expect((next != nil) == (boundary > 2))
            if let next {
                let verified = host.finishGrantWrite(next, result: .grantVerified, at: time(3))
                #expect(verified == (boundary > 3))
                let action = host.claim(request, after: next, identity: .matches, at: time(4))
                #expect((action != nil) == (boundary > 4))
                if let action { host.finish(action, outcome: .applied, at: time(5)) }
            }
        }
        #expect(host.takeTerminal(at: time(6)) == .closeWithoutReply)
        #expect(!host.claim(request, identity: .matches, at: start))
        #expect(host.takeTerminal(at: start) == nil)
    }
}

extension ControlHostConnectionTests {
    @Test("A no-write handoff and a first ordinary write exclude each other")
    func competingPaths() async throws {
        let host = try connection()
        let request = try match(host, "toggle-thawbar")
        let now = start
        async let direct = host.claim(request, identity: .matches, at: now)
        async let write = host.claimGrantWrite(request, identity: .matches, at: now)
        let (handedOff, step) = await (direct, write)
        #expect(handedOff == (step == nil))
        if let step {
            try #require(host.finishGrantWrite(step, result: .unconfirmed, at: now))
            try expectDecision(host, request, .notEvaluated, .unconfirmed, exit: 74)
        } else {
            host.finish(request, approval: .approved, outcome: .rejected, verifiedNoEffects: true, at: now)
            try expectDecision(host, request, .approved, .rejected, exit: 65)
        }
    }

    @Test("Competing writers, readbacks and effect owners win at most once per step")
    func concurrentGrant() async throws {
        let host = try connection()
        let request = try match(host, "toggle-thawbar")
        let now = start
        let first = await compete { host.claimGrantWrite(request, identity: .matches, at: now) }
        try #require(first.count == 1)
        let steps = await compete { host.finishGrantWrite(first[0], result: .moreWritesRequired, at: now) ? true : nil }
        #expect(steps == [true])
        let last = await compete { host.claimGrantWrite(request, after: first[0], identity: .matches, at: now) }
        try #require(last.count == 1)
        let verified = await compete { host.finishGrantWrite(last[0], result: .grantVerified, at: now) ? true : nil }
        #expect(verified == [true])
        let actions = await compete { host.claim(request, after: last[0], identity: .matches, at: now) }
        try #require(actions.count == 1)
        host.finish(actions[0], outcome: .applied, at: now)
        try expectDecision(host, request, .approved, .applied, exit: 0)
    }

    @Test("Conflicting readbacks cannot both decide the grant")
    func conflictingReadbacks() async throws {
        let host = try connection()
        let request = try match(host, "authorize")
        let step = try #require(host.claimGrantWrite(request, identity: .matches, at: start))
        let now = start
        async let accepted = host.finishGrantWrite(step, result: .grantVerified, at: now)
        async let failed = host.finishGrantWrite(step, result: .unconfirmed, at: now)
        let (granted, uncertain) = await (accepted, failed)
        #expect(granted != uncertain)
        if granted {
            try expectDecision(host, request, .approved, .granted, exit: 0)
        } else {
            try expectDecision(host, request, .notEvaluated, .unconfirmed, exit: 74)
        }
    }

    @Test("Withdrawal racing a later claim prevents any further progress")
    func concurrentGrantWithdrawal() async throws {
        let host = try connection()
        let request = try match(host, "toggle-thawbar")
        let step = try #require(host.claimGrantWrite(request, identity: .matches, at: start))
        try #require(host.finishGrantWrite(step, result: .moreWritesRequired, at: start))
        let now = start
        async let next = host.claimGrantWrite(request, after: step, identity: .matches, at: now)
        async let withdrawal: Void = host.withdraw()
        let (claim, _) = await (next, withdrawal)
        if let claim {
            #expect(!host.finishGrantWrite(claim, result: .grantVerified, at: now))
            #expect(host.claim(request, after: claim, identity: .matches, at: now) == nil)
        }
        #expect(host.claimGrantWrite(request, after: step, identity: .matches, at: now) == nil)
        #expect(host.takeTerminal(at: now) == .closeWithoutReply)
        #expect(host.takeTerminal(at: now) == nil)
    }

    @Test("Take racing withdrawal returns exactly one decision and never revises it")
    func takeVersusWithdrawal() async throws {
        let host = try connection()
        let request = try match(host, "authorize")
        let step = try #require(host.claimGrantWrite(request, identity: .matches, at: start))
        try #require(host.finishGrantWrite(step, result: .grantVerified, at: start))
        let now = start
        async let take = host.takeTerminal(at: now)
        async let withdrawal: Void = host.withdraw()
        let (decision, _) = await (take, withdrawal)
        let reply = try #require(ControlReply(for: .authorize, approval: .approved, outcome: .granted))
        #expect(decision == .reply(reply) || decision == .closeWithoutReply)
        #expect(host.takeTerminal(at: now) == nil)
    }
}
