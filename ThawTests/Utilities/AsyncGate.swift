//
//  AsyncGate.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

/// Holds async work at wait() until the test opens it, now or when the work arrives.
@MainActor
final class AsyncGate {
    /// Whether anything has reached wait().
    private(set) var entered = false
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// Whether anything is held now.
    var isWaiting: Bool { !waiters.isEmpty }

    func wait() async {
        entered = true
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Returns once something has reached wait(), or after two seconds.
    func waitUntilEntered() async {
        for _ in 0 ..< 400 where !entered { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}
