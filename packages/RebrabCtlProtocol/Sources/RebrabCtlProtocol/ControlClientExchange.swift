//
//  ControlClientExchange.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// One command on an already verified stream. Serialize calls on one owner and pass
/// the current continuous time at each call. Keep the write side open while waiting.
public final class ControlClientExchange {
    public enum Event: Sendable {
        case bytes(Data)
        case endOfStream
        case reset
        case ioFailure
        case openSucceeded
        case openFailed
        case timer
    }

    private enum Phase {
        case greeting
        case ready(Data)
        case reply
        case awaitingEOF(ControlReply)

        var invoked: Bool {
            switch self {
            case .greeting, .ready: false
            case .reply, .awaitingEOF: true
            }
        }

        var endOfStream: ControlResult {
            switch self {
            case .greeting: .notSent(.busy)
            case .ready: .notSent(.ioFailure)
            case .reply: .unconfirmed(.malformedReply)
            case .awaitingEOF(let reply): .reply(reply)
            }
        }
    }

    private let request: ControlRequest
    private let startedAt: ContinuousClock.Instant
    private var phase = Phase.greeting
    private var line = Data()

    /// Once set, no further event can revise the result or allow another open.
    public private(set) var result: ControlResult?

    /// Capture the start before discovery so verifying the listener spends the same greeting budget.
    public init(request: ControlRequest, startedAt: ContinuousClock.Instant) {
        self.request = request
        self.startedAt = startedAt
    }

    /// The greeting has three seconds. Once it arrives, only the original overall deadline
    /// remains. The owner must deliver a timer event even if the stream and opener are silent.
    public var deadline: ContinuousClock.Instant? {
        guard result == nil else { return nil }
        if case .greeting = phase { return startedAt + .seconds(3) }
        return startedAt + .seconds(120)
    }

    /// Call immediately before invoking open. Returns the canonical URL bytes once,
    /// after a valid greeting. From that point even an opener error cannot rule out delivery.
    public func beginOpen(at now: ContinuousClock.Instant) -> Data? {
        guard checkDeadline(at: now), case .ready(let url) = phase else { return nil }
        phase = .reply
        return url
    }

    /// Feed every byte in stream order, including any read ahead before opening.
    /// Signal EOF explicitly. An empty chunk cannot complete a terminal reply.
    public func receive(_ event: Event, at now: ContinuousClock.Instant) {
        guard checkDeadline(at: now) else { return }
        switch event {
        case .bytes(let bytes):
            receiveBytes(bytes)
        case .endOfStream:
            result = phase.endOfStream
        case .reset:
            if case .greeting = phase {
                result = .notSent(.busy)
            } else {
                result = ioFailure
            }
        case .ioFailure:
            result = ioFailure
        case .openSucceeded, .openFailed, .timer:
            // Neither opener callback proves anything about delivery or completion.
            break
        }
    }

    private var ioFailure: ControlResult {
        phase.invoked ? .unconfirmed(.ioFailure) : .notSent(.ioFailure)
    }

    private func checkDeadline(at now: ContinuousClock.Instant) -> Bool {
        guard let deadline else { return false }
        guard now < deadline else {
            result = phase.invoked ? .unconfirmed(.timeout) : .notSent(.greetingTimeout)
            return false
        }
        return true
    }

    private func receiveBytes(_ bytes: Data) {
        guard !bytes.isEmpty else { return }
        switch phase {
        case .greeting:
            guard let line = readLine(bytes, limit: ControlGreeting.maximumBytes) else { return }
            guard let greeting = ControlGreeting(decoding: line) else {
                result = .notSent(.malformedGreeting)
                return
            }
            guard let url = request.encoded(for: greeting) else {
                result = .notSent(.usage)
                return
            }
            phase = .ready(url)
        case .ready:
            result = .notSent(.malformedGreeting)
        case .reply:
            guard let line = readLine(bytes, limit: ControlReply.maximumBytes) else { return }
            guard let reply = ControlReply(decoding: line, for: request.requirement) else {
                result = .unconfirmed(.malformedReply)
                return
            }
            phase = .awaitingEOF(reply)
        case .awaitingEOF:
            result = .unconfirmed(.malformedReply)
        }
    }

    private func readLine(_ bytes: Data, limit: Int) -> Data? {
        let malformed: ControlResult = phase.invoked ? .unconfirmed(.malformedReply) : .notSent(.malformedGreeting)
        guard bytes.count <= limit - line.count else {
            result = malformed
            return nil
        }
        line.append(bytes)
        guard bytes.contains(UInt8(ascii: "\n")) else {
            if line.count == limit { result = malformed }
            return nil
        }
        // Pass the entire read to the codec so it sees any bytes after the LF.
        defer { line = Data() }
        return line
    }
}
