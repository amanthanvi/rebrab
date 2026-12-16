//
//  NowPlayingController.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import ImageIO
import NotchCoreUI
import Observation

/// What Now Playing knows and can do while the module runs (ADR 0016 §3, §4).
///
/// - **The adapter route** reads the MediaRemote stream for any player and sends commands
///   through one-shot adapter runs.
/// - **The scripted route** takes over when the adapter is missing, has given up, or its
///   route closed without exiting. It reads Music and Spotify from their own notifications
///   and sends commands as Apple events, asking for Automation the first time.
/// - **The route is closed** when a player announces it is playing while the stream stays
///   empty for `closedRouteDelay`: a 27.x update could stop MediaRemote answering without
///   ending the adapter. The adapter is stopped and the scripted route takes over.
@MainActor
@Observable
public final class NowPlayingController {
    public enum Route: Equatable, Sendable {
        case adapter
        case scripted
    }

    /// Why the adapter route isn't in use.
    public enum MissingReason: Equatable, Sendable {
        /// This build has no adapter, or its code check can't pass.
        case noAdapter
        /// The adapter failed five times in a row.
        case adapterGaveUp
        /// A player played while the stream stayed empty.
        case routeClosed
    }

    /// What the tray shows.
    public enum Phase: Equatable, Sendable {
        case nothingPlaying
        case playing
        case paused
        /// Nothing can read what plays: the adapter route is out and no scripted player runs.
        case playerMissing
    }

    /// How long a player may announce playback while the stream stays empty.
    public static let closedRouteDelay: Duration = .seconds(5)
    /// How long the track banner shows.
    public static let bannerDuration: TimeInterval = 4

    /// What plays, updated by every stream line. Only the open tray reads all of it.
    public internal(set) var track: NowPlayingTrack?
    /// Only the host can supply a missing cover. Player artwork always takes precedence.
    public var artworkImage: NSImage? { playerArtwork ?? lookupArtwork }
    var playerArtwork: NSImage?
    var lookupArtwork: NSImage?
    @ObservationIgnored public var artworkInputsChanged: (@MainActor () -> Void)?
    /// Whether the track plays, set only when it changes, so the ear redraws only then.
    public internal(set) var isPlaying = false
    /// The ear's accessibility label, set only when it changes.
    public internal(set) var compactLabel = String(localized: "Now Playing")
    /// The title the Capsule's pill shows, set only when it changes.
    public internal(set) var compactTitle: String?
    public internal(set) var route: Route = .adapter
    public internal(set) var missingReason: MissingReason?
    /// The player the scripted route drives.
    public internal(set) var scriptedPlayer: ScriptedPlayer?
    var scriptedInstance: ScriptedPlayerInstance?
    /// Hide the ear's activity while playback is paused (NS-MEDIA-014).
    public var hidesWhilePaused = true {
        didSet { updateActivities() }
    }

    /// Show a banner when the track changes (NS-MEDIA-015). Off by default: the Island's show
    /// and hide transitions cost about 190 wakeups per banner in development testing, too many
    /// for Now Playing's §8 share while music plays. It may default on again once the Island's
    /// transitions run in Core Animation (plan, S12).
    public static let showsTrackBannerByDefault = false
    public var showsTrackBanner = NowPlayingController.showsTrackBannerByDefault
    /// Tint the player from the artwork (NS-MEDIA-006), and Vivid's deeper colours (NS-MEDIA-016).
    public var tintsFromArtwork = true
    public var usesVividColors = false
    /// The animated visualizer (NS-MEDIA-007), off by default, and whether the ear shows it.
    public var visualizerStyle = NowPlayingVisualizerStyle.off {
        didSet { if oldValue != visualizerStyle { artworkInputsChanged?() } }
    }
    public var earContent = NowPlayingEarContent.artwork {
        didSet { if oldValue != earContent { artworkInputsChanged?() } }
    }

    public var phase: Phase {
        if let track {
            return track.isPlaying ? .playing : .paused
        }
        if route == .scripted, scriptedPlayer == nil {
            return .playerMissing
        }
        return .nothingPlaying
    }

    /// Automation for the scripted player: read when the player changes and after a command,
    /// not while the tray draws.
    public internal(set) var scriptedAutomation: NotchPermissionStatus = .notAsked

    /// A command to the scripted player waits on the Automation answer: the transport is
    /// off meanwhile, and nothing queues behind it.
    public internal(set) var isAskingForAutomation = false

    /// The longest side of the artwork kept, in pixels: enough for the tray's 96 pt at 2x.
    nonisolated static let artworkPixels = 192
    /// The largest artwork decoded, in pixels on a side, read from the image's header first.
    nonisolated static let maxArtworkSide = 8192
    /// How long the ear stays after a pause, so a player whose playing flag dips briefly
    /// doesn't run the Island's hide and show transitions.
    static let pauseGrace: Duration = .milliseconds(1500)

    @ObservationIgnored let services: NowPlayingServices
    @ObservationIgnored var adapter: AdapterSupervisor?
    @ObservationIgnored var decoder = AdapterStreamDecoder()
    @ObservationIgnored var announcements: [ScriptedPlayerInstance: PlayerAnnouncement] = [:]
    @ObservationIgnored var quitSources: [QuitSource] = []
    @ObservationIgnored var cancelClosedRouteCheck: AdapterCancel?
    /// The last track shown, so a banner shows only for a different one, not for the same
    /// track coming back after a gap.
    @ObservationIgnored var lastIdentity: String?
    @ObservationIgnored var compactShownSince: Date?
    @ObservationIgnored var isRunning = false
    @ObservationIgnored let commands: NowPlayingCommandQueue
    @ObservationIgnored var commandSession: UInt64 = 0
    @ObservationIgnored var playbackRevision: UInt64 = 0
    /// The artwork the ear and tray show, by ID, and the decode under way for it.
    @ObservationIgnored var artworkShownID: String?
    @ObservationIgnored var artworkDecode: Task<Void, Never>?
    /// The newest artwork waiting while another decodes; older ones are skipped.
    @ObservationIgnored var artworkWaiting: (id: String, data: Data)?
    @ObservationIgnored var cancelPauseEnd: AdapterCancel?

    @ObservationIgnored let forcedReason: MissingReason?

    /// A controller over `adapter`, or the scripted route alone when it is nil. With
    /// `forcedReason`, the adapter never starts and the scripted route takes over at once, as
    /// a Debug launch option does to test "player missing".
    public init(adapter: AdapterSupervisor?, services: NowPlayingServices, forcedReason: MissingReason? = nil) {
        self.adapter = adapter
        self.services = services
        self.forcedReason = forcedReason
        commands = NowPlayingCommandQueue { [services] in services.log(.warning, $0) }
    }

    // MARK: Lifecycle

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        commands.open()
        services.announcements.start(
            clock: services.clock,
            onAnnouncement: { [weak self] in self?.receive($0) },
            onPlayersChanged: { [weak self] in self?.runningPlayersChanged() },
            onPlayerLaunch: { [weak self] bundle, pid in self?.playerLaunched(bundle: bundle, pid: pid) },
            onPlayerQuit: { [weak self] bundle, pid in self?.playerQuit(bundle: bundle, pid: pid) }
        )
        guard let adapter, forcedReason == nil else {
            enterScriptedRoute(forcedReason ?? .noAdapter)
            return
        }
        route = .adapter
        adapter.onEnvelope = { [weak self] in self?.receive($0) }
        adapter.onStateChange = { [weak self] state in
            switch state {
            case .gaveUp: self?.enterScriptedRoute(.adapterGaveUp)
            case .running: break
            case .idle, .waitingToRetry, .suspended: self?.adapterStreamEnded("ended")
            }
        }
        adapter.onDroppedLine = { [weak self] in self?.adapterStreamEnded("dropped a line") }
        adapter.start()
    }

    public func stop() {
        guard isRunning else { return }
        isRunning = false
        commandSession &+= 1
        services.announcements.stop()
        cancelClosedRouteCheck?()
        cancelClosedRouteCheck = nil
        adapter?.stop()
        commands.close()
        isAskingForAutomation = false
        decoder = AdapterStreamDecoder()
        quitSources.removeAll()
        announcements = [:]
        missingReason = nil
        scriptedPlayer = nil
        scriptedInstance = nil
        scriptedAutomation = .notAsked
        cancelPauseEnd?()
        cancelPauseEnd = nil
        setTrack(nil)
        services.end(NowPlayingActivity.banner)
    }

    // MARK: Inputs

    func receive(_ announcement: PlayerAnnouncement) {
        // A player that has quit can't be playing: a late or forged announcement for it is
        // ignored.
        guard isRunning, let instance = runningInstance(announcement.player) else { return }
        announcements = announcements.filter { $0.key.player != announcement.player }
        announcements[instance] = announcement
        switch route {
        case .adapter:
            // The 5 s count from the latest announcement that says Playing, and stop once no
            // running player plays.
            if announcement.isPlaying {
                cancelClosedRouteCheck?()
                cancelClosedRouteCheck = nil
                armClosedRouteCheckIfNeeded()
            } else if !aRunningPlayerPlays {
                cancelClosedRouteCheck?()
                cancelClosedRouteCheck = nil
            }
        case .scripted:
            if announcement.isPlaying || scriptedPlayer == nil || scriptedPlayer == announcement.player {
                if scriptedPlayer != announcement.player || scriptedInstance != instance {
                    scriptedPlayer = announcement.player
                    scriptedInstance = instance
                    commands.dropWaiting()
                    updateAutomationNeed()
                }
                setTrack(announcement.track)
            }
        }
    }

    /// The stream's state is unknown once its child ends or a line is lost: forget it. A
    /// restarted stream starts with a full line; after a lost line, the next track change
    /// brings the track back. (Restarting after a lost line could loop when the full line
    /// itself is over the limit.)
    func adapterStreamEnded(_ why: String) {
        guard isRunning, route == .adapter else { return }
        decoder = AdapterStreamDecoder()
        cancelClosedRouteCheck?()
        cancelClosedRouteCheck = nil
        if track != nil {
            services.log(.info, "the adapter's stream \(why); the track is cleared until it says again")
            setTrack(nil)
        }
    }

    /// Whether a running scripted player last said it plays.
    private var aRunningPlayerPlays: Bool {
        announcements.contains { instance, announcement in
            announcement.isPlaying && runningInstance(instance.player) == instance
        }
    }

    private func runningInstance(_ player: ScriptedPlayer) -> ScriptedPlayerInstance? {
        guard services.runningPlayers().contains(player) else { return nil }
        return services.scripted?.runningInstance(of: player)
    }

    /// Whether the adapter runs and its last full line said nothing plays. A gap (before the
    /// first line, after a lost line, or while the adapter restarts) isn't the adapter's
    /// answer, so it never counts as a closed route.
    private var streamSaysNothingPlays: Bool {
        guard case .running = adapter?.state else { return false }
        return decoder.saysNothingPlays
    }

    /// A player says it plays while the stream says nothing does: wait, then call the route
    /// closed.
    func armClosedRouteCheckIfNeeded() {
        guard route == .adapter, cancelClosedRouteCheck == nil, streamSaysNothingPlays, aRunningPlayerPlays else { return }
        cancelClosedRouteCheck = services.schedule(Self.closedRouteDelay) { [weak self] in
            guard let self else { return }
            cancelClosedRouteCheck = nil
            guard isRunning, route == .adapter, streamSaysNothingPlays, aRunningPlayerPlays else { return }
            services.log(.warning, "a player is playing but the adapter reports nothing; using the scripted route")
            enterScriptedRoute(.routeClosed)
        }
    }

    func enterScriptedRoute(_ reason: MissingReason) {
        guard isRunning else { return }
        cancelClosedRouteCheck?()
        cancelClosedRouteCheck = nil
        if reason == .routeClosed {
            adapter?.stop()
        }
        route = .scripted
        missingReason = reason
        // Presses meant for the adapter don't carry over to another player.
        commands.dropWaiting()
        services.log(.notice, "Now Playing uses the scripted route (\(reason))")
        chooseScriptedPlayer()
    }

    /// Music or Spotify started or quit. A quit player's last word is dropped; on the
    /// scripted route, a player is chosen again when the one in use quit or none was.
    func runningPlayersChanged() {
        guard isRunning else { return }
        announcements = announcements.filter { runningInstance($0.key.player) == $0.key }
        if route == .adapter, !aRunningPlayerPlays {
            cancelClosedRouteCheck?()
            cancelClosedRouteCheck = nil
        }
        guard route == .scripted else { return }
        if let scriptedInstance, runningInstance(scriptedInstance.player) == scriptedInstance {
            return
        }
        chooseScriptedPlayer()
    }

    /// The scripted route drives the running player that last said it plays, Music before
    /// Spotify, else the first one running. Its track is what it last announced, else unknown
    /// until it announces: nothing is read from a player as it launches.
    private func chooseScriptedPlayer() {
        let instances = ScriptedPlayer.allCases.compactMap { runningInstance($0) }
        let instance = instances.first { announcements[$0]?.isPlaying == true } ?? instances.first
        let chosen = instance?.player
        if chosen != scriptedPlayer || instance != scriptedInstance {
            scriptedPlayer = chosen
            scriptedInstance = instance
            // Presses meant for one player don't carry over to another.
            commands.dropWaiting()
        }
        updateAutomationNeed()
        setTrack(instance.flatMap { announcements[$0]?.track })
    }

    func updateAutomationNeed() {
        guard route == .scripted, let scriptedPlayer else {
            scriptedAutomation = .notAsked
            return
        }
        scriptedAutomation = services.permissionStatus(.automation(bundleIdentifier: scriptedPlayer.bundleIdentifier))
    }
}

/// A decoded thumbnail crossing from the decode back to the main actor. CGImage is immutable.
struct SendableImage: @unchecked Sendable {
    let image: CGImage
}
