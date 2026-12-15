//
//  ControlClientExchangeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import RebrabCtlProtocol
import Testing

struct ControlClientExchangeTests {
    private typealias Event = ControlClientExchange.Event

    private let start = ContinuousClock.Instant.now
    private let greeting = Data("REBRABCTL 1 rebrab 0123456789abcdef0123456789abcdef\n".utf8)
    private let applied = Data("REBRABCTL 1 approved applied\n".utf8)
    private let noRequest = Data("REBRABCTL 1 not-evaluated no-request\n".utf8)

    private func makeExchange(_ args: [String] = ["toggle-setting", "showOnHover"]) throws -> ControlClientExchange {
        try ControlClientExchange(request: ControlRequest(arguments: args), startedAt: start)
    }

    private func opened() throws -> ControlClientExchange {
        let exchange = try makeExchange()
        exchange.receive(.bytes(greeting), at: start)
        try #require(exchange.beginOpen(at: start) != nil)
        return exchange
    }

    @Test("Only one open can start, and even a successful callback and complete line still need EOF")
    func oneOpen() throws {
        let exchange = try makeExchange()
        #expect(exchange.beginOpen(at: start) == nil)
        exchange.receive(.bytes(greeting), at: start)
        try #require(exchange.beginOpen(at: start) != nil)
        #expect(exchange.beginOpen(at: start) == nil)
        exchange.receive(.openSucceeded, at: start)
        #expect(exchange.result == nil)
        exchange.receive(.bytes(applied), at: start)
        #expect(exchange.result == nil)
        exchange.receive(.endOfStream, at: start)
        #expect(exchange.result?.exitCode == 0)
        #expect(exchange.beginOpen(at: start) == nil)
        for event in [Event.bytes(noRequest), .endOfStream, .reset, .ioFailure, .openFailed, .timer] {
            exchange.receive(event, at: start + .seconds(121))
            #expect(exchange.result?.exitCode == 0)
        }
    }

    @Test("Every split of either scheme delivers the original nonce and command exactly once")
    func greetingSplits() throws {
        let request = try ControlRequest(arguments: ["set", "key=a", "value=+ #"])
        for scheme in [ControlGreeting.Scheme.rebrab, .test] {
            let hello = try #require(ControlGreeting(scheme: scheme, nonce: "0123456789abcdef0123456789abcdef"))
            let line = hello.encoded
            for split in 0...line.count {
                let exchange = ControlClientExchange(request: request, startedAt: start)
                exchange.receive(.bytes(line.prefix(split)), at: start)
                if split < line.count { #expect(exchange.beginOpen(at: start) == nil) }
                exchange.receive(.bytes(line.dropFirst(split)), at: start)
                let url = try #require(exchange.beginOpen(at: start))
                #expect(ControlURL(decoding: url, scheme: scheme) == .request(hello, request))
                #expect(exchange.beginOpen(at: start) == nil)
            }
        }
    }

    @Test("Every split of a terminal success or safe refusal waits for EOF")
    func replySplits() throws {
        for line in [applied, noRequest] {
            for split in 0...line.count {
                let exchange = try opened()
                exchange.receive(.bytes(line.prefix(split)), at: start)
                #expect(exchange.result == nil)
                exchange.receive(.bytes(line.dropFirst(split)), at: start)
                #expect(exchange.result == nil)
                exchange.receive(.endOfStream, at: start)
                #expect(exchange.result == ControlResult(decoding: line, for: .approvalRequired))
            }
        }
    }

    @Test("One-byte reads still use the caller's command to validate the terminal outcome")
    func commandEvidence() throws {
        let cases: [([String], String, Int32)] = [
            (["authorize"], "approved granted", 0),
            (["authorize"], "approved applied", 74),
            (["toggle-hidden"], "not-required applied", 0),
            (["toggle-hidden"], "approved applied", 74),
            (["restore-per-app-hides", "--build", ControlBuild.release.rawValue], "denied denied team-signed-cli", 77),
        ]
        for (args, fields, code) in cases {
            let exchange = try makeExchange(args)
            for byte in greeting { exchange.receive(.bytes(Data([byte])), at: start) }
            try #require(exchange.beginOpen(at: start) != nil)
            for byte in "REBRABCTL 1 \(fields)\n".utf8 { exchange.receive(.bytes(Data([byte])), at: start) }
            exchange.receive(.endOfStream, at: start)
            #expect(exchange.result?.exitCode == code)
        }
    }

    @Test("A close or reset before a full greeting is busy, but a malformed or premature line is incompatible")
    func greetingFailures() throws {
        for split in 0..<greeting.count {
            for event in [Event.endOfStream, .reset] {
                let exchange = try makeExchange()
                exchange.receive(.bytes(greeting.prefix(split)), at: start)
                exchange.receive(event, at: start)
                #expect(exchange.result == .notSent(.busy))
                #expect(exchange.result?.exitCode == 75)
                #expect(exchange.beginOpen(at: start) == nil)
            }
        }
        for chunks in [
            [applied], [Data([0x0A])], [greeting + Data([0])], [greeting + applied],
            [greeting, Data([0])], [greeting, applied], [greeting, greeting],
        ] {
            let exchange = try makeExchange()
            for chunk in chunks { exchange.receive(.bytes(chunk), at: start) }
            #expect(exchange.result == .notSent(.malformedGreeting))
            #expect(exchange.result?.exitCode == 69)
            #expect(exchange.beginOpen(at: start) == nil)
        }
    }

    @Test("The byte caps include LF and apply across reads before waiting for EOF")
    func limits() throws {
        for (invoked, limit) in [(false, ControlGreeting.maximumBytes), (true, ControlReply.maximumBytes)] {
            for count in [1, 2, 1_048_576] {
                let exchange = try invoked ? opened() : makeExchange()
                exchange.receive(.bytes(Data(repeating: 0x41, count: limit - 1)), at: start)
                #expect(exchange.result == nil)
                exchange.receive(.bytes(Data(repeating: 0x41, count: count)), at: start)
                #expect(exchange.result == (invoked ? .unconfirmed(.malformedReply) : .notSent(.malformedGreeting)))
            }
        }
    }

    @Test("A missing byte or any trailing data invalidates even proof of nonexecution")
    func replyFraming() throws {
        for line in [applied, noRequest] {
            for split in 0..<line.count {
                let exchange = try opened()
                exchange.receive(.bytes(line.prefix(split)), at: start)
                exchange.receive(.endOfStream, at: start)
                #expect(exchange.result == .unconfirmed(.malformedReply))
            }
            for extra in [Data([0]), Data([0x0A]), Data([0xFF]), line, greeting] {
                for chunks in [[line + extra], [line, extra]] {
                    let exchange = try opened()
                    for chunk in chunks { exchange.receive(.bytes(chunk), at: start) }
                    exchange.receive(.endOfStream, at: start)
                    #expect(exchange.result == .unconfirmed(.malformedReply))
                    #expect(exchange.result?.exitCode == 74)
                }
            }
        }
    }

    @Test("A reset never substitutes for EOF. A pre-open I/O failure rules out delivery")
    func connectionLoss() throws {
        let early = try makeExchange()
        early.receive(.ioFailure, at: start)
        #expect(early.result == .notSent(.ioFailure))
        for event in [Event.reset, .endOfStream, .ioFailure] {
            let ready = try makeExchange()
            ready.receive(.bytes(greeting), at: start)
            ready.receive(event, at: start)
            #expect(ready.result == .notSent(.ioFailure))
            #expect(ready.beginOpen(at: start) == nil)
        }
        for event in [Event.reset, .ioFailure] {
            for line in [Data(), applied, noRequest] {
                let exchange = try opened()
                exchange.receive(.bytes(line), at: start)
                exchange.receive(event, at: start)
                #expect(exchange.result == .unconfirmed(.ioFailure))
                #expect(exchange.result?.exitCode == 74)
            }
        }
    }

    @Test("Success, failure, late and absent opener callbacks all leave the framed outcome in charge")
    func callbacks() throws {
        let cases: [(Data, Int32)] = [
            (applied, 0), (noRequest, 75), (Data("REBRABCTL 1 approved busy\n".utf8), 75),
            (Data("REBRABCTL 1 approved partial\n".utf8), 74), (Data("REBRABCTL 1 denied denied\n".utf8), 77),
        ]
        for (line, code) in cases {
            let bytes = Event.bytes(line)
            for events in [
                [bytes], [.openSucceeded, bytes], [.openFailed, bytes], [bytes, .openSucceeded], [bytes, .openFailed],
            ] {
                let exchange = try opened()
                for event in events {
                    exchange.receive(event, at: start)
                    #expect(exchange.result == nil)
                }
                exchange.receive(.endOfStream, at: start)
                #expect(exchange.result == ControlResult(decoding: line, for: .approvalRequired))
                for late in [Event.openSucceeded, .openFailed] {
                    exchange.receive(late, at: start + .seconds(121))
                    #expect(exchange.result?.exitCode == code)
                }
            }
        }
    }

    @Test("Discovery and all greeting reads share three seconds. A late greeting cannot start an open")
    func greetingDeadline() throws {
        let limit = start + .seconds(3)
        for event in [Event.timer, .bytes(greeting.suffix(1)), .reset] {
            let exchange = try makeExchange()
            exchange.receive(.bytes(greeting.dropLast()), at: limit - .nanoseconds(1))
            #expect(exchange.deadline == limit)
            exchange.receive(event, at: limit)
            #expect(exchange.result == .notSent(.greetingTimeout))
            #expect(exchange.result?.exitCode == 75)
            exchange.receive(.bytes(greeting), at: limit + .seconds(1))
            #expect(exchange.beginOpen(at: limit + .seconds(1)) == nil)
        }
        let ready = try makeExchange()
        ready.receive(.bytes(greeting), at: start)
        #expect(ready.beginOpen(at: start + .seconds(120)) == nil)
        #expect(ready.result == .notSent(.greetingTimeout))
    }

    @Test("The overall deadline includes discovery, invocation and EOF, with no extension on reads")
    func overallDeadline() throws {
        let helloTime = start + .seconds(3) - .nanoseconds(1)
        let limit = start + .seconds(120)
        for offset in [-1, 0, 1] {
            let exchange = try makeExchange()
            exchange.receive(.bytes(greeting), at: helloTime)
            try #require(exchange.beginOpen(at: helloTime) != nil)
            exchange.receive(.timer, at: start + .seconds(3))
            exchange.receive(.bytes(noRequest), at: limit - .nanoseconds(1))
            #expect(exchange.deadline == limit)
            #expect(exchange.result == nil)
            exchange.receive(.endOfStream, at: limit + .nanoseconds(offset))
            #expect(exchange.result?.exitCode == (offset < 0 ? 75 : 74))
            if offset >= 0 { #expect(exchange.result == .unconfirmed(.timeout)) }
            #expect(exchange.deadline == nil)
        }
    }

    @Test("Without a timely reply and EOF even an opener error is uncertain. Late events cannot revive the request")
    func timeout() throws {
        let limit = start + .seconds(120)
        for events in [
            [Event.openSucceeded], [.openFailed], [], [.bytes(applied)], [.openFailed, .bytes(noRequest)],
        ] {
            for late in [Event.timer, .bytes(applied), .openFailed, .openSucceeded, .ioFailure] {
                let exchange = try opened()
                for event in events { exchange.receive(event, at: start) }
                #expect(exchange.result == nil)
                exchange.receive(late, at: limit)
                #expect(exchange.result == .unconfirmed(.timeout))
                exchange.receive(.bytes(noRequest), at: limit)
                exchange.receive(.endOfStream, at: limit)
                #expect(exchange.beginOpen(at: limit) == nil)
                #expect(exchange.result == .unconfirmed(.timeout))
                #expect(exchange.result?.exitCode == 74)
            }
        }
    }
}
