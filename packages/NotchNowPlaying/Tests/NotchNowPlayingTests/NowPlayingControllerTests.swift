//
//  NowPlayingControllerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import NotchCoreUI
import Synchronization
@testable import NotchNowPlaying
import Testing

private let scrubberFixtureTarget = NowPlayingSeekTarget(
    press: NowPlayingPress(route: .adapter, player: nil, instance: nil, session: 0), revision: 0
)

@MainActor
private extension ScrubberSeeker {
    func valueSet(_ value: Double) {
        valueSet(value, rendered: render(position: 0, duration: 200), pointer: activePointer)
    }

    func editingChanged(_ editing: Bool) {
        editingChanged(editing, rendered: render(position: 0, duration: 200), pointer: activePointer ?? UUID())
    }
}

/// Every service the controller reaches, recorded.
@MainActor
final class ControllerHarness {
    var published: [Activity] = []
    var ended: [String] = []
    var logs: [String] = []
    var adapterRuns: [[String]] = []
    var adapterExit: AdapterExit? = .exited(0)
    var statuses: [NotchPermission: NotchPermissionStatus] = [:]
    var requests: [NotchPermission] = []
    var requestAnswer = true
    var running: Set<ScriptedPlayer> = []
    var now = Date(timeIntervalSince1970: 10000)
    var monotonicNow = ContinuousClock.now
    let schedule = ManualSchedule()
    let scripted = FakeScripted()
    let launcher = FakeLauncher()
    let announcer = FakeAnnouncements()
    var hasRunner = true

    var services: NowPlayingServices {
        // Strong: the harness outlives any controller's late work, such as an artwork decode
        // that ends after its test, and records what that work does.
        var runAdapter: (@MainActor ([String]) async -> AdapterExit?)?
        if hasRunner {
            runAdapter = { arguments in
                self.adapterRuns.append(arguments)
                return self.adapterExit
            }
        }
        var services = NowPlayingServices(
            runAdapter: runAdapter,
            scripted: scripted,
            announcements: announcer,
            runningPlayers: { self.running },
            permissionStatus: { self.statuses[$0] ?? .notAsked },
            requestPermission: { permission in
                self.requests.append(permission)
                return self.requestAnswer
            },
            publish: { self.published.append($0) },
            end: { self.ended.append($0) },
            activityID: { ActivityID(module: "nowPlaying", key: $0) },
            clock: { self.now },
            schedule: schedule.schedule,
            log: { self.logs.append($1) }
        )
        services.monotonicNow = { self.monotonicNow }
        return services
    }

    /// Its clock stands still, so a slow run never passes the startup deadline by itself.
    func supervisor() -> AdapterSupervisor {
        let now = monotonicNow
        return AdapterSupervisor(
            command: AdapterCommand(executable: "/usr/bin/perl", arguments: [], environment: [:]),
            codeCheck: .skipped,
            launcher: launcher,
            schedule: schedule.schedule,
            monotonicNow: { now }
        )
    }

    func controller(adapter: Bool = true, forced: NowPlayingController.MissingReason? = nil) -> NowPlayingController {
        NowPlayingController(adapter: adapter ? supervisor() : nil, services: services, forcedReason: forced)
    }

    func emit(_ payload: [String: Any], diff: Bool = false) async {
        launcher.children.last?.emit(String(decoding: streamLine(diff: diff, payload), as: UTF8.self))
        await settle()
    }

    func compactPublishes() -> Int {
        published.count { $0.id.key == NowPlayingActivity.playing }
    }

    func banners() -> [Activity] {
        published.filter { $0.id.key == NowPlayingActivity.banner }
    }
}

/// Stands in for the players' notifications, so none of this Mac's reach a test.
@MainActor
final class FakeAnnouncements: PlayerAnnouncing {
    var isStarted = false
    var onPlayerLaunch: (@MainActor (String, pid_t) -> Void)?
    var onPlayerQuit: (@MainActor (String, pid_t) -> Void)?

    func start(
        clock _: @escaping @MainActor () -> Date,
        onAnnouncement _: @escaping @MainActor (PlayerAnnouncement) -> Void,
        onPlayersChanged _: @escaping @MainActor () -> Void,
        onPlayerLaunch: @escaping @MainActor (String, pid_t) -> Void,
        onPlayerQuit: @escaping @MainActor (String, pid_t) -> Void
    ) {
        self.onPlayerLaunch = onPlayerLaunch
        self.onPlayerQuit = onPlayerQuit
        isStarted = true
    }

    func stop() {
        isStarted = false
        onPlayerLaunch = nil
        onPlayerQuit = nil
    }
}

/// Lets a service reach the controller built over it.
@MainActor
final class ControllerBox {
    weak var controller: NowPlayingController?
}

@MainActor
final class FakeScripted: ScriptedPlayerControl {
    var sent: [(ScriptedCommand, ScriptedPlayer)] = []
    var sendResult = ScriptedSendResult.sent
    var instances: [ScriptedPlayer: ScriptedPlayerInstance] = [
        .music: .init(player: .music, pid: 100), .spotify: .init(player: .spotify, pid: 200),
    ]
    var sentInstances: [ScriptedPlayerInstance] = []

    func runningInstance(of player: ScriptedPlayer) -> ScriptedPlayerInstance? { instances[player] }

    func send(_ command: ScriptedCommand, to instance: ScriptedPlayerInstance) async -> ScriptedSendResult {
        sentInstances.append(instance)
        sent.append((command, instance.player))
        return sendResult
    }
}

/// Holds an adapter run until opened, or until its task is cancelled.
@MainActor
final class Gate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var isOpen = false
    private(set) var entered = 0

    func wait() async {
        entered += 1
        guard !isOpen else { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiters.append($0) }
        } onCancel: {
            Task { @MainActor in self.open() }
        }
    }

    func entersBeforeTimeout() async -> Bool {
        for _ in 0 ..< 500 where entered == 0 {
            guard (try? await Task.sleep(for: .milliseconds(10))) != nil else { break }
        }
        return entered > 0
    }

    func open() {
        isOpen = true
        let waiting = waiters
        waiters = []
        waiting.forEach { $0.resume() }
    }
}

@MainActor
@Suite("NowPlayingController")
struct NowPlayingControllerTests {
    private func musicPlaying(_ playing: Bool = true, title: String = "Song") -> PlayerAnnouncement {
        PlayerAnnouncement(player: .music, fields: PlayerAnnouncement.Fields(name: title, state: playing ? "Playing" : "Paused"), at: .now)
    }

    @Test func missingCoverBelongsOnlyToItsTrackAndAlwaysYieldsToPlayerArt() {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        defer { controller.stop() }
        var changed = 0
        controller.artworkInputsChanged = { changed += 1 }
        var first = NowPlayingTrack(bundleIdentifier: "org.example.Player", title: "A", artist: "Artist", album: "First", isPlaying: true)
        controller.setTrack(first)
        let old = controller.coverRevision
        let cover = NSImage(size: NSSize(width: 40, height: 40))
        controller.setMissingCover(cover, for: old)
        #expect(controller.artworkImage === cover)
        #expect(controller.artworkShownID == nil)
        first.elapsed = 1
        controller.setTrack(first)
        #expect(changed == 1)
        #expect(controller.artworkImage === cover)
        var second = first
        second.title = "B"
        controller.setTrack(second)
        #expect(controller.artworkImage == nil)
        controller.setMissingCover(cover, for: old)
        #expect(controller.artworkImage == nil)
        controller.setMissingCover(cover, for: controller.coverRevision)
        #expect(controller.artworkImage === cover)
        second.artworkID = "player"
        controller.setTrack(second)
        #expect(controller.artworkImage == nil)
        controller.setMissingCover(cover, for: controller.coverRevision)
        #expect(controller.artworkImage == nil)
        #expect(controller.artworkShownID == "player")
        #expect(changed == 3)
    }

    @Test func invalidPlayerDataAndVisualizerChangesRevokeLookup() {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        defer { controller.stop() }
        var changed = 0
        controller.artworkInputsChanged = { changed += 1 }
        var track = NowPlayingTrack(title: "A", artist: "Artist", album: "Album", isPlaying: true)
        controller.setTrack(track)
        let cover = NSImage(size: NSSize(width: 40, height: 40))
        controller.setMissingCover(cover, for: controller.coverRevision)
        #expect(controller.artworkImage === cover)
        track.refusedArtwork = true
        controller.setTrack(track)
        controller.setMissingCover(cover, for: controller.coverRevision)
        #expect(controller.artworkImage == nil)
        #expect(changed == 2)
        controller.visualizerStyle = .wave
        controller.earContent = .visualizer
        #expect(controller.showsVisualizerInEar)
        #expect(changed == 4)
        controller.visualizerStyle = .off
        #expect(!controller.showsVisualizerInEar)
        #expect(changed == 5)
    }

    @Test func theStreamDrivesTheTrackAndTheEarShowsItOnce() async {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        #expect(controller.phase == .nothingPlaying)
        #expect(harness.launcher.children.count == 1)

        await harness.emit(samplePayload())
        await harness.emit(["elapsedTimeMicros": 50_000_000], diff: true)

        #expect(controller.phase == .playing)
        #expect(controller.track?.title == "Song A")
        #expect(controller.artworkImage == nil, "the sample bytes aren't a real image")
        #expect(harness.compactPublishes() == 1)
        let compact = harness.published.first { $0.id.key == NowPlayingActivity.playing }
        #expect(compact?.lanes == [.trailing, .center], "the right ear, else the Capsule's pill")
        #expect(compact?.interruption == .passive)
    }

    @Test func pausingHidesTheEarUnlessHidingWhilePausedIsOff() async {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        await harness.emit(samplePayload())

        await harness.emit(["playing": false], diff: true)
        #expect(controller.phase == .paused)
        #expect(harness.ended.isEmpty, "the ear waits out the pause grace")
        harness.schedule.fire(NowPlayingController.pauseGrace)
        #expect(harness.ended == [NowPlayingActivity.playing])

        controller.hidesWhilePaused = false
        #expect(harness.compactPublishes() == 2)

        await harness.emit([:])
        #expect(controller.phase == .nothingPlaying)
        #expect(harness.ended == [NowPlayingActivity.playing, NowPlayingActivity.playing])
    }

    @Test func aNewTrackShowsABannerButTheFirstAndADiffDont() async {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.showsTrackBanner = true
        controller.start()

        await harness.emit(samplePayload(title: "First"))
        await harness.emit(["elapsedTimeMicros": 1], diff: true)
        #expect(harness.banners().isEmpty)

        await harness.emit(samplePayload(title: "Second"))
        let banner = harness.banners().first
        #expect(harness.banners().count == 1)
        #expect(banner?.lanes == [.overlay])
        #expect(banner?.expiresAt == harness.now.addingTimeInterval(NowPlayingController.bannerDuration))

        controller.showsTrackBanner = false
        await harness.emit(samplePayload(title: "Third"))
        #expect(harness.banners().count == 1)

        controller.showsTrackBanner = true
        await harness.emit(samplePayload(title: "Fourth", playing: false))
        #expect(harness.banners().count == 1, "a paused track change shows no banner")
    }

    @Test func adapterCommandsUseTheVendoredCodes() async {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        await harness.emit(samplePayload())

        await controller.togglePlayPause()
        await controller.nextTrack()
        await controller.previousTrack()
        await controller.seek(to: 30)

        #expect(harness.adapterRuns == [["send", "2"], ["send", "4"], ["send", "5"], ["seek", "30000000"]])
        #expect(controller.canSeek)

        harness.adapterExit = nil
        await controller.togglePlayPause()
        #expect(harness.logs.contains("the adapter's command togglePlayPause didn't complete"))
    }

    @Test func withoutALengthOrARunnerThereIsNoSeek() async {
        let harness = ControllerHarness()
        harness.hasRunner = false
        let controller = harness.controller()
        controller.start()
        var payload = samplePayload()
        payload["durationMicros"] = nil
        await harness.emit(payload)

        #expect(!controller.canSeek)
        #expect(!controller.canControl)
        await controller.seek(to: 10)
        #expect(harness.adapterRuns.isEmpty)
    }

    @Test func aGivenUpAdapterHandsOverToTheScriptedPlayer() async {
        let harness = ControllerHarness()
        harness.launcher.error = AdapterLaunchError(code: ENOENT)
        harness.running = [.music]
        let controller = harness.controller()
        controller.start()
        for _ in 1 ... 4 {
            harness.schedule.fireRetries()
        }
        #expect(controller.phase == .nothingPlaying, "Music runs, but nothing has said what it plays")
        controller.receive(musicPlaying())

        #expect(controller.route == .scripted)
        #expect(controller.missingReason == .adapterGaveUp)
        #expect(controller.scriptedPlayer == .music)
        #expect(controller.phase == .playing)
        #expect(controller.track?.title == "Song")
    }

    @Test func withNoScriptedPlayerRunningThePlayerIsMissing() {
        let harness = ControllerHarness()
        let controller = harness.controller(forced: .adapterGaveUp)
        controller.start()

        #expect(controller.route == .scripted)
        #expect(controller.phase == .playerMissing)
        #expect(harness.launcher.children.isEmpty, "a forced give-up never starts the adapter")
        #expect(!controller.canControl)
    }

    @Test func theFirstScriptedCommandAsksForAutomationAndARefusalSendsNothing() async {
        let harness = ControllerHarness()
        harness.running = [.music]
        let controller = harness.controller(adapter: false)
        controller.start()
        controller.receive(musicPlaying())
        #expect(controller.scriptedPlayerNeedsAutomation)

        harness.requestAnswer = false
        await controller.togglePlayPause()
        #expect(harness.requests == [.automation(bundleIdentifier: "com.apple.Music")])
        #expect(harness.scripted.sent.isEmpty)

        harness.requestAnswer = true
        await controller.togglePlayPause()
        #expect(harness.scripted.sent.map(\.0) == [.pause])

        harness.statuses[.automation(bundleIdentifier: "com.apple.Music")] = .granted
        await controller.togglePlayPause()
        #expect(harness.requests.count == 2, "a granted player isn't asked again")
        #expect(!controller.scriptedPlayerNeedsAutomation)
        controller.receive(musicPlaying(false))
        await controller.togglePlayPause()
        #expect(harness.scripted.sent.map(\.0) == [.pause, .pause, .play])
    }

    @Test func aScriptedSeekSetsThePositionWhenThePlayerGivesOne() async {
        let harness = ControllerHarness()
        harness.running = [.music, .spotify]
        harness.statuses[.automation(bundleIdentifier: "com.spotify.client")] = .granted
        let controller = harness.controller(adapter: false)
        controller.start()
        controller.receive(PlayerAnnouncement(
            player: .spotify,
            fields: PlayerAnnouncement.Fields(name: "S", state: "Playing", lengthMillis: 180_000, position: 12),
            at: .now
        ))
        #expect(controller.canSeek)

        await controller.seek(to: 500)

        #expect(harness.scripted.sent.map(\.0) == [.seek(180)], "kept within the track")
        controller.receive(musicPlaying())
        #expect(!controller.canSeek, "Music announces no position")
    }

    @Test func anAnswerArrivingAfterStopSendsNothing() async {
        let harness = ControllerHarness()
        harness.running = [.music]
        let box = ControllerBox()
        var services = harness.services
        services.requestPermission = { _ in
            box.controller?.stop()
            return true
        }
        let controller = NowPlayingController(adapter: nil, services: services)
        box.controller = controller
        controller.start()
        controller.receive(musicPlaying())

        await controller.togglePlayPause()

        #expect(harness.scripted.sent.isEmpty)
    }

    @Test func theScriptedRouteFollowsPlayersStartingAndQuitting() {
        let harness = ControllerHarness()
        let controller = harness.controller(forced: .adapterGaveUp)
        controller.start()
        #expect(controller.phase == .playerMissing)

        harness.running = [.music]
        controller.runningPlayersChanged()
        #expect(controller.scriptedPlayer == .music)
        #expect(controller.phase == .nothingPlaying)
        #expect(controller.canControl)

        controller.receive(musicPlaying())
        #expect(controller.phase == .playing)
        harness.running = []
        controller.runningPlayersChanged()
        #expect(controller.scriptedPlayer == nil)
        #expect(controller.phase == .playerMissing)
        #expect(controller.track == nil)
        #expect(!controller.canControl)
    }

    @Test func aGivenUpAdapterDoesntLeaveItsTrackOnTheScriptedRoute() async {
        let harness = ControllerHarness()
        harness.running = [.music]
        let controller = harness.controller()
        controller.start()
        await harness.emit(samplePayload())
        #expect(controller.track?.title == "Song A")

        controller.enterScriptedRoute(.adapterGaveUp)

        #expect(controller.scriptedPlayer == .music)
        #expect(controller.track == nil, "Safari's track isn't Music's")
    }

    @Test func anEndedStreamOrALostLineClearsTheTrackAndItsReturnShowsNoBanner() async {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        await harness.emit(samplePayload())

        harness.launcher.children.last?.finish(.exited(1))
        await settle()
        #expect(controller.track == nil)
        #expect(controller.route == .adapter)
        harness.schedule.fireRetries()
        await harness.emit(samplePayload())
        #expect(controller.track?.title == "Song A")
        #expect(harness.banners().isEmpty, "the same track coming back isn't a change")

        controller.adapter?.onDroppedLine?()
        #expect(controller.track == nil)
        await harness.emit(["elapsedTimeMicros": 1], diff: true)
        #expect(controller.track == nil, "a diff alone after a lost line has no title")
    }

    @Test func aQuitPlayersLastWordDoesntCloseTheRoute() async {
        let harness = ControllerHarness()
        harness.running = [.music]
        let controller = harness.controller()
        controller.start()
        await harness.emit([:])
        controller.receive(musicPlaying())
        #expect(harness.schedule.pendingRetries == 1)

        harness.running = []
        controller.runningPlayersChanged()
        harness.schedule.fireRetries()

        #expect(controller.route == .adapter)
    }

    @Test func aPlayingPlayerWithAnEmptyStreamClosesTheRoute() async {
        let harness = ControllerHarness()
        harness.running = [.music]
        let controller = harness.controller()
        controller.start()
        await harness.emit([:])

        controller.receive(musicPlaying())
        #expect(harness.schedule.pendingRetries == 1)
        harness.schedule.fireRetries()

        #expect(controller.route == .scripted)
        #expect(controller.missingReason == .routeClosed)
        #expect(harness.launcher.children.first?.stopCount == 1)
        #expect(controller.phase == .playing)
    }

    @Test func aTrackArrivingInTimeKeepsTheAdapterRoute() async {
        let harness = ControllerHarness()
        harness.running = [.music]
        let controller = harness.controller()
        controller.start()
        await harness.emit([:])

        controller.receive(musicPlaying())
        #expect(harness.schedule.pendingRetries == 1)
        await harness.emit(samplePayload())

        #expect(harness.schedule.pendingRetries == 0)
        #expect(controller.route == .adapter)
        controller.receive(musicPlaying())
        #expect(harness.schedule.pendingRetries == 0, "nothing to check while the stream has a track")
    }

    @Test func stopEndsTheEarAndTheAdapter() async {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        await harness.emit(samplePayload())

        controller.stop()

        #expect(harness.ended == [NowPlayingActivity.playing, NowPlayingActivity.banner])
        #expect(harness.launcher.children.first?.stopCount == 1)
        #expect(controller.track == nil)
        #expect(controller.artworkImage == nil)
        #expect(!controller.isPlaying)
        #expect(!harness.announcer.isStarted)
    }

    @Test func viewsHelpersReadTimesAndStates() {
        #expect(NowPlayingScrubber.time(0) == "0:00")
        #expect(NowPlayingScrubber.time(75.9) == "1:15")
        #expect(NowPlayingScrubber.time(3725) == "1:02:05")
        #expect(NowPlayingTrayView.missingDetail(.routeClosed).hasPrefix("macOS stopped sharing"))
        #expect(NowPlayingTrayView.scriptedDetail(.spotify).contains("follows Spotify directly"))
        #expect(NowPlayingTrayView.scriptedDetail(nil).contains("Music or Spotify"))
        #expect(NowPlayingTrayView.showsScrubber(NowPlayingTrack(title: "T", duration: 100, elapsed: 5, isPlaying: true)))
        #expect(!NowPlayingTrayView.showsScrubber(NowPlayingTrack(title: "T", duration: 100, isPlaying: true)), "Music's announcement has no position")
        #expect(NowPlayingCompactView.accessibilityText(for: NowPlayingTrack(title: "T", artist: "A", isPlaying: true)) == "Playing, T, A")
    }

    // MARK: Council round 1

    @Test func aGapInTheStreamNeverClosesTheRoute() async {
        let harness = ControllerHarness()
        harness.running = [.music]
        let controller = harness.controller()
        controller.start()

        controller.receive(musicPlaying())
        #expect(harness.schedule.pendingRetries == 0, "before the first line")

        await harness.emit(samplePayload())
        controller.adapter?.onDroppedLine?()
        controller.receive(musicPlaying())
        #expect(harness.schedule.pendingRetries == 0, "after a lost line")

        harness.launcher.children.last?.finish(.exited(1))
        await settle()
        controller.receive(musicPlaying())
        #expect(harness.schedule.pendingRetries == 1, "only the restart's own retry is pending")
        harness.schedule.fireRetries()
        #expect(controller.route == .adapter, "while the adapter restarts")

        await harness.emit([:])
        #expect(harness.schedule.pendingRetries == 1, "a full empty line with a playing player arms the check")
        harness.launcher.children.last?.finish(.exited(1))
        await settle()
        #expect(controller.route == .adapter)
        harness.schedule.fireRetries()
        #expect(controller.route == .adapter, "the stream ended, so the check was cancelled")
    }

    @Test func aQuitPlayersLateAnnouncementIsIgnored() {
        let harness = ControllerHarness()
        harness.running = [.music]
        let controller = harness.controller(forced: .adapterGaveUp)
        controller.start()
        harness.running = []
        controller.runningPlayersChanged()
        #expect(controller.phase == .playerMissing)

        controller.receive(musicPlaying())
        controller.receive(PlayerAnnouncement(player: .music, fields: PlayerAnnouncement.Fields(name: "S", state: "Stopped"), at: .now))

        #expect(controller.phase == .playerMissing)
        #expect(controller.scriptedPlayer == nil)
    }

    @Test func aGrantedCommandAfterStopSendsNothing() async {
        let harness = ControllerHarness()
        harness.running = [.music]
        harness.statuses[.automation(bundleIdentifier: "com.apple.Music")] = .granted
        let controller = harness.controller(adapter: false)
        controller.start()
        controller.receive(musicPlaying())

        controller.stop()
        await controller.togglePlayPause()
        await controller.nextTrack()

        #expect(harness.scripted.sent.isEmpty)
        #expect(harness.requests.isEmpty)
    }

    @Test func deniedAutomationAsksNothingAndSaysSo() async {
        let harness = ControllerHarness()
        harness.running = [.music]
        harness.statuses[.automation(bundleIdentifier: "com.apple.Music")] = .denied
        let controller = harness.controller(adapter: false)
        controller.start()
        controller.receive(musicPlaying())

        #expect(controller.scriptedAutomationDenied)
        #expect(!controller.scriptedPlayerNeedsAutomation)
        await controller.togglePlayPause()

        #expect(harness.requests.isEmpty)
        #expect(harness.scripted.sent.isEmpty)
        #expect(harness.logs.last == "Automation for Music is off; nothing was sent")
    }

    @Test func whenBothPlayMusicIsChosenFirst() {
        let harness = ControllerHarness()
        harness.running = [.music, .spotify]
        let controller = harness.controller()
        controller.start()
        controller.receive(PlayerAnnouncement(player: .spotify, fields: PlayerAnnouncement.Fields(name: "S", state: "Playing"), at: .now))
        controller.receive(musicPlaying())

        controller.enterScriptedRoute(.adapterGaveUp)

        #expect(controller.scriptedPlayer == .music)
    }

    @Test func commandsNeverOverlap() async {
        let harness = ControllerHarness()
        var events: [String] = []
        var services = harness.services
        services.runAdapter = { arguments in
            events.append("start \(arguments[1])")
            for _ in 0 ..< 5 {
                await Task.yield()
            }
            events.append("end \(arguments[1])")
            return .exited(0)
        }
        let controller = NowPlayingController(adapter: harness.supervisor(), services: services)
        controller.start()
        await harness.emit(samplePayload())

        let first = Task { await controller.nextTrack() }
        let second = Task { await controller.previousTrack() }
        let third = Task { await controller.seek(to: 10) }
        _ = await (first.value, second.value, third.value)

        #expect(events.count == 6)
        for index in stride(from: 0, to: events.count, by: 2) {
            #expect(events[index].hasPrefix("start"))
            #expect(events[index + 1] == "end" + events[index].dropFirst("start".count), "a command ends before the next starts")
        }
    }

    @Test func aPositionDiffDoesntRedrawTheEar() async {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        await harness.emit(samplePayload())
        let redraws = Mutex(0)
        withObservationTracking {
            _ = controller.isPlaying
            _ = controller.artworkImage
            _ = controller.compactLabel
            _ = controller.compactTitle
        } onChange: {
            redraws.withLock { $0 += 1 }
        }

        await harness.emit(["elapsedTimeMicros": 90_000_000, "timestampEpochMicros": 1_800_000_090_000_000], diff: true)
        #expect(redraws.withLock { $0 } == 0)

        await harness.emit(["playing": false], diff: true)
        #expect(redraws.withLock { $0 } == 1)
    }

    @Test func outOfRangeTimesNeitherCrashNorCount() async {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        var payload = samplePayload()
        payload["durationMicros"] = 1e300
        payload["elapsedTimeMicros"] = -5
        payload["playbackRate"] = 1e9
        payload["timestampEpochMicros"] = 1e300
        await harness.emit(payload)

        #expect(controller.track?.duration == nil)
        #expect(controller.track?.elapsed == nil)
        #expect(controller.track?.playbackRate == 1)
        #expect(controller.track?.timestamp == nil)
        #expect(!controller.canSeek)
        #expect(NowPlayingScrubber.time(.infinity) == "2777:46:40")
        #expect(NowPlayingScrubber.time(.nan) == "0:00")
        #expect(NowPlayingScrubber.time(-.infinity) == "0:00")

        await harness.emit(samplePayload())
        await controller.seek(to: .infinity)
        await controller.seek(to: -1)
        #expect(harness.adapterRuns == [["seek", "200000000"], ["seek", "0"]], "kept within the track")
    }

    @Test func theScrubberTicksOnlyWhenAsked() {
        let start = Date(timeIntervalSince1970: 100)
        let ticking = Array(SecondTicks(ticking: true).entries(from: start, mode: .normal).prefix(3))
        let still = Array(SecondTicks(ticking: false).entries(from: start, mode: .normal).prefix(3))

        #expect(ticking == [start, start.addingTimeInterval(1), start.addingTimeInterval(2)])
        #expect(still == [start])
    }

    @Test func artworkIsKeptSmall() throws {
        let size = 1000
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let png = try #require(rep.representation(using: .png, properties: [:]))

        let image = try #require(NowPlayingController.thumbnail(png, maxPixels: NowPlayingController.artworkPixels))

        #expect(image.width == 192 && image.height == 192)
        #expect(NowPlayingController.thumbnail(Data([1, 2, 3]), maxPixels: 192) == nil)
    }

    // MARK: Council round 2

    /// A controller whose adapter runs wait on `gate`, recording each run's arguments and
    /// whether it was cancelled.
    private func gatedController(_ harness: ControllerHarness, gate: Gate, runs: Box<[(String, Bool)]>) -> NowPlayingController {
        var services = harness.services
        services.runAdapter = { arguments in
            await gate.wait()
            runs.value.append((arguments.joined(separator: " "), Task.isCancelled))
            return .exited(0)
        }
        return NowPlayingController(adapter: harness.supervisor(), services: services)
    }

    @Test(.timeLimit(.minutes(1))) func stopCancelsTheCommandInFlightAndDropsTheQueue() async {
        let harness = ControllerHarness()
        let gate = Gate()
        let runs = Box<[(String, Bool)]>([])
        let controller = gatedController(harness, gate: gate, runs: runs)
        controller.start()
        await harness.emit(samplePayload())

        let first = Task { await controller.nextTrack() }
        let second = Task { await controller.previousTrack() }
        await settle()
        #expect(gate.entered == 1)
        #expect(controller.commands.waitingCount == 1)

        controller.stop()
        #expect(controller.commands.waitingCount == 0, "stop drops what waits")
        _ = await (first.value, second.value)

        #expect(runs.value.map(\.0) == ["send 4"], "the queued command never ran")
        #expect(runs.value.first?.1 == true, "the command in flight was cancelled")
        #expect(gate.entered == 1)
    }

    @Test(.timeLimit(.minutes(1))) func theQueueIsBoundedAndSeeksCoalesce() async {
        let harness = ControllerHarness()
        let gate = Gate()
        let runs = Box<[(String, Bool)]>([])
        let controller = gatedController(harness, gate: gate, runs: runs)
        controller.start()
        await harness.emit(samplePayload())

        var tasks = [Task { await controller.nextTrack() }]
        await settle()
        tasks.append(Task { await controller.seek(to: 10) })
        tasks.append(Task { await controller.seek(to: 20) })
        for _ in 0 ..< 6 {
            tasks.append(Task { await controller.nextTrack() })
        }
        await settle()
        #expect(controller.commands.waitingCount == NowPlayingCommandQueue.limit)

        gate.open()
        for task in tasks {
            await task.value
        }

        #expect(runs.value.map(\.0) == ["send 4", "seek 20000000", "send 4", "send 4", "send 4"])
        #expect(harness.logs.contains("a command was dropped: 4 were already waiting"))
    }

    @Test(.timeLimit(.minutes(1))) func aCancelledCallerTakesItsCommandOut() async {
        let harness = ControllerHarness()
        let gate = Gate()
        let runs = Box<[(String, Bool)]>([])
        let controller = gatedController(harness, gate: gate, runs: runs)
        controller.start()
        await harness.emit(samplePayload())

        let first = Task { await controller.nextTrack() }
        await settle()
        let second = Task { await controller.previousTrack() }
        await settle()
        second.cancel()
        await settle()
        gate.open()
        _ = await (first.value, second.value)

        #expect(runs.value.map(\.0) == ["send 4"])
    }

    @Test(.timeLimit(.minutes(1))) func nothingQueuesBehindAnAutomationRequest() async {
        let harness = ControllerHarness()
        harness.running = [.music]
        let gate = Gate()
        var services = harness.services
        services.requestPermission = { _ in
            await gate.wait()
            return true
        }
        let controller = NowPlayingController(adapter: nil, services: services)
        controller.start()
        controller.receive(musicPlaying())

        let asking = Task { await controller.togglePlayPause() }
        await settle()
        #expect(controller.isAskingForAutomation)
        #expect(!controller.canControl, "the transport is off while macOS asks")
        await controller.nextTrack()
        await controller.nextTrack()
        #expect(controller.commands.waitingCount == 0)

        gate.open()
        await asking.value
        #expect(!controller.isAskingForAutomation)
        #expect(harness.scripted.sent.map(\.0) == [.pause], "only the press that asked")
    }

    @Test func aPauseWithinTheWindowRestartsTheClosedRouteCheck() async {
        let harness = ControllerHarness()
        harness.running = [.music]
        let controller = harness.controller()
        controller.start()
        await harness.emit([:])
        let delay = NowPlayingController.closedRouteDelay

        controller.receive(musicPlaying())
        #expect(harness.schedule.pendingCount(delay) == 1)
        controller.receive(musicPlaying(false))
        #expect(harness.schedule.pendingCount(delay) == 0, "nothing plays, so nothing to check")
        controller.receive(musicPlaying())
        #expect(harness.schedule.pendingCount(delay) == 1, "counted again from the latest Playing")
        controller.receive(musicPlaying())
        #expect(harness.schedule.pendingCount(delay) == 1)
        #expect(harness.schedule.delays.count { $0 == delay } == 3, "each Playing restarts the count")
    }

    @Test func aQuitPlayerCancelsTheCheckAndAnotherPlayerArmsIt() async {
        let harness = ControllerHarness()
        harness.running = [.music, .spotify]
        let controller = harness.controller()
        controller.start()
        await harness.emit([:])
        let delay = NowPlayingController.closedRouteDelay

        controller.receive(musicPlaying())
        #expect(harness.schedule.pendingCount(delay) == 1)
        harness.running = [.spotify]
        controller.runningPlayersChanged()
        #expect(harness.schedule.pendingCount(delay) == 0)

        controller.receive(PlayerAnnouncement(player: .spotify, fields: PlayerAnnouncement.Fields(name: "S", state: "Playing"), at: .now))
        #expect(harness.schedule.pendingCount(delay) == 1)
        harness.schedule.fire(delay)
        #expect(controller.route == .scripted)
        #expect(controller.scriptedPlayer == .spotify)
    }

    @Test func nothingIsTakenAfterStop() async {
        let harness = ControllerHarness()
        harness.running = [.music]
        let controller = harness.controller()
        controller.start()
        controller.stop()

        controller.receive(line: streamLine(samplePayload()))
        controller.receive(musicPlaying())

        #expect(controller.track == nil)
        #expect(harness.published.isEmpty)
    }

    @Test func theDeniedNoticeFollowsSystemSettings() {
        let harness = ControllerHarness()
        harness.running = [.music]
        let controller = harness.controller(adapter: false)
        controller.start()
        #expect(controller.scriptedPlayerNeedsAutomation)

        harness.statuses[.automation(bundleIdentifier: "com.apple.Music")] = .denied
        controller.updateAutomationNeed()
        #expect(controller.scriptedAutomationDenied)

        harness.statuses[.automation(bundleIdentifier: "com.apple.Music")] = .granted
        controller.updateAutomationNeed()
        #expect(!controller.scriptedAutomationDenied)
        #expect(!controller.scriptedPlayerNeedsAutomation)
    }

    @Test func aLiveStreamWithoutALengthHasNoScrubber() async {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        var payload = samplePayload()
        payload["durationMicros"] = 0
        await harness.emit(payload)

        #expect(!controller.canSeek)
        #expect(!NowPlayingTrayView.showsScrubber(controller.track))
    }

    @Test func theEarStaysThroughABriefPause() async {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        await harness.emit(samplePayload())

        await harness.emit(["playing": false], diff: true)
        #expect(harness.schedule.pendingCount(NowPlayingController.pauseGrace) == 1)
        await harness.emit(["playing": true], diff: true)
        #expect(harness.schedule.pendingCount(NowPlayingController.pauseGrace) == 0, "playing again cancels the end")
        harness.schedule.fire(NowPlayingController.pauseGrace)
        #expect(harness.ended.isEmpty)
        #expect(harness.compactPublishes() == 1, "no hide and show for a dip")

        await harness.emit(["playing": false], diff: true)
        harness.schedule.fire(NowPlayingController.pauseGrace)
        #expect(harness.ended == [NowPlayingActivity.playing])
    }

    @Test func artworkArrivesOffTheMainActorAndIsntKept() async throws {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        var payload = samplePayload()
        payload["artworkData"] = try Self.png(side: 600).base64EncodedString()
        await harness.emit(payload)
        for _ in 0 ..< 50 where controller.artworkImage == nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(controller.artworkImage?.size == NSSize(width: 192, height: 192))
        #expect(controller.track?.artwork == nil, "the bytes aren't kept")
        #expect(controller.track?.artworkID != nil)
    }

    @Test func artworkThatDeclaresAHugeSizeIsRefused() {
        #expect(NowPlayingController.thumbnail(Self.pngHeader(width: 30000, height: 30000), maxPixels: 192) == nil)
        #expect(NowPlayingController.thumbnail(Self.pngHeader(width: 8193, height: 10), maxPixels: 192) == nil)
    }

    @Test(.timeLimit(.minutes(1))) func theScrubberSeeksOnceAndNothingAfterItGoes() async throws {
        var seeks: [Double] = []
        let seeker = ScrubberSeeker(settle: .milliseconds(20), currentTarget: { scrubberFixtureTarget }) { target, _ in seeks.append(target) }
        /// Waits, with a deadline, until `seeks` has `count` entries; parallel tests can delay
        /// the main actor well past the settle.
        func waitForSeeks(_ count: Int) async throws {
            for _ in 0 ..< 400 where seeks.count < count {
                try await Task.sleep(for: .milliseconds(5))
            }
        }

        seeker.valueSet(10)
        seeker.valueSet(11)
        seeker.valueSet(12)
        try await waitForSeeks(1)
        try await Task.sleep(for: .milliseconds(60))
        #expect(seeks == [12], "a run of steps is one seek")

        seeker.editingChanged(true)
        seeker.valueSet(40)
        seeker.valueSet(50)
        seeker.editingChanged(false)
        try await waitForSeeks(2)
        #expect(seeks == [12, 50], "a drag seeks once, where it ends")

        seeker.valueSet(70)
        seeker.cancel()
        try await Task.sleep(for: .milliseconds(150))
        #expect(seeks == [12, 50], "a settle still waiting dies with the scrubber")
    }

    // MARK: Council round 3 follow-ups

    @Test(.timeLimit(.minutes(1))) func aSeekReleasedAsTheTrayClosesStillLands() async {
        let harness = ControllerHarness()
        let gate = Gate()
        let runs = Box<[(String, Bool)]>([])
        let controller = gatedController(harness, gate: gate, runs: runs)
        controller.start()
        await harness.emit(samplePayload())
        let seeker = ScrubberSeeker.wired(to: controller, settle: .milliseconds(10))

        seeker.editingChanged(true)
        seeker.valueSet(30)
        seeker.editingChanged(false)
        await settle()
        #expect(gate.entered == 1)
        seeker.cancel()
        gate.open()
        for _ in 0 ..< 50 where runs.value.isEmpty {
            await Task.yield()
        }

        #expect(runs.value.map(\.0) == ["seek 30000000"])
        #expect(runs.value.first?.1 == false, "the tray closing doesn't cancel a seek already sent")
    }

    @Test(.timeLimit(.minutes(1))) func aCancelledCallerLeavesItsRunningCommandAlone() async {
        let harness = ControllerHarness()
        let gate = Gate()
        let runs = Box<[(String, Bool)]>([])
        let controller = gatedController(harness, gate: gate, runs: runs)
        controller.start()
        await harness.emit(samplePayload())

        let caller = Task { await controller.nextTrack() }
        await settle()
        caller.cancel()
        await settle()
        gate.open()
        await caller.value
        for _ in 0 ..< 50 where runs.value.isEmpty {
            await Task.yield()
        }

        #expect(runs.value.map(\.0) == ["send 4"])
        #expect(runs.value.first?.1 == false)
    }

    @Test(.timeLimit(.minutes(1))) func aNewDragKeepsItsValueWhileAnOlderSeekEnds() async {
        let gate = Gate()
        var seeks: [Double] = []
        let seeker = ScrubberSeeker(settle: .milliseconds(10), currentTarget: { scrubberFixtureTarget }) { target, _ in
            seeks.append(target)
            await gate.wait()
        }

        seeker.editingChanged(true)
        seeker.valueSet(10)
        seeker.editingChanged(false)
        await settle()
        seeker.editingChanged(true)
        seeker.valueSet(40)
        gate.open()
        await settle()

        #expect(seeks == [10])
        #expect(seeker.dragged == 40, "the finished seek doesn't let go of the new drag")
        #expect(seeker.isDragging)
    }

    @Test func aDragDropsAPendingSettle() async throws {
        var seeks: [Double] = []
        let seeker = ScrubberSeeker(settle: .milliseconds(20), currentTarget: { scrubberFixtureTarget }) { target, _ in seeks.append(target) }

        seeker.valueSet(5)
        seeker.editingChanged(true)
        try await Task.sleep(for: .milliseconds(60))

        #expect(seeks.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func pressesQueuedBeforeAnAskAreDropped() async {
        let harness = ControllerHarness()
        harness.running = [.music]
        let gate = Gate()
        var services = harness.services
        services.requestPermission = { _ in
            await gate.wait()
            return true
        }
        let controller = NowPlayingController(adapter: nil, services: services)
        controller.start()
        controller.receive(musicPlaying())

        let presses = [
            Task { await controller.togglePlayPause() },
            Task { await controller.nextTrack() },
            Task { await controller.nextTrack() },
        ]
        await settle()
        #expect(controller.isAskingForAutomation)
        #expect(controller.commands.waitingCount == 0)
        gate.open()
        for press in presses {
            await press.value
        }

        #expect(harness.scripted.sent.map(\.0) == [.pause])
    }

    @Test(.timeLimit(.minutes(1))) func aRouteChangeDropsWaitingPresses() async {
        let harness = ControllerHarness()
        harness.running = [.music]
        let gate = Gate()
        let runs = Box<[(String, Bool)]>([])
        let controller = gatedController(harness, gate: gate, runs: runs)
        controller.start()
        await harness.emit(samplePayload())

        let running = Task { await controller.nextTrack() }
        await settle()
        let waiting = Task { await controller.previousTrack() }
        await settle()
        #expect(controller.commands.waitingCount == 1)

        controller.enterScriptedRoute(.adapterGaveUp)
        #expect(controller.commands.waitingCount == 0)
        gate.open()
        _ = await (running.value, waiting.value)

        #expect(runs.value.map(\.0) == ["send 4"])
        #expect(harness.scripted.sent.isEmpty)
    }

    @Test func aStopDuringTheAskIsntCalledARefusal() async {
        let harness = ControllerHarness()
        harness.running = [.music]
        let box = ControllerBox()
        var services = harness.services
        services.requestPermission = { _ in
            box.controller?.stop()
            return false
        }
        let controller = NowPlayingController(adapter: nil, services: services)
        box.controller = controller
        controller.start()
        controller.receive(musicPlaying())

        await controller.togglePlayPause()

        #expect(!harness.logs.contains { $0.contains("wasn't granted") })
    }

    @Test func aFailedSendLogsItsCode() async {
        let harness = ControllerHarness()
        harness.running = [.music]
        harness.statuses[.automation(bundleIdentifier: "com.apple.Music")] = .granted
        let controller = harness.controller(adapter: false)
        controller.start()
        controller.receive(musicPlaying())

        harness.scripted.sendResult = .failed(-1712)
        await controller.nextTrack()
        #expect(harness.logs.last == "Music didn't take the command (OSStatus -1712)")

        harness.scripted.sendResult = .notRunning
        await controller.nextTrack()
        #expect(harness.logs.last == "Music isn't running; nothing was sent")
    }

    @Test func realImagesOverASideOrTheAreaAreRefused() throws {
        #expect(NowPlayingController.thumbnail(try Self.png(width: 8193, height: 1), maxPixels: 192) == nil)
        let edge = try #require(NowPlayingController.thumbnail(try Self.png(width: 8192, height: 1), maxPixels: 192))
        #expect(edge.width == 192)
        #expect(NowPlayingController.thumbnail(try Self.grayPNG(width: 8192, height: 2049), maxPixels: 192) == nil, "a real image over 16 MP")
        #expect(NowPlayingController.thumbnail(try Self.grayPNG(width: 8192, height: 2048), maxPixels: 192) != nil, "16 MP exactly")
        #expect(NowPlayingController.thumbnail(Self.pngHeader(width: 30000, height: 30000), maxPixels: 192) == nil)
    }

    @Test func onlyTheAllowedFormatsAreRead() throws {
        let rep = try #require(NSBitmapImageRep(data: try Self.png(side: 40)))
        let bmp = try #require(rep.representation(using: .bmp, properties: [:]))
        let jpeg = try #require(rep.representation(using: .jpeg, properties: [:]))

        #expect(NowPlayingController.thumbnail(bmp, maxPixels: 192) == nil)
        #expect(NowPlayingController.thumbnail(jpeg, maxPixels: 192) != nil)
    }

    /// A 64 by 48 AVIF made by libavif's `avifenc` 1.4.2 (aom), not by ImageIO, so reading it
    /// doesn't depend on this Mac's AVIF writer.
    nonisolated static let avifFromAvifenc = Data(base64Encoded: "AAAAIGZ0eXBhdmlmAAAAAGF2aWZtaWYxbWlhZk1BMUEAAAEsbWV0YQAAAAAAAAAhaGRscgAAAAAAAAAAcGljdAAAAAAAAAAAAAAAAAAAAAAOcGl0bQAAAAAAAQAAACxpbG9jAAAAAEQAAAIAAQAAAAEAAAGQAAAALwACAAAAAQAAAVQAAAA8AAAAQWlpbmYAAAAAAAIAAAAaaW5mZQIAAAAAAQAAYXYwMUNvbG9yAAAAABlpbmZlAgAAAAACAABFeGlmRXhpZgAAAAAaaXJlZgAAAAAAAAAOY2RzYwACAAEAAQAAAGppcHJwAAAAS2lwY28AAAAUaXNwZQAAAAAAAABAAAAAMAAAABBwaXhpAAAAAAMICAgAAAAMYXYxQ4EgAAAAAAATY29scm5jbHgAAQANAAaAAAAAF2lwbWEAAAAAAAAAAQABBAECgwQAAABzbWRhdAAAAABNTQAqAAAACAABh2kABAAAAAEAAAAaAAAAAAACoAIABAAAAAEAAABAoAMABAAAAAEAAAAwAAAAABIACgk4FX+9pAQ0GkAyIBeCYwTCSSSTKAAAAMIQKaIsEc8CqvMBZq6CNo6HCDBA")!

    @Test func anAVIFFromAnotherEncoderIsReadWithinTheCaps() throws {
        let image = try #require(NowPlayingController.thumbnail(Self.avifFromAvifenc, maxPixels: 192), "AVIF, as web pages send, is read again")
        #expect(image.width == 64 && image.height == 48)
    }

    @Test func artworkDecodesOneAtATimeAndTheNewestWins() async throws {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        for side in [50, 80, 120] {
            let data = try Self.png(side: side)
            controller.showArtwork(id: NowPlayingTrack.artworkID(for: data), data: data)
        }
        #expect(controller.artworkWaiting?.data == (try Self.png(side: 120)), "only the newest waits")
        for _ in 0 ..< 100 where controller.artworkDecode != nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(controller.artworkImage?.size == NSSize(width: 120, height: 120))
        #expect(controller.artworkDecode == nil)
    }

    /// An 8-bit grayscale PNG of `width` by `height` pixels, small enough to build at 16 MP.
    static func grayPNG(width: Int, height: Int) throws -> Data {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 1,
            hasAlpha: false, isPlanar: false, colorSpaceName: .deviceWhite, bytesPerRow: 0, bitsPerPixel: 0
        ))
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    // MARK: Council round 1 on the follow-ups

    @Test(.timeLimit(.minutes(1))) func aPressNeverCrossesARouteChange() async {
        let harness = ControllerHarness()
        harness.running = [.music]
        let gate = Gate()
        var services = harness.services
        services.runAdapter = { _ in
            await gate.wait()
            return .exited(0)
        }
        let controller = NowPlayingController(adapter: harness.supervisor(), services: services)
        controller.start()
        defer { controller.stop() }
        await harness.emit(samplePayload())

        let press = Task.immediate { await controller.nextTrack() }
        #expect(await gate.entersBeforeTimeout())
        controller.enterScriptedRoute(.adapterGaveUp)
        gate.open()
        await press.value

        #expect(harness.requests.isEmpty, "a press for the adapter never asks Music for Automation")
        #expect(harness.scripted.sent.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func aChangeOfScriptedPlayerDropsWaitingPresses() async {
        let harness = ControllerHarness()
        harness.running = [.music, .spotify]
        harness.statuses[.automation(bundleIdentifier: "com.apple.Music")] = .granted
        harness.statuses[.automation(bundleIdentifier: "com.spotify.client")] = .granted
        let gate = Gate()
        // Hold the queue with a scripted command that waits on the gate.
        let slow = SlowScripted(gate: gate)
        var services = harness.services
        services.scripted = slow
        let held = NowPlayingController(adapter: nil, services: services)
        held.start()
        held.receive(musicPlaying())
        let first = Task { await held.nextTrack() }
        while slow.entered == 0 {
            await Task.yield()
        }
        let waiting = Task { await held.previousTrack() }
        while held.commands.waitingCount == 0 {
            await Task.yield()
        }

        held.receive(PlayerAnnouncement(player: .spotify, fields: PlayerAnnouncement.Fields(name: "S", state: "Playing"), at: .now))
        #expect(held.commands.waitingCount == 0)
        gate.open()
        _ = await (first.value, waiting.value)

        #expect(slow.sent.map(\.0) == [.nextTrack])
        held.stop()
    }

    @Test(.timeLimit(.minutes(1))) func artworkArrivingMidDecodeIsShownNext() async throws {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        let first = try Self.png(side: 60)
        let second = try Self.png(side: 90)

        controller.showArtwork(id: NowPlayingTrack.artworkID(for: first), data: first)
        // Until the first is taken, or already done; either way the second comes next.
        while controller.artworkWaiting != nil, controller.artworkDecode != nil {
            await Task.yield()
        }
        controller.showArtwork(id: NowPlayingTrack.artworkID(for: second), data: second)
        while controller.artworkDecode != nil {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(controller.artworkImage?.size == NSSize(width: 90, height: 90))
    }

    @Test(.timeLimit(.minutes(1))) func aReleasedSeekWaitingBehindAnotherCommandSurvivesTheScrubberGoing() async {
        let harness = ControllerHarness()
        let gate = Gate()
        let runs = Box<[(String, Bool)]>([])
        let controller = gatedController(harness, gate: gate, runs: runs)
        controller.start()
        await harness.emit(samplePayload())
        let seeker = ScrubberSeeker.wired(to: controller, settle: .milliseconds(10))

        let running = Task { await controller.nextTrack() }
        while gate.entered == 0 {
            await Task.yield()
        }
        seeker.editingChanged(true)
        seeker.valueSet(45)
        seeker.editingChanged(false)
        while controller.commands.waitingCount == 0 {
            await Task.yield()
        }
        seeker.cancel()
        gate.open()
        await running.value
        while runs.value.count < 2 {
            await Task.yield()
        }

        #expect(runs.value.map(\.0) == ["send 4", "seek 45000000"])
    }

    // MARK: Council round 2 on the follow-ups

    /// Spotify announcing it plays, with a length and a position, so it can seek.
    private func spotifyPlaying() -> PlayerAnnouncement {
        PlayerAnnouncement(player: .spotify, fields: PlayerAnnouncement.Fields(name: "S", state: "Playing", lengthMillis: 180_000, position: 10), at: .now)
    }

    @Test(.timeLimit(.minutes(1))) func aReleasedDragIsRecordedBeforeARouteChangeWaitingToRun() async {
        let harness = ControllerHarness()
        harness.running = [.spotify]
        let controller = harness.controller()
        controller.start()
        await harness.emit(samplePayload())
        controller.receive(spotifyPlaying())
        let seeker = ScrubberSeeker.wired(to: controller, settle: .milliseconds(10))

        seeker.editingChanged(true)
        seeker.valueSet(30)
        seeker.editingChanged(false)
        controller.enterScriptedRoute(.adapterGaveUp)
        while controller.commands.isRunningCommand {
            await Task.yield()
        }
        #expect(harness.logs.contains("a press made before the route or player changed was dropped"))

        #expect(controller.route == .scripted)
        #expect(harness.requests.isEmpty, "the seek was made on the adapter route, so it never asks Spotify")
        #expect(harness.scripted.sent.isEmpty)
        #expect(harness.adapterRuns.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func aTransportPressIsRecordedInTheClicksTurn() async {
        let harness = ControllerHarness()
        harness.running = [.music]
        let controller = harness.controller()
        controller.start()
        await harness.emit(samplePayload())

        NowPlayingTransport.press { await controller.nextTrack() }
        controller.enterScriptedRoute(.adapterGaveUp)
        while controller.commands.isRunningCommand {
            await Task.yield()
        }
        #expect(harness.logs.contains("a press made before the route or player changed was dropped"))

        #expect(harness.requests.isEmpty)
        #expect(harness.scripted.sent.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func aPressNeverCrossesAChangeOfPlayer() async {
        let harness = ControllerHarness()
        harness.running = [.music, .spotify]
        harness.statuses[.automation(bundleIdentifier: "com.apple.Music")] = .granted
        harness.statuses[.automation(bundleIdentifier: "com.spotify.client")] = .granted
        let controller = harness.controller(adapter: false)
        controller.start()
        controller.receive(musicPlaying())
        #expect(controller.scriptedPlayer == .music)

        NowPlayingTransport.press { await controller.nextTrack() }
        controller.receive(spotifyPlaying())
        while controller.commands.isRunningCommand {
            await Task.yield()
        }
        #expect(harness.logs.contains("a press made before the route or player changed was dropped"))

        #expect(controller.scriptedPlayer == .spotify)
        #expect(harness.scripted.sent.isEmpty, "a press for Music never reaches Spotify")
    }

    @Test(.timeLimit(.minutes(1))) func aPlayerQuittingDropsWaitingPresses() async {
        let harness = ControllerHarness()
        harness.running = [.music, .spotify]
        harness.statuses[.automation(bundleIdentifier: "com.apple.Music")] = .granted
        let gate = Gate()
        let slow = SlowScripted(gate: gate)
        var services = harness.services
        services.scripted = slow
        let controller = NowPlayingController(adapter: nil, services: services)
        controller.start()
        controller.receive(musicPlaying())
        let first = Task { await controller.nextTrack() }
        while slow.entered == 0 {
            await Task.yield()
        }
        let waiting = Task { await controller.previousTrack() }
        while controller.commands.waitingCount == 0 {
            await Task.yield()
        }

        harness.running = [.spotify]
        controller.runningPlayersChanged()
        #expect(controller.commands.waitingCount == 0)
        gate.open()
        _ = await (first.value, waiting.value)

        #expect(slow.sent.map(\.0) == [.nextTrack])
        controller.stop()
    }

    @Test(.timeLimit(.minutes(1))) func playOrPauseIsDecidedWhenPressed() async {
        let harness = ControllerHarness()
        harness.running = [.music]
        harness.statuses[.automation(bundleIdentifier: "com.apple.Music")] = .granted
        let gate = Gate()
        let slow = SlowScripted(gate: gate)
        var services = harness.services
        services.scripted = slow
        let controller = NowPlayingController(adapter: nil, services: services)
        controller.start()
        controller.receive(musicPlaying())
        let first = Task { await controller.nextTrack() }
        while slow.entered == 0 {
            await Task.yield()
        }

        let toggle = Task { await controller.togglePlayPause() }
        while controller.commands.waitingCount == 0 {
            await Task.yield()
        }
        controller.receive(musicPlaying(false))
        gate.open()
        _ = await (first.value, toggle.value)

        #expect(slow.sent.map(\.0) == [.nextTrack, .pause], "pressed while playing, so it pauses")
        controller.stop()
    }

    // MARK: Council round 3 on the follow-ups

    @Test(.timeLimit(.minutes(1))) func aKeyboardStepIsForTheRouteItWasMadeOn() async throws {
        let harness = ControllerHarness()
        harness.running = [.spotify]
        let controller = harness.controller()
        controller.start()
        await harness.emit(samplePayload())
        controller.receive(spotifyPlaying())
        let seeker = ScrubberSeeker.wired(to: controller, settle: .milliseconds(20))

        seeker.valueSet(30)
        controller.enterScriptedRoute(.adapterGaveUp)
        for _ in 0 ..< 400 where !harness.logs.contains("a press made before the route or player changed was dropped") {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(harness.logs.contains("a press made before the route or player changed was dropped"))
        #expect(harness.requests.isEmpty, "the step was made on the adapter route, so it never asks Spotify")
        #expect(harness.scripted.sent.isEmpty)
        #expect(harness.adapterRuns.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func aCommandClosedBeforeItBeginsNeverRuns() async {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        await harness.emit(samplePayload())

        NowPlayingTransport.press { await controller.nextTrack() }
        #expect(controller.commands.isRunningCommand, "the press is in, its work not yet begun")
        controller.stop()
        controller.start()
        while controller.commands.isRunningCommand {
            await Task.yield()
        }

        #expect(harness.adapterRuns.isEmpty)
        #expect(!harness.logs.contains("a press made before the route or player changed was dropped"), "closed, not stale")

        await harness.emit(samplePayload())
        await controller.nextTrack()
        #expect(harness.adapterRuns == [["send", "4"]], "a press after the restart runs")
    }

    // MARK: Council round 1 on this follow-up

    @Test(.timeLimit(.minutes(1))) func aDragIsForTheRouteItBeganOn() async throws {
        let harness = ControllerHarness()
        harness.running = [.spotify]
        let controller = harness.controller()
        controller.start()
        await harness.emit(samplePayload())
        controller.receive(spotifyPlaying())
        let seeker = ScrubberSeeker.wired(to: controller, settle: .milliseconds(20))

        seeker.editingChanged(true)
        seeker.valueSet(30)
        controller.enterScriptedRoute(.adapterGaveUp)
        #expect(controller.canSeek, "Spotify's track keeps the scrubber up")
        seeker.editingChanged(false)
        for _ in 0 ..< 400 where !harness.logs.contains("a press made before the route or player changed was dropped") {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(harness.logs.contains("a press made before the route or player changed was dropped"))
        #expect(harness.requests.isEmpty, "the drag began on the adapter, so it never asks Spotify")
        #expect(harness.scripted.sent.isEmpty)
        #expect(harness.adapterRuns.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func aStalePressNeverTakesAWaitingSeeksPlace() async {
        let harness = ControllerHarness()
        let gate = Gate()
        let runs = Box<[(String, Bool)]>([])
        let controller = gatedController(harness, gate: gate, runs: runs)
        controller.start()
        await harness.emit(samplePayload())

        let running = Task { await controller.nextTrack() }
        while gate.entered == 0 {
            await Task.yield()
        }
        let valid = Task { await controller.seek(to: 10) }
        while controller.commands.waitingCount == 0 {
            await Task.yield()
        }
        let stale = NowPlayingPress(route: .scripted, player: .music, instance: nil, session: controller.currentPress.session)
        let wrong = Task.immediate {
            await controller.seek(to: 20, for: NowPlayingSeekTarget(press: stale, revision: controller.playbackRevision))
        }
        await settle()
        #expect(controller.commands.waitingCount == 1, "the stale seek never entered the queue")
        #expect(harness.logs.contains("a press made before the route or player changed was dropped"))

        gate.open()
        _ = await (running.value, valid.value, wrong.value)
        #expect(runs.value.map(\.0) == ["send 4", "seek 10000000"])
    }

    // MARK: The Floating Capsule

    @Test func theEarActivityGoesToTheRightEarOnTheNotchAndThePillOnTheCapsule() async throws {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        await harness.emit(samplePayload())
        let compact = try #require(harness.published.first { $0.id.key == NowPlayingActivity.playing })
        let inputs = ArbitrationInputs(now: harness.now)

        let notch = SurfaceArbiter.arbitrate([compact], on: [.notch(id: "notch", leadingEarAvailable: true)], inputs: inputs)
        let capsule = SurfaceArbiter.arbitrate([compact], on: [.capsule(id: "capsule")], inputs: inputs)

        #expect(notch.activities(in: .trailing, on: "notch") == [compact.id])
        #expect(capsule.activities(in: .center, on: "capsule") == [compact.id])
        #expect(capsule.unplaced.isEmpty)
    }

    @Test func theTrackBannerAndThePillShareTheCapsule() async throws {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.showsTrackBanner = true
        controller.start()
        await harness.emit(samplePayload(title: "First"))
        await harness.emit(samplePayload(title: "Second"))
        let compact = try #require(harness.published.last { $0.id.key == NowPlayingActivity.playing })
        let banner = try #require(harness.banners().first)

        let capsule = SurfaceArbiter.arbitrate([compact, banner], on: [.capsule(id: "capsule")], inputs: ArbitrationInputs(now: harness.now))

        #expect(capsule.activities(in: .center, on: "capsule") == [compact.id], "the pill keeps the track")
        #expect(capsule.activities(in: .overlay, on: "capsule") == [banner.id], "the banner shows over it")
        #expect(capsule.unplaced.isEmpty)
    }

    @Test func thePillsTitleChangesOnlyWithTheTrack() async {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        await harness.emit(samplePayload(title: "First"))
        #expect(controller.compactTitle == "First")

        await harness.emit(["elapsedTimeMicros": 1], diff: true)
        #expect(controller.compactTitle == "First")
        await harness.emit(samplePayload(title: "Second"))
        #expect(controller.compactTitle == "Second")
        await harness.emit([:])
        #expect(controller.compactTitle == nil)
    }

    @Test func theRecordTurnsOnceEverySixSeconds() {
        let start = Date(timeIntervalSinceReferenceDate: 600)
        #expect(NowPlayingVinylWidget.angle(at: start) == 0)
        #expect(abs(NowPlayingVinylWidget.angle(at: start.addingTimeInterval(1.5)) - 90) < 0.001)
        #expect(abs(NowPlayingVinylWidget.angle(at: start.addingTimeInterval(6)) - 0) < 0.001, "a whole turn")
        #expect((0 ..< 360).contains(NowPlayingVinylWidget.angle(at: Date())))
    }

    @Test func theWidgetsTintIsTheArtworksAverageColour() throws {
        // Left half red, right half blue, in device RGB: the average is half of each.
        let context = try #require(CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 8))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 4, y: 0, width: 4, height: 8))
        let image = try #require(context.makeImage())
        let rgb = try #require(NowPlayingArtworkTint.average(image))
        #expect(abs(rgb.red - 0.5) < 0.05, "red \(rgb.red)")
        #expect(rgb.green < 0.05, "green \(rgb.green)")
        #expect(abs(rgb.blue - 0.5) < 0.05, "blue \(rgb.blue)")
    }

    /// A PNG of `width` by `height` pixels.
    static func png(width: Int, height: Int) throws -> Data {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    /// A square PNG of `side` pixels.
    static func png(side: Int) throws -> Data {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    /// A PNG's signature and header declaring `width` by `height`, with no image data: what a
    /// page could send to make a decoder allocate for a huge image.
    static func pngHeader(width: UInt32, height: UInt32) -> Data {
        func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
            let typed = Array(type.utf8) + body
            return bigEndian(UInt32(body.count)) + typed + bigEndian(crc32(typed))
        }
        func bigEndian(_ value: UInt32) -> [UInt8] {
            [UInt8(value >> 24), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
        }
        func crc32(_ bytes: [UInt8]) -> UInt32 {
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in bytes {
                crc ^= UInt32(byte)
                for _ in 0 ..< 8 {
                    crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
                }
            }
            return ~crc
        }
        let header = bigEndian(width) + bigEndian(height) + [8, 6, 0, 0, 0]
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + chunk("IHDR", header) + chunk("IEND", []))
    }
}

/// A value a test's closures share.
@MainActor
final class Box<Value> {
    var value: Value

    init(_ value: Value) {
        self.value = value
    }
}

/// A scripted player whose sends wait on a gate, to hold the queue.
@MainActor
final class SlowScripted: ScriptedPlayerControl {
    let gate: Gate
    var sent: [(ScriptedCommand, ScriptedPlayer)] = []
    private(set) var entered = 0

    init(gate: Gate) {
        self.gate = gate
    }

    func runningInstance(of player: ScriptedPlayer) -> ScriptedPlayerInstance? {
        ScriptedPlayerInstance(player: player, pid: player == .music ? 100 : 200)
    }

    func send(_ command: ScriptedCommand, to instance: ScriptedPlayerInstance) async -> ScriptedSendResult {
        entered += 1
        sent.append((command, instance.player))
        await gate.wait()
        return .sent
    }
}
