//
//  ScriptedPlayers.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation

/// A player Now Playing can drive directly when the adapter is unavailable (ADR 0016 §3):
/// its state comes from the player's own distributed notification, which needs no
/// permission, and commands go to it as Apple events from its scripting dictionary, sent
/// only once Automation is granted.
public enum ScriptedPlayer: String, CaseIterable, Sendable {
    case music
    case spotify

    public var bundleIdentifier: String {
        switch self {
        case .music: "com.apple.Music"
        case .spotify: "com.spotify.client"
        }
    }

    public var displayName: String {
        switch self {
        case .music: "Music"
        case .spotify: "Spotify"
        }
    }

    /// The distributed notification the player posts when its track or state changes.
    var notificationName: Notification.Name {
        switch self {
        case .music: Notification.Name("com.apple.Music.playerInfo")
        case .spotify: Notification.Name("com.spotify.client.PlaybackStateChanged")
        }
    }

    public init?(bundleIdentifier: String) {
        guard let player = Self.allCases.first(where: { $0.bundleIdentifier == bundleIdentifier }) else { return nil }
        self = player
    }
}

/// A transport command for a scripted player.
public enum ScriptedCommand: Equatable, Sendable {
    case play
    case pause
    case nextTrack
    case previousTrack
    /// Sets the player's position, in seconds from the track's start.
    case seek(TimeInterval)
}

/// How a command to a scripted player went.
public enum ScriptedSendResult: Equatable, Sendable {
    case sent
    /// The player isn't running, so nothing was sent.
    case notRunning
    /// The send or the player's reply failed, with its OSStatus, such as -1712 for a timeout
    /// or -1743 when Automation isn't allowed.
    case failed(OSStatus)
}

/// An instance displayed by the scripted controls. The launch date also distinguishes PID reuse.
public struct ScriptedPlayerInstance: Hashable, Sendable {
    public let player: ScriptedPlayer
    public let pid: pid_t
    public let launchedAt: Date?

    public init(player: ScriptedPlayer, pid: pid_t, launchedAt: Date? = nil) {
        self.player = player
        self.pid = pid
        self.launchedAt = launchedAt
    }
}

/// Sends commands to Music and Spotify as Apple events (`NowPlayingAppleEvents`). The
/// controller asks for Automation before the first send, so a send never prompts.
@MainActor
public protocol ScriptedPlayerControl: AnyObject {
    func runningInstance(of player: ScriptedPlayer) -> ScriptedPlayerInstance?
    /// Sends to the same instance the press addressed, off the main thread.
    func send(_ command: ScriptedCommand, to instance: ScriptedPlayerInstance) async -> ScriptedSendResult
}

/// What a player's distributed notification said: its track and whether it plays.
public struct PlayerAnnouncement: Equatable, Sendable {
    public var player: ScriptedPlayer
    public var track: NowPlayingTrack?
    public var isPlaying: Bool

    public init(player: ScriptedPlayer, track: NowPlayingTrack?, isPlaying: Bool) {
        self.player = player
        self.track = track
        self.isPlaying = isPlaying
    }

    /// The only fields kept from a notification: `Name`, `Artist`, `Album`, `Player State`,
    /// the length as Music's `Total Time` or Spotify's `Duration` (milliseconds), and
    /// Spotify's `Playback Position` (seconds).
    public struct Fields: Equatable, Sendable {
        public var name: String?
        public var artist: String?
        public var album: String?
        public var state: String?
        public var lengthMillis: Double?
        public var position: Double?

        public init(name: String? = nil, artist: String? = nil, album: String? = nil, state: String? = nil, lengthMillis: Double? = nil, position: Double? = nil) {
            self.name = name
            self.artist = artist
            self.album = album
            self.state = state
            self.lengthMillis = lengthMillis
            self.position = position
        }

        public init(userInfo: [AnyHashable: Any]) {
            self.init(
                name: userInfo["Name"] as? String,
                artist: userInfo["Artist"] as? String,
                album: userInfo["Album"] as? String,
                state: userInfo["Player State"] as? String,
                lengthMillis: ((userInfo["Total Time"] as? NSNumber) ?? (userInfo["Duration"] as? NSNumber))?.doubleValue,
                position: (userInfo["Playback Position"] as? NSNumber)?.doubleValue
            )
        }
    }

    public init(player: ScriptedPlayer, fields: Fields, at now: Date) {
        let state = fields.state?.lowercased()
        let isPlaying = state == "playing"
        self.player = player
        self.isPlaying = isPlaying
        guard state != "stopped", let title = fields.name, !title.isEmpty else {
            track = nil
            return
        }
        // Any local process can post these notifications, so times are taken only when sane.
        let position = NowPlayingTrack.sane(fields.position)
        track = NowPlayingTrack(
            bundleIdentifier: player.bundleIdentifier,
            title: title,
            artist: fields.artist.flatMap { $0.isEmpty ? nil : $0 },
            album: fields.album.flatMap { $0.isEmpty ? nil : $0 },
            duration: NowPlayingTrack.sane(fields.lengthMillis.map { $0 / 1000 }),
            elapsed: position,
            timestamp: position == nil ? nil : now,
            isPlaying: isPlaying
        )
    }
}

/// Delivers Music and Spotify announcements and workspace application lifecycle events.
@MainActor
public protocol PlayerAnnouncing: AnyObject {
    func start(
        clock: @escaping @MainActor () -> Date,
        onAnnouncement: @escaping @MainActor (PlayerAnnouncement) -> Void,
        onPlayersChanged: @escaping @MainActor () -> Void,
        onPlayerLaunch: @escaping @MainActor (String, pid_t) -> Void,
        onPlayerQuit: @escaping @MainActor (String, pid_t) -> Void
    )
    func stop()
}

/// Listens for the players' distributed notifications, and for Music and Spotify starting
/// and quitting, while Now Playing runs. Cheap: each arrives only when something changes.
@MainActor
public final class PlayerAnnouncements: PlayerAnnouncing {
    private var observers: [any NSObjectProtocol] = []
    private var workspaceObservers: [any NSObjectProtocol] = []

    public init() {}

    public func start(
        clock: @escaping @MainActor () -> Date,
        onAnnouncement: @escaping @MainActor (PlayerAnnouncement) -> Void,
        onPlayersChanged: @escaping @MainActor () -> Void,
        onPlayerLaunch: @escaping @MainActor (String, pid_t) -> Void,
        onPlayerQuit: @escaping @MainActor (String, pid_t) -> Void
    ) {
        stop()
        let center = DistributedNotificationCenter.default()
        for player in ScriptedPlayer.allCases {
            observers.append(center.addObserver(forName: player.notificationName, object: nil, queue: .main) { note in
                let fields = PlayerAnnouncement.Fields(userInfo: note.userInfo ?? [:])
                MainActor.assumeIsolated {
                    onAnnouncement(PlayerAnnouncement(player: player, fields: fields, at: clock()))
                }
            })
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      let bundle = app.bundleIdentifier else { return }
                MainActor.assumeIsolated {
                    if name == NSWorkspace.didTerminateApplicationNotification {
                        onPlayerQuit(bundle, app.processIdentifier)
                    } else {
                        onPlayerLaunch(bundle, app.processIdentifier)
                    }
                    if ScriptedPlayer(bundleIdentifier: bundle) != nil { onPlayersChanged() }
                }
            })
        }
    }

    public func stop() {
        let center = DistributedNotificationCenter.default()
        for observer in observers {
            center.removeObserver(observer)
        }
        observers = []
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        workspaceObservers = []
    }

    /// The scripted players running now, read from the workspace without asking anything.
    public static func runningPlayers() -> Set<ScriptedPlayer> {
        Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier.flatMap(ScriptedPlayer.init(bundleIdentifier:)) })
    }
}
