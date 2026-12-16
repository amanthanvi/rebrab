//
//  RebrabSectionController+ApplyTicket.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

/// The applies the controller was asked for, counted, so a caller can wait for the pass that covers its own request without asking
/// for another and without waiting on one a later request starts (#520).
struct ApplyTickets {
    /// How many applies were requested, and how many of those a pass has covered and run (passes run in order).
    private(set) var requested = 0
    private(set) var applied = 0
    private(set) var stopGeneration: UInt64 = 0
    private var waiters: [Int: (ticket: Int, continuation: CheckedContinuation<Bool, Never>)] = [:]
    private var nextID = 0

    /// How many callers are waiting for a ticket.
    var waiterCount: Int { waiters.count }

    mutating func request(stopGeneration: UInt64) {
        requested += 1
        self.stopGeneration = stopGeneration
    }

    /// A pass that was built with every request up to covered in view has run (it applied, failed or found hiding unavailable;
    /// a superseded pass hasn't run and finishes nothing). A request made after the pass was built stays pending for the next.
    mutating func finish(through covered: Int) {
        applied = max(applied, covered)
        let done = waiters.filter { $0.value.ticket <= applied }
        done.forEach { waiters[$0.key] = nil }
        done.values.forEach { $0.continuation.resume(returning: true) }
    }

    mutating func reserveID() -> Int {
        nextID += 1
        return nextID
    }

    mutating func add(_ id: Int, ticket: Int, _ continuation: CheckedContinuation<Bool, Never>) {
        waiters[id] = (ticket, continuation)
    }

    /// Gives up id's wait, unless it has finished.
    mutating func expire(_ id: Int) {
        waiters.removeValue(forKey: id)?.continuation.resume(returning: false)
    }
}

extension RebrabSectionController {
    /// The ticket for the applies requested so far: what a commit that has just scheduled one waits for.
    func applyTicket() -> Int { applyTickets.requested }

    /// Waits until the applies up to ticket have run, for at most limit, and asks for no more. False when the wait ran out or was
    /// cancelled, with its waiter taken off the controller.
    func waitForApply(through ticket: Int, within limit: Duration) async -> Bool {
        guard !Task.isCancelled else { return false }
        guard applyTickets.applied < ticket else { return true }
        let id = applyTickets.reserveID()
        let timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: limit)
            self?.applyTickets.expire(id)
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                applyTickets.add(id, ticket: ticket, continuation)
                if Task.isCancelled { applyTickets.expire(id) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.applyTickets.expire(id) }
        }
    }
}
