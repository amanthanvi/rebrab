//
//  WeatherController+NetworkReturn.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The one read that the Mac getting a network back makes ahead of a failed read's retry.
///
/// That retry keeps its time in case the early read fails too, so no read comes later than it would have, and a route that keeps
/// coming and going to a server that doesn't answer adds one request until a report arrives or the Mac wakes. Times are the
/// continuous clock's, the one the timer sleeps on, so macOS correcting the date moves neither read.
struct WeatherEarlyRead {
    /// How long a network that just came back gets to settle, since there is only one early read.
    static let settle: TimeInterval = 5

    private var stopListening: (() -> Void)?
    /// Whether the early read's request went out.
    private var isUsed = false
    /// The retry the early read goes ahead of, until a read fails, or the network goes, and the timer goes back to it.
    private var heldRetry: ContinuousClock.Instant?

    /// Begins to listen, unless it already does.
    @MainActor
    mutating func listen(_ observe: (@escaping @MainActor (Bool) -> Void) -> () -> Void, onChange: @escaping @MainActor (Bool) -> Void) {
        if stopListening == nil { stopListening = observe(onChange) }
    }

    /// Stops listening. A report that arrived also gives the next failure an early read of its own.
    mutating func end(startingOver: Bool = false) {
        stopListening?()
        stopListening = nil
        heldRetry = nil
        if startingOver { isUsed = false }
    }

    mutating func startOver() {
        isUsed = false
        heldRetry = nil
    }

    /// A request goes out. One made while a retry is held is the early read, whoever asked for it.
    mutating func requestWent() {
        if heldRetry != nil { isUsed = true }
    }

    /// How long the early read waits, or nil when none is made: it was used, or the retry comes less than a minute after it and
    /// is left to do it.
    mutating func wait(aheadOf retry: ContinuousClock.Instant, now: ContinuousClock.Instant, spacingLeft: TimeInterval) -> TimeInterval? {
        let wait = max(Self.settle, spacingLeft)
        guard !isUsed, now.duration(to: retry) / .seconds(1) - wait >= WeatherController.manualRefreshSpacing else { return nil }
        heldRetry = retry
        return wait
    }

    /// How long until the retry an early read went ahead of, or nil when there is none to go back to.
    mutating func waitForHeldRetry(now: ContinuousClock.Instant, spacingLeft: TimeInterval) -> TimeInterval? {
        guard let retry = heldRetry else { return nil }
        heldRetry = nil
        let wait = now.duration(to: retry) / .seconds(1)
        // A Mac that slept through the retry's time has none left to keep.
        return wait > 0 ? max(wait, spacingLeft) : nil
    }
}

extension WeatherController {
    /// How long until the next request may go: a minute after the last one, failed ones included.
    var spacingLeft: TimeInterval {
        guard let last = lastRequestAt else { return 0 }
        return Self.manualRefreshSpacing - last.duration(to: services.instant()) / .seconds(1)
    }

    func listenForNetworkReturn() {
        earlyRead.listen(services.observeNetworkRoute) { [weak self] in self?.networkChanged(hasNetwork: $0) }
    }

    /// Nothing may be read now: the ear goes, and the network's return is no longer of interest.
    func endConditionsAndListening() {
        endConditions()
        earlyRead.end()
    }

    private func networkChanged(hasNetwork: Bool) {
        // With no timer set a read is loading.
        guard let due = timerDue else { return }
        if hasNetwork {
            guard let wait = earlyRead.wait(aheadOf: due, now: services.instant(), spacingLeft: spacingLeft) else { return }
            services.log(.info, "the network is back: reading in \(Int(wait.rounded(.up))) s")
            arm(wait, isEarly: true)
        } else if timerIsEarly {
            // The early read would be spent on no network. The timer goes back to the retry, and the next return starts again.
            armHeldRetry()
        }
    }

    /// Sets the timer back to the retry an early read went ahead of. False when there is none.
    @discardableResult
    func armHeldRetry() -> Bool {
        guard let wait = earlyRead.waitForHeldRetry(now: services.instant(), spacingLeft: spacingLeft) else { return false }
        arm(wait)
        return true
    }
}
