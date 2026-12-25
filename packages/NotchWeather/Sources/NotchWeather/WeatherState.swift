//
//  WeatherState.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI

/// What Weather reaches outside itself, so tests can stand in for each.
@MainActor
struct WeatherServices {
    var source: any WeatherDataSource
    var location: @MainActor () -> any WeatherLocationSource
    var permissionStatus: @MainActor (NotchPermission) -> NotchPermissionStatus
    var requestPermission: @MainActor (NotchPermission) async -> Bool
    var publish: @MainActor (Activity) -> Void
    var end: @MainActor (String) -> Void
    var activityID: @MainActor (String) -> ActivityID
    var clock: @MainActor () -> Date
    /// The clock `fireAfter` sleeps on, which nobody can set. Waits and spacings are measured on it.
    var instant: @MainActor () -> ContinuousClock.Instant = { .now }
    /// Calls the handler with whether the Mac has a network each time that changes, until the closure it returns is called. It
    /// sends nothing.
    var observeNetworkRoute: @MainActor (@escaping @MainActor (Bool) -> Void) -> () -> Void
    /// Runs the action once after the delay and returns a closure that cancels it. There is only ever one set at a time.
    var fireAfter: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void = WeatherServices.realFireAfter
    /// Waits that long (a city search held for its spacing). Cancelling the task that waits ends it with `CancellationError`.
    var wait: @MainActor (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds(max($0, 0))) }
    var log: @MainActor (NotchLogLevel, String) -> Void

    /// One sleeping task, so the module has a single timer and nothing wakes it in between.
    static let realFireAfter: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void = { delay, action in
        let task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(max(delay, 0)))
            guard !Task.isCancelled else { return }
            action()
        }
        return { task.cancel() }
    }
}

/// The keys of the activities the module publishes.
public enum WeatherActivity {
    /// The conditions, in the trailing ear.
    public static let conditions = "conditions"
    /// A forecast-based alert, as a banner.
    public static let alert = "alert"
    /// The Debug demo activity (`-RebrabNotchDemoActivity weather`).
    public static let demo = "demo"
}

public enum WeatherStatus: Equatable, Sendable {
    /// No home or away place has been chosen.
    case needsPlace
    /// Rebrab's network switch for Weather is off, so nothing is requested.
    case networkOff
    /// The place is "My location" and Location isn't allowed now (the person turned it off in System Settings), so nothing is
    /// requested for it.
    case locationOff
    case loading
    case ready
    /// The last request failed. The last report, if any, is still shown as it was.
    case failed(WeatherFailure)
}

public enum WeatherSearchState: Equatable, Sendable {
    case idle
    case searching
    case results
    case noMatches
    case failed(WeatherFailure)
}

public enum WeatherLocationNote: Equatable, Sendable {
    case denied
    case unavailable
}
