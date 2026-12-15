//
//  ApplicationTermination.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit

/// Requests app termination after event-tracking and presentation run loops
/// unwind so applicationShouldTerminate can complete its asynchronous cleanup.
@MainActor
enum ApplicationTermination {
    typealias Scheduler = (@escaping @MainActor () -> Void) -> Void

    static func request() {
        request(
            schedule: scheduleOnDefaultRunLoop,
            terminate: terminateApplication
        )
    }

    static func request(
        schedule: Scheduler,
        terminate: @escaping @MainActor () -> Void
    ) {
        // An approval dialog that is up would hold the quit: its modal run loop never reaches the default mode the
        // termination is scheduled in. It is closed as a decline first (#128).
        SettingsURIApprovalAlert.cancelForQuit()
        schedule(terminate)
    }

    static func scheduleOnDefaultRunLoop(
        _ action: @escaping @MainActor () -> Void
    ) {
        RunLoop.main.perform(inModes: [.default]) {
            MainActor.assumeIsolated {
                action()
            }
        }
    }

    private static func terminateApplication() {
        NSApp.terminate(nil)
    }
}
