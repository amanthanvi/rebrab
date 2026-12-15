//
//  NowPlayingCommandQueue.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Runs Now Playing's commands one at a time, in the order pressed, on the main actor.
///
/// - At most `limit` commands wait behind the one running; a press beyond that is dropped,
///   so presses made while a player is slow don't all land later.
/// - A seek replaces a seek still waiting: only the latest position matters.
/// - A caller that is cancelled takes its command out while it waits. A command already
///   running isn't cancelled with its caller: a seek released as the tray closes still
///   lands. Only `close()` cancels it.
/// - `dropWaiting()` drops every waiting command, as when an Automation ask starts or the
///   route changes; `close()` does that and cancels the running one.
@MainActor
final class NowPlayingCommandQueue {
    enum Kind: Equatable {
        case command
        case seek
    }

    /// How many commands may wait behind the running one.
    static let limit = 4

    private struct Entry {
        let id: Int
        let kind: Kind
        let work: @MainActor () async -> Void
        let waiter: CheckedContinuation<Void, Never>
    }

    private var waiting: [Entry] = []
    private var running: (id: Int, task: Task<Void, Never>)?
    private var nextID = 0
    private var isClosed = false
    private let log: @MainActor (String) -> Void

    init(log: @escaping @MainActor (String) -> Void) {
        self.log = log
    }

    /// How many commands wait behind the running one.
    var waitingCount: Int {
        waiting.count
    }

    var isRunningCommand: Bool {
        running != nil
    }

    /// Runs `work` once the commands before it end. Returns when it has run, or when it was
    /// dropped, replaced or the queue closed. A caller cancelled while its command waits
    /// returns at once; one cancelled while its command runs waits for it to end.
    func run(_ kind: Kind, _ work: @escaping @MainActor () async -> Void) async {
        guard !isClosed, !Task.isCancelled else { return }
        nextID += 1
        let id = nextID
        await withTaskCancellationHandler {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                enqueue(Entry(id: id, kind: kind, work: work, waiter: waiter))
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(id) }
        }
    }

    /// Opens the queue again after `close()`.
    func open() {
        isClosed = false
    }

    /// Cancels the running command and drops every waiting one without running it.
    func close() {
        isClosed = true
        running?.task.cancel()
        dropWaiting()
    }

    /// Drops every waiting command without running it; the running one goes on.
    func dropWaiting() {
        let dropped = waiting
        waiting = []
        for entry in dropped {
            entry.waiter.resume()
        }
    }

    private func enqueue(_ entry: Entry) {
        // Cancelled, or closed, between the call and here: nothing to run.
        if isClosed || Task.isCancelled {
            entry.waiter.resume()
            return
        }
        if entry.kind == .seek, let index = waiting.firstIndex(where: { $0.kind == .seek }) {
            let replaced = waiting[index]
            waiting[index] = entry
            replaced.waiter.resume()
        } else if waiting.count >= Self.limit {
            log("a command was dropped: \(Self.limit) were already waiting")
            entry.waiter.resume()
            return
        } else {
            waiting.append(entry)
        }
        startNext()
    }

    /// A cancelled caller's command leaves the queue if it still waits. A running one goes on.
    private func cancel(_ id: Int) {
        if let index = waiting.firstIndex(where: { $0.id == id }) {
            waiting.remove(at: index).waiter.resume()
        }
    }

    private func startNext() {
        guard running == nil, !isClosed, !waiting.isEmpty else { return }
        let entry = waiting.removeFirst()
        let task = Task { @MainActor [weak self] in
            // Closed before it began: the command never runs, but its caller still returns.
            if !Task.isCancelled {
                await entry.work()
            }
            entry.waiter.resume()
            self?.finished(entry.id)
        }
        running = (entry.id, task)
    }

    private func finished(_ id: Int) {
        if running?.id == id {
            running = nil
        }
        startNext()
    }
}
