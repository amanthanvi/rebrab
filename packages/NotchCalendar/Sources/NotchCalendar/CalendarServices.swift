//
//  CalendarServices.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI

/// What the Calendar controller reaches outside itself, so tests can stand in for each.
@MainActor
public struct CalendarServices {
    public var source: any CalendarEventSource
    public var permissionStatus: @MainActor (NotchPermission) -> NotchPermissionStatus
    public var requestPermission: @MainActor (NotchPermission) async -> Bool
    public var publish: @MainActor (Activity) -> Void
    public var end: @MainActor (String) -> Void
    public var activityID: @MainActor (String) -> ActivityID
    public var clock: @MainActor () -> Date
    /// Runs the action once at the date, and returns a closure that cancels it. There is only ever one set at a time.
    public var fireAt: @MainActor (Date, @escaping @MainActor () -> Void) -> () -> Void = CalendarServices.realFireAt
    /// Opens a Join link. Only ever given a link that passed `CalendarJoinURL`.
    public var openLink: @MainActor (URL) -> Void
    /// Opens Calendar's page in System Settings.
    public var openSystemSettings: @MainActor () -> Void
    /// Whether the module has started once before, kept in the module's own defaults. Its first start stands in for the person
    /// switching it on (a start at launch can't otherwise be told from a switch-on): only that first start asks by itself.
    /// After it, a start that finds the status undecided waits for the person to press Ask, so nothing prompts at launch.
    public var hasAskedForAccess: @MainActor () -> Bool = { false }
    public var recordAskedForAccess: @MainActor () -> Void = { /* Tests keep nothing. */ }
    public var log: @MainActor (NotchLogLevel, String) -> Void

    /// One sleeping task, so the module has a single timer and nothing wakes it in between.
    public static let realFireAt: @MainActor (Date, @escaping @MainActor () -> Void) -> () -> Void = { date, action in
        let task = Task { @MainActor in
            let delay = max(date.timeIntervalSinceNow, 0)
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            action()
        }
        return { task.cancel() }
    }
}

/// The keys of the activities the module publishes.
public enum CalendarActivity {
    /// The meeting in progress, in the trailing ear.
    public static let meeting = "meeting"
    /// The warning before an event, as a banner for a few seconds.
    public static let warning = "warning"
    /// The countdown to the warned event, in the trailing ear until it starts.
    public static let countdown = "countdown"
    /// The Debug demo activity (`-RebrabNotchDemoActivity calendar`).
    public static let demo = "demo"
}
