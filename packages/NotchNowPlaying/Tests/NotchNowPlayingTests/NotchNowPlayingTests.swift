//
//  NotchNowPlayingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import NotchCoreUI
import NotchModuleTestSupport
@testable import NotchNowPlaying
import Testing

@MainActor
@Suite("NowPlayingModule", .serialized)
struct NowPlayingModuleTests {
    @Test func declaresItsIDAndPermissions() {
        let module = NowPlayingModule(codeCheck: .skipped)
        #expect(module.id.rawValue == "nowPlaying")
        #expect(module.permissions == [.automation(bundleIdentifier: "com.apple.Music"), .automation(bundleIdentifier: "com.spotify.client")])
    }

    @Test func declaresItsStaticMetadata() {
        #expect(NowPlayingModule.moduleID.rawValue == "nowPlaying")
        #expect(NowPlayingModule(codeCheck: .skipped).id == NowPlayingModule.moduleID)
        #expect(NowPlayingModule.networkHosts == ["musicbrainz.org", "coverartarchive.org"])
        #expect(NowPlayingModule.worksWithoutNetwork)
        #expect(NowPlayingModule.acknowledgement?.text.contains("BSD 3-Clause") == true)
        #expect(NowPlayingModule.acknowledgement?.url?.host() == "github.com")
        #expect(!NowPlayingModule.acceptsDrops)
    }

    @Test func withoutAnAdapterStartWarnsAndStartsNothing() throws {
        let recorder = try ContextRecorder(module: "nowPlaying")
        defer { recorder.tearDown() }
        let module = isolatedModule(adapter: { nil })

        try module.start(context: recorder.context)
        defer { module.stop() }

        #expect(recorder.logs.first?.level == .warning)
        #expect(recorder.logs.contains { $0.message == "Now Playing uses the scripted route (noAdapter)" })
        #expect(module.adapter == nil)
        #expect(recorder.published.isEmpty)
        #expect(recorder.ended.isEmpty)
        #expect(recorder.permissionRequests.isEmpty)
        #expect(recorder.networkReads == 0)
        module.stop()
    }

    @Test func theTrackBannerIsOffAndHidingWhilePausedOnByDefault() throws {
        let recorder = try ContextRecorder(module: "nowPlaying")
        defer { recorder.tearDown() }
        let module = isolatedModule(adapter: { nil })

        try module.start(context: recorder.context)
        defer { module.stop() }
        #expect(module.controller?.showsTrackBanner == false, "§8: a banner costs about 190 wakeups")
        #expect(module.controller?.hidesWhilePaused == true)
        module.stop()

        recorder.store.set(true, forKey: "Notch.nowPlaying.showsTrackBanner")
        try module.start(context: recorder.context)
        #expect(module.controller?.showsTrackBanner == true, "a user who turns it on keeps it")
        module.stop()
    }

    @Test func savingASettingStoresOnlyThatKey() throws {
        let recorder = try ContextRecorder(module: "nowPlaying")
        defer { recorder.tearDown() }

        NowPlayingModule.save(.hidesWhilePaused, false, to: recorder.context.defaults)

        #expect(recorder.store.object(forKey: "Notch.nowPlaying.hidesWhilePaused") as? Bool == false)
        #expect(recorder.store.object(forKey: "Notch.nowPlaying.showsTrackBanner") == nil, "the banner keeps following its default")
    }

    @Test func theDefaultModuleFindsNoAdapterOutsideTheApp() throws {
        let recorder = try ContextRecorder(module: "nowPlaying")
        defer { recorder.tearDown() }
        let module = isolatedModule(adapter: { AdapterCommand.stream(options: ["--micros"]).map { AdapterSupervisor(command: $0, codeCheck: .skipped) } })

        try module.start(context: recorder.context)
        defer { module.stop() }

        #expect(module.adapter == nil)
        module.stop()
    }

    @Test func creatingTheModuleStartsNoAdapter() {
        var made = 0
        _ = isolatedModule(adapter: {
            made += 1
            return nil
        })

        #expect(made == 0)
    }

    @Test func startRunsTheAdapterAndStopEndsIt() throws {
        let recorder = try ContextRecorder(module: "nowPlaying")
        defer { recorder.tearDown() }
        let launcher = FakeLauncher()
        let command = AdapterCommand(executable: "/usr/bin/perl", arguments: ["stream"], environment: [:])
        let module = isolatedModule(adapter: {
            AdapterSupervisor(command: command, codeCheck: .skipped, launcher: launcher, schedule: ManualSchedule().schedule)
        })

        try module.start(context: recorder.context)
        defer { module.stop() }
        let adapter = try #require(module.adapter)
        #expect(launcher.children.count == 1)
        #expect(adapter.state == .running(launcher.children[0].pid))
        #expect(recorder.logs.map(\.message).contains("started"))

        module.stop()

        #expect(launcher.children[0].stopCount == 1)
        #expect(adapter.state == .idle)
        #expect(module.adapter == nil)
    }

    @Test func theModuleLogsWhatItsAdapterReports() throws {
        let recorder = try ContextRecorder(module: "nowPlaying")
        defer { recorder.tearDown() }
        let launcher = FakeLauncher()
        launcher.error = AdapterLaunchError(code: ENOENT)
        let command = AdapterCommand(executable: "/nonexistent", arguments: [], environment: [:])
        let module = isolatedModule(adapter: {
            AdapterSupervisor(command: command, codeCheck: .skipped, launcher: launcher, schedule: ManualSchedule().schedule)
        })

        try module.start(context: recorder.context)
        defer { module.stop() }

        #expect(recorder.logs.contains { $0.level == .error && $0.message.hasPrefix("adapter didn't start") })
        module.stop()
    }

    @Test func aSkippedCodeCheckIsLogged() throws {
        let recorder = try ContextRecorder(module: "nowPlaying")
        defer { recorder.tearDown() }
        let launcher = FakeLauncher()
        let command = AdapterCommand(executable: "/usr/bin/perl", arguments: ["stream"], environment: [:])
        let module = isolatedModule(codeCheckIsSkipped: true) {
            AdapterSupervisor(command: command, codeCheck: .skipped, launcher: launcher, schedule: ManualSchedule().schedule)
        }

        try module.start(context: recorder.context)
        defer { module.stop() }

        #expect(recorder.logs.contains { $0.level == .warning && $0.message.contains("code check is skipped") })
        module.stop()
    }

    @Test func sleepAndWakeNotificationsStopAndRestartTheAdapterUntilStop() async throws {
        let recorder = try ContextRecorder(module: "nowPlaying")
        defer { recorder.tearDown() }
        let launcher = FakeLauncher()
        let command = AdapterCommand(executable: "/usr/bin/perl", arguments: ["stream"], environment: [:])
        let module = isolatedModule {
            AdapterSupervisor(command: command, codeCheck: .skipped, launcher: launcher, schedule: ManualSchedule().schedule)
        }
        let center = NSWorkspace.shared.notificationCenter

        try module.start(context: recorder.context)
        defer { module.stop() }
        let adapter = try #require(module.adapter)
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        await settle()
        #expect(launcher.children[0].stopCount == 1)
        #expect(adapter.state == .suspended)

        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        await settle()
        #expect(launcher.children.count == 2)
        #expect(adapter.state == .running(launcher.children[1].pid))

        module.stop()
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        await settle()
        #expect(launcher.children.count == 2)
        #expect(launcher.children[1].stopCount == 1)
        #expect(adapter.state == .idle)
    }

    @Test func aLineSummaryNamesKeysAndSizesButNoValues() throws {
        let payload: [String: Any] = ["type": "data", "diff": false, "payload": ["title": "Secret Song", "artworkData": "QUJD"]]
        let line = try JSONSerialization.data(withJSONObject: payload)

        let summary = AdapterLineSummary.describe(line)

        #expect(summary == "\(line.count) bytes, keys [\"diff\", \"payload\", \"type\"], payload keys [\"artworkData\", \"title\"], artworkData 4 characters")
        #expect(!summary.contains("Secret"))
        #expect(AdapterLineSummary.describe(Data("null".utf8)) == "4 bytes, not a JSON object")
    }

    @Test func drawsOnlyItsOwnActivitiesWhileRunning() throws {
        let recorder = try ContextRecorder(module: "nowPlaying")
        defer { recorder.tearDown() }
        let module = isolatedModule(adapter: { nil })
        #expect(module.compactView(for: ActivityID(module: "nowPlaying", key: "playing"), lane: .trailing) == nil)
        #expect(module.trayWidgets.isEmpty, "no widget before it runs")

        try module.start(context: recorder.context)
        defer { module.stop() }

        #expect(module.trayWidgets.map(\.key) == [NowPlayingModule.musicWidget, NowPlayingModule.vinylWidget])
        #expect(NowPlayingModule.musicWidget == "music", "stored in the user's choice, so never renamed")
        #expect(module.controller?.tintsFromArtwork == true, "the tint is on by default")
        #expect(module.controller?.usesVividColors == false, "Vivid is off by default")
        #expect(NowPlayingSetting.tintsFromArtwork.rawValue == "tintsFromArtwork" && NowPlayingSetting.usesVividColors.rawValue == "usesVividColors")
        #expect(NowPlayingModule.vinylWidget == "vinyl")

        #expect(module.compactView(for: ActivityID(module: "nowPlaying", key: "playing"), lane: .trailing) != nil)
        #expect(module.compactView(for: ActivityID(module: "nowPlaying", key: "demo"), lane: .trailing) != nil)
        #expect(module.compactView(for: ActivityID(module: "nowPlaying", key: "playing"), lane: .center) != nil, "the Capsule's pill")
        #expect(module.compactView(for: ActivityID(module: "otherModule", key: "playing"), lane: .trailing) == nil)
        #expect(module.bannerView(for: ActivityID(module: "nowPlaying", key: "track")) != nil)
        #expect(module.previewView(for: ActivityID(module: "nowPlaying", key: "playing")) != nil, "the hover preview")
        #expect(module.previewView(for: ActivityID(module: "nowPlaying", key: "track")) == nil, "the banner has none")
        #expect(module.previewView(for: ActivityID(module: "otherModule", key: "playing")) == nil)
        #expect(module.bannerView(for: ActivityID(module: "nowPlaying", key: "playing")) == nil)
        #expect(module.trayPage?.id == "nowPlaying")
        #expect(module.settingsView() != nil)
        module.stop()
        #expect(module.trayPage == nil)
    }
    @Test func theShippedModuleFactorySharesOneStreamGate() {
        let first = NowPlayingModule(codeCheck: .skipped)
        let second = NowPlayingModule(codeCheck: .skipped)
        #expect(first.launchGate != nil && first.launchGate === second.launchGate)
    }

    @Test(arguments: [false, true])
    func aReplacementModuleWaitsForTheRetiringStream(timesOut: Bool) async throws {
        let recorder = try ContextRecorder(module: "nowPlaying")
        defer { recorder.tearDown() }
        let lifetime = AdapterStreamGate()
        let launcher = FakeLauncher()
        let schedule = ManualSchedule()
        func makeModule() -> NowPlayingModule {
            let module = isolatedModule {
                AdapterSupervisor(
                    command: AdapterCommand(executable: "/fixture", arguments: [], environment: [:]),
                    codeCheck: .skipped, launcher: launcher, schedule: schedule.schedule
                )
            }
            module.launchGate = lifetime
            return module
        }
        var first: NowPlayingModule? = makeModule()
        try first?.start(context: recorder.context)
        let child = try #require(launcher.children.first)
        if timesOut {
            schedule.fire(AdapterSupervisor.startupTimeout)
            await settle()
        }
        first?.stop()
        first = nil
        #expect(child.stopCount == 1)

        let second = makeModule()
        try second.start(context: recorder.context)
        defer { second.stop() }
        #expect(launcher.children.count == 1)
        child.finish(.exited(0))
        await settle()
        #expect(launcher.children.count == 2)
    }
}

/// A module whose controller hears no real player notification and sees no running player,
/// so nothing on this Mac reaches the test.
@MainActor
func isolatedModule(
    codeCheckIsSkipped: Bool = false,
    adapter: @escaping @MainActor () -> AdapterSupervisor?
) -> NowPlayingModule {
    NowPlayingModule(
        codeCheckIsSkipped: codeCheckIsSkipped,
        services: { context, runner, scripted in
            var services = NowPlayingServices.from(context, runner: runner, scripted: scripted)
            services.announcements = FakeAnnouncements()
            services.runningPlayers = { [] }
            return services
        },
        adapter: adapter
    )
}
