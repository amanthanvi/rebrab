//
//  ControlHostConnectionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import RebrabCtlProtocol
import Testing

struct ControlHostConnectionTests {
    let start = ContinuousClock.Instant.now
    private let nonce = "0123456789abcdef0123456789abcdef"
    private var prefix: String { "rebrab://ctl-v1/\(nonce)/" }

    func connection() throws -> ControlHostConnection {
        let greeting = try #require(ControlGreeting(scheme: .rebrab, nonce: nonce))
        return ControlHostConnection(greeting: greeting, acceptedAt: start)
    }

    private func event(_ text: String, scheme: ControlGreeting.Scheme = .rebrab) -> ControlURL {
        ControlURL(decoding: Data(text.utf8), scheme: scheme)
    }

    func match(_ host: ControlHostConnection, _ command: String = "search") throws -> ControlHostConnection.Match {
        try #require(host.receive(event(prefix + command), identity: .matches, at: start))
    }

    func compete<Value: Sendable>(_ operation: @escaping @Sendable () -> Value?) async -> [Value] {
        await withTaskGroup(of: Value?.self) { group in
            for _ in 0..<32 {
                group.addTask { operation() }
            }
            var results = [Value]()
            for await result in group {
                if let result { results.append(result) }
            }
            return results
        }
    }
}

extension ControlHostConnectionTests {
    @Test("Concurrent callbacks can match, claim and take a reply only once")
    func concurrentHandoff() async throws {
        let host = try connection()
        let input = event(prefix + "search")
        let now = start
        let matches = await compete { host.receive(input, identity: .matches, at: now) }
        try #require(matches.count == 1)
        let request = matches[0]
        let claims = await compete { host.claim(request, identity: .matches, at: now) ? true : nil }
        #expect(claims == [true])
        host.finish(request, approval: .notRequired, outcome: .applied, at: now)
        let decisions = await compete { host.takeTerminal(at: now) }
        let reply = try #require(ControlReply(for: .noApprovalRequired, approval: .notRequired, outcome: .applied))
        #expect(decisions == [.reply(reply)])
    }

    @Test("Withdrawal wins over simultaneous completion before the terminal is taken")
    func concurrentWithdrawal() async throws {
        let host = try connection()
        let request = try match(host)
        try #require(host.claim(request, identity: .matches, at: start))
        let now = start
        await withTaskGroup(of: Void.self) { group in
            group.addTask { host.finish(request, approval: .notRequired, outcome: .applied, at: now) }
            group.addTask { host.withdraw() }
        }
        #expect(host.takeTerminal(at: now) == .closeWithoutReply)
        #expect(host.takeTerminal(at: now) == nil)
    }

    @Test("Unrelated events leave the nonce available. A match and its claim are each single use")
    func replay() throws {
        let host = try connection()
        let other = "rebrab://ctl-v1/\(String(repeating: "f", count: 32))/"
        for text in ["rebrab://search", "rebrab://ctl-v1/bad/search", other + "search", other + "bad"] {
            #expect(host.receive(event(text), identity: .missing, at: start) == nil)
        }
        let request = try match(host, "set?key=x&value=a%2Bb")
        let expected = try ControlRequest(arguments: ["set", "x=a+b"])
        #expect(request.request == expected)
        #expect(host.receive(event(prefix + "search"), identity: .mismatch, at: start) == nil)
        #expect(host.claim(request, identity: .matches, at: start))
        #expect(!host.claim(request, identity: .matches, at: start))
        host.finish(request, approval: .approved, outcome: .applied, at: start)
        host.finish(request, approval: .approved, outcome: .partial, at: start)
        let reply = try #require(ControlReply(for: .approvalRequired, approval: .approved, outcome: .applied))
        #expect(host.takeTerminal(at: start) == .reply(reply))
        #expect(host.receive(event(prefix + "search"), identity: .matches, at: start) == nil)
        #expect(host.takeTerminal(at: start) == nil)
    }

    @Test("The first recognizable nonce is spent even on malformed commands, wrong schemes or missing credentials")
    func invalid() throws {
        let wrongScheme = event("rebrab-test://ctl-v1/\(nonce)/search", scheme: .test)
        let malformed = event(prefix + "set?key=x")
        let valid = event(prefix + "search")
        let cases: [(ControlURL, ControlHostConnection.Identity, ControlReply.Outcome)] = [
            (wrongScheme, .matches, .invalid),
            (malformed, .matches, .invalid),
            (event(prefix + String(repeating: "x", count: ControlURL.maximumBytes)), .matches, .invalid),
            (malformed, .mismatch, .unidentified),
            (valid, .mismatch, .unidentified),
            (valid, .missing, .unidentified),
        ]
        for (input, identity, outcome) in cases {
            let host = try connection()
            #expect(host.receive(input, identity: identity, at: start) == nil)
            #expect(host.receive(valid, identity: .matches, at: start) == nil)
            let reply = try #require(ControlReply(for: .noApprovalRequired, approval: .notEvaluated, outcome: outcome))
            #expect(host.takeTerminal(at: start) == .reply(reply))
            #expect(host.takeTerminal(at: start) == nil)
        }
    }

    @Test("A callback for an old connection cannot claim or complete an identical request on its replacement")
    func staleCallback() throws {
        let old = try connection()
        let stale = try match(old)
        old.withdraw()
        let host = try connection()
        let current = try match(host)
        #expect(!host.claim(stale, identity: .matches, at: start))
        host.finish(stale, approval: .notEvaluated, outcome: .busy, at: start)
        #expect(host.claim(current, identity: .matches, at: start))
        host.finish(stale, approval: .notRequired, outcome: .applied, at: start)
        #expect(host.takeTerminal(at: start) == nil)
        host.finish(current, approval: .notRequired, outcome: .partial, at: start)
        let reply = try #require(ControlReply(for: .noApprovalRequired, approval: .notRequired, outcome: .partial))
        #expect(host.takeTerminal(at: start) == .reply(reply))
    }

    @Test("At ten seconds the match window has closed in either callback order", arguments: [false, true])
    func matchCutoff(timerFirst: Bool) throws {
        let host = try connection()
        let cutoff = start + .seconds(10)
        let reply = try #require(ControlReply(for: .noApprovalRequired, approval: .notEvaluated, outcome: .noRequest))
        #expect(host.takeTerminal(at: cutoff - .nanoseconds(1)) == nil)
        if timerFirst { #expect(host.takeTerminal(at: cutoff) == .reply(reply)) }
        #expect(host.receive(event(prefix + "search"), identity: .matches, at: cutoff) == nil)
        if !timerFirst { #expect(host.takeTerminal(at: cutoff) == .reply(reply)) }
        #expect(host.takeTerminal(at: start + .seconds(115)) == nil)
    }

    @Test("A timely match survives the ten second timer but never extends the absolute lifetime")
    func timelyMatch() throws {
        let host = try connection()
        let matchBy = start + .seconds(10)
        let last = start + .seconds(115) - .nanoseconds(1)
        let request = try #require(host.receive(event(prefix + "authorize"), identity: .matches, at: matchBy - .nanoseconds(1)))
        #expect(host.takeTerminal(at: matchBy) == nil)
        #expect(host.claim(request, identity: .matches, at: last))
        host.finish(request, approval: .approved, outcome: .granted, at: last)
        let reply = try #require(ControlReply(for: .authorize, approval: .approved, outcome: .granted))
        #expect(host.takeTerminal(at: last) == .reply(reply))
    }

    @Test("At 115 seconds neither a claim nor a reply can beat the close timer", arguments: [false, true])
    func closeCutoff(timerFirst: Bool) throws {
        let cutoff = start + .seconds(115)
        for claimed in [false, true] {
            let host = try connection()
            let request = try match(host)
            if claimed { #expect(host.claim(request, identity: .matches, at: start)) }
            if timerFirst { #expect(host.takeTerminal(at: cutoff) == .closeWithoutReply) }
            if !claimed { #expect(!host.claim(request, identity: .matches, at: cutoff)) }
            host.finish(request, approval: .notRequired, outcome: .applied, at: cutoff)
            if !timerFirst { #expect(host.takeTerminal(at: cutoff) == .closeWithoutReply) }
            #expect(host.takeTerminal(at: cutoff) == nil)
        }
    }

    @Test("A delayed timer cannot deliver a pending success or no-request after the hard stop")
    func lateDelivery() throws {
        let empty = try connection()
        let host = try connection()
        let request = try match(host)
        #expect(host.claim(request, identity: .matches, at: start))
        host.finish(request, approval: .notRequired, outcome: .applied, at: start)
        for connection in [empty, host] {
            #expect(connection.takeTerminal(at: start + .seconds(120)) == .closeWithoutReply)
        }
    }

    @Test("Payload, EOF or invalidation latch withdrawal before any delayed matching or admission")
    func withdrawal() throws {
        let empty = try connection()
        empty.withdraw()
        #expect(empty.receive(event(prefix + "search"), identity: .matches, at: start) == nil)
        #expect(empty.takeTerminal(at: start + .seconds(10)) == .closeWithoutReply)
        for claimed in [false, true] {
            let host = try connection()
            let request = try match(host)
            if claimed { #expect(host.claim(request, identity: .matches, at: start)) }
            host.withdraw()
            #expect(!host.claim(request, identity: .matches, at: start))
            host.finish(request, approval: .notEvaluated, outcome: .busy, at: start)
            host.finish(request, approval: .notRequired, outcome: .applied, at: start)
            #expect(host.takeTerminal(at: start) == .closeWithoutReply)
            host.withdraw()
            #expect(host.takeTerminal(at: start) == nil)
        }
    }

    @Test("A fresh identity check is required at the claim")
    func identityChanged() throws {
        for identity in [ControlHostConnection.Identity.missing, .mismatch] {
            let host = try connection()
            let request = try match(host)
            #expect(!host.claim(request, identity: identity, at: start))
            #expect(!host.claim(request, identity: .matches, at: start))
            let reply = try #require(ControlReply(for: .noApprovalRequired, approval: .notEvaluated, outcome: .unidentified))
            #expect(host.takeTerminal(at: start) == .reply(reply))
        }
    }

    @Test("Withdrawal before delivery discards a queued success")
    func pendingReply() throws {
        let host = try connection()
        let request = try match(host)
        #expect(host.claim(request, identity: .matches, at: start))
        host.finish(request, approval: .notRequired, outcome: .applied, at: start)
        host.withdraw()
        #expect(host.takeTerminal(at: start) == .closeWithoutReply)
    }

    @Test("A possible grant write preserves uncertainty even when approval could not be verified")
    func uncertainGrant() throws {
        let host = try connection()
        let request = try match(host, "set?key=x&value=y")
        #expect(host.claim(request, identity: .matches, at: start))
        host.finish(request, approval: .notEvaluated, outcome: .unconfirmed, at: start)
        let reply = try #require(ControlReply(for: .approvalRequired, approval: .notEvaluated, outcome: .unconfirmed))
        #expect(host.takeTerminal(at: start) == .reply(reply))
        #expect(ControlResult(decoding: reply.encoded, for: .approvalRequired).exitCode == 74)
    }

    @Test("A refusal before claim preserves the command's approval and prevents later admission")
    func refusal() throws {
        let host = try connection()
        let request = try match(host, "authorize")
        host.finish(request, approval: .denied, outcome: .denied, reason: .cooldown, at: start)
        #expect(!host.claim(request, identity: .matches, at: start))
        let reply = try #require(ControlReply(for: .authorize, approval: .denied, outcome: .denied, reason: .cooldown))
        #expect(host.takeTerminal(at: start) == .reply(reply))
    }

    @Test("An existing grant and a verified no-effect refusal after handoff yield exit 65")
    func verifiedRefusal() throws {
        let host = try connection()
        let request = try match(host, "reveal-item?bundle=org.test")
        try #require(host.claim(request, identity: .matches, at: start))
        host.finish(request, approval: .approved, outcome: .rejected, verifiedNoEffects: true, at: start)
        host.finish(request, approval: .approved, outcome: .applied, at: start)
        let reply = try #require(ControlReply(for: .approvalRequired, approval: .approved, outcome: .rejected))
        #expect(host.takeTerminal(at: start) == .reply(reply))
        #expect(ControlResult(decoding: reply.encoded, for: .approvalRequired).exitCode == 65)
        #expect(host.takeTerminal(at: start) == nil)
    }

    @Test("A no-effect assertion cannot turn an admitted command into a retryable failure or a success")
    func inconsistentEvidence() throws {
        for outcome in [ControlReply.Outcome.busy, .noRequest, .applied, .partial] {
            let host = try connection()
            let request = try match(host, "reveal-item?bundle=org.test")
            try #require(host.claim(request, identity: .matches, at: start))
            host.finish(request, approval: .approved, outcome: outcome, verifiedNoEffects: true, at: start)
            #expect(host.takeTerminal(at: start) == .closeWithoutReply)
        }
    }

    @Test("An inconsistent completion cannot be upgraded to success, even by a second callback")
    func contradictions() throws {
        let cases: [(Bool, ControlReply.Approval, ControlReply.Outcome)] = [
            (false, .approved, .applied),
            (false, .notEvaluated, .noRequest),
            (true, .approved, .granted),
            (true, .notRequired, .applied),
            (true, .approved, .busy),
            (true, .notEvaluated, .noRequest),
            (true, .approved, .rejected),
            (true, .notEvaluated, .disabled),
        ]
        for (claimed, approval, outcome) in cases {
            let host = try connection()
            let request = try match(host, "set?key=x&value=y")
            if claimed { #expect(host.claim(request, identity: .matches, at: start)) }
            host.finish(request, approval: approval, outcome: outcome, at: start)
            #expect(!host.claim(request, identity: .matches, at: start))
            host.finish(request, approval: .approved, outcome: .applied, at: start)
            #expect(host.takeTerminal(at: start) == .closeWithoutReply)
        }
    }
}
