//
//  RecoveryAutoFinish.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Starts recovery after the required grants arrive, once the surface has seen them missing.
nonisolated struct RecoveryAutoFinish: Equatable, Sendable {
    struct Inputs: Equatable, Sendable {
        var granted: Bool
        var held: Bool
    }

    enum AttemptOutcome: Equatable, Sendable {
        case acknowledged
        case rejected
        case transportFailed
        case cancelled
    }

    static let maxRetries = 3

    private(set) var sawMissing: Bool
    private(set) var inFlight = false
    private(set) var acknowledged = false
    private var retryCount = 0

    var finished: Bool { inFlight || acknowledged }

    init(sawMissing: Bool = false) {
        self.sawMissing = sawMissing
    }

    mutating func note(_ inputs: Inputs) -> Bool {
        if !inputs.granted { sawMissing = true }
        guard !inFlight, eligible(inputs) else { return false }
        inFlight = true
        retryCount = 0
        return true
    }

    /// Checks the fresh preflight after a rejection or failed transport, even if the view's inputs did not change.
    @discardableResult
    mutating func completeAttempt(_ outcome: AttemptOutcome, current: Inputs? = nil) -> Bool {
        if outcome == .acknowledged { acknowledged = true }
        guard outcome == .rejected || outcome == .transportFailed,
              let current, eligible(current), retryCount < Self.maxRetries
        else {
            inFlight = false
            return false
        }
        retryCount += 1
        return true
    }

    mutating func shouldRetry(current: Inputs) -> Bool {
        guard eligible(current) else {
            inFlight = false
            return false
        }
        return true
    }

    private func eligible(_ inputs: Inputs) -> Bool {
        sawMissing && !acknowledged && inputs.granted && !inputs.held
    }
}

/// Owns a surface's finish task. An answer that arrives after cancellation cannot start another request.
@MainActor
final class RecoveryFinishRequest {
    private(set) var state: RecoveryAutoFinish
    private var requestID: UUID?
    private var task: Task<Void, Never>?
    private let sleepBeforeRetry: () async throws -> Void

    init(state: RecoveryAutoFinish, sleepBeforeRetry: @escaping () async throws -> Void = {
        try await Task.sleep(for: .milliseconds(250))
    }) {
        self.state = state
        self.sleepBeforeRetry = sleepBeforeRetry
    }

    @discardableResult
    func note(
        _ inputs: RecoveryAutoFinish.Inputs,
        refresh: @escaping () -> RecoveryAutoFinish.Inputs,
        send: @escaping () async -> RecoveryAutoFinish.AttemptOutcome
    ) -> Task<Void, Never>? {
        guard state.note(inputs) else { return nil }
        let id = UUID()
        requestID = id
        let flight = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await run(id: id, refresh: refresh, send: send)
        }
        task = flight
        return flight
    }

    func cancel() {
        requestID = nil
        task?.cancel()
        task = nil
        state.completeAttempt(.cancelled)
    }

    private func run(
        id: UUID,
        refresh: () -> RecoveryAutoFinish.Inputs,
        send: () async -> RecoveryAutoFinish.AttemptOutcome
    ) async {
        defer {
            if requestID == id {
                requestID = nil
                task = nil
            }
        }
        guard requestID == id, !Task.isCancelled, state.shouldRetry(current: refresh()) else { return }
        while requestID == id, !Task.isCancelled {
            let outcome = await send()
            guard requestID == id, !Task.isCancelled else { return }
            let current = (outcome == .rejected || outcome == .transportFailed) ? refresh() : nil
            guard state.completeAttempt(outcome, current: current) else { return }
            do {
                try await sleepBeforeRetry()
            } catch {
                if requestID == id { state.completeAttempt(.cancelled) }
                return
            }
            guard requestID == id, !Task.isCancelled, state.shouldRetry(current: refresh()) else { return }
        }
    }
}
