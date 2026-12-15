//
//  NowPlayingServices.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI

/// What the Now Playing controller reaches outside itself, so tests can stand in for each.
@MainActor
public struct NowPlayingServices {
    /// Runs one adapter function, such as `["send", "2"]`; nil without an adapter.
    public var runAdapter: (@MainActor ([String]) async -> AdapterExit?)?
    /// Apple events to Music and Spotify (`NowPlayingAppleEvents`); nil where they aren't used.
    public var scripted: (any ScriptedPlayerControl)?
    public var announcements: any PlayerAnnouncing
    public var runningPlayers: @MainActor () -> Set<ScriptedPlayer>
    public var permissionStatus: @MainActor (NotchPermission) -> NotchPermissionStatus
    public var requestPermission: @MainActor (NotchPermission) async -> Bool
    public var publish: @MainActor (Activity) -> Void
    public var end: @MainActor (String) -> Void
    public var activityID: @MainActor (String) -> ActivityID
    public var clock: @MainActor () -> Date
    var monotonicNow: @MainActor () -> ContinuousClock.Instant = { .now }
    public var schedule: AdapterSchedule
    public var log: @MainActor (NotchLogLevel, String) -> Void

    public init(
        runAdapter: (@MainActor ([String]) async -> AdapterExit?)?,
        scripted: (any ScriptedPlayerControl)?,
        announcements: any PlayerAnnouncing = PlayerAnnouncements(),
        runningPlayers: @escaping @MainActor () -> Set<ScriptedPlayer> = PlayerAnnouncements.runningPlayers,
        permissionStatus: @escaping @MainActor (NotchPermission) -> NotchPermissionStatus,
        requestPermission: @escaping @MainActor (NotchPermission) async -> Bool,
        publish: @escaping @MainActor (Activity) -> Void,
        end: @escaping @MainActor (String) -> Void,
        activityID: @escaping @MainActor (String) -> ActivityID,
        clock: @escaping @MainActor () -> Date,
        schedule: @escaping AdapterSchedule = AdapterSupervisor.afterDelay,
        log: @escaping @MainActor (NotchLogLevel, String) -> Void
    ) {
        self.runAdapter = runAdapter
        self.scripted = scripted
        self.announcements = announcements
        self.runningPlayers = runningPlayers
        self.permissionStatus = permissionStatus
        self.requestPermission = requestPermission
        self.publish = publish
        self.end = end
        self.activityID = activityID
        self.clock = clock
        self.schedule = schedule
        self.log = log
    }

    /// The services a module context provides, plus the adapter's runner and the scripted
    /// players' control.
    public static func from(
        _ context: NotchModuleContext,
        runner: AdapterCommandRunner?,
        scripted: (any ScriptedPlayerControl)?
    ) -> NowPlayingServices {
        var runAdapter: (@MainActor ([String]) async -> AdapterExit?)?
        if let runner {
            runAdapter = { arguments in await runner.run(arguments) }
        }
        return NowPlayingServices(
            runAdapter: runAdapter,
            scripted: scripted,
            permissionStatus: { context.permissionStatus($0) },
            requestPermission: { await context.requestPermission($0) },
            publish: { context.publish($0) },
            end: { context.end(key: $0) },
            activityID: { context.activityID($0) },
            clock: { context.now },
            log: { context.log($0, $1) }
        )
    }
}
