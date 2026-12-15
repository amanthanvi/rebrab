//
//  SystemSessionEnd.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// The system events after which nothing Rebrab put up for the person at the Mac should stay up: the Mac going to sleep,
/// the displays sleeping, a switch to another user, and the screen locking. The reveal lock relocks on them (RevealGate,
/// MB-SEC-056) and Item Hints closes, from this one list, so the two can't drift apart.
@MainActor
enum SystemSessionEnd {
    /// The ones NSWorkspace posts, with what each says happened, for the log.
    nonisolated static let workspaceEvents: [(name: Notification.Name, why: String)] = [
        (NSWorkspace.willSleepNotification, "the Mac is going to sleep"),
        (NSWorkspace.screensDidSleepNotification, "the displays slept"),
        (NSWorkspace.sessionDidResignActiveNotification, "the session switched"),
    ]

    nonisolated static var workspaceNotifications: [Notification.Name] {
        workspaceEvents.map(\.name)
    }

    /// The one the system posts to every process as the screen locks.
    nonisolated static let screenLocked = Notification.Name("com.apple.screenIsLocked")

    /// One observer and the center it was added to, so it can be removed there.
    struct Observation {
        fileprivate let center: NotificationCenter
        fileprivate let token: NSObjectProtocol

        func cancel() {
            center.removeObserver(token)
        }
    }

    /// Calls handler on the main actor with what happened, for each of the events, until the observations are cancelled.
    /// Tests pass their own centers, so their posts reach no other observer.
    static func observe(
        workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
        distributed: NotificationCenter = DistributedNotificationCenter.default(),
        _ handler: @escaping @MainActor (String) -> Void
    ) -> [Observation] {
        let events = workspaceEvents.map { (workspace, $0.name, $0.why) } + [(distributed, screenLocked, "the screen locked")]
        return events.map { center, name, why in
            Observation(center: center, token: center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { handler(why) }
            })
        }
    }
}
