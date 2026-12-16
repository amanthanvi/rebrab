//
//  NowPlayingModule.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
import SwiftUI

/// The Now Playing module (S3): the current track, artwork and playback controls in the
/// notch, read through the MediaRemote adapter, with Apple events to Music and Spotify as
/// the fallback (ADR 0016 §3 and §4).
///
/// The adapter starts with the module, stops with it, for system sleep and at quit, and
/// gives up after five failed tries in a row; each launch first checks its code. When it is
/// missing or gives up, or the route closes without it exiting, the scripted route takes
/// over: Music and Spotify's own notifications for what plays, and Apple event commands,
/// which ask for Automation the first time.
@MainActor
public final class NowPlayingModule: NotchModule {
    public static let moduleID: ModuleID = "nowPlaying"
    // Only the host's optional artwork lookup can use these origins.
    public static let networkHosts = ["musicbrainz.org", "coverartarchive.org"]
    public static let worksWithoutNetwork = true
    // The scripted route asks only on a deliberate transport command.
    public var permissionsAtStart: [NotchPermission] { [] }
    public let permissions: [NotchPermission] = [
        .automation(bundleIdentifier: "com.apple.Music"),
        .automation(bundleIdentifier: "com.spotify.client"),
    ]
    public static let acknowledgement: NotchAcknowledgement? = NotchAcknowledgement(
        text: String(localized: "Now Playing runs mediaremote-adapter by Jonas van den Berg and contributors, licensed under the BSD 3-Clause License."),
        url: URL(string: "https://github.com/ungive/mediaremote-adapter")
    )

    /// Stored settings, under the module's own defaults namespace.
    enum SettingKey {
        static let hidesWhilePaused = NowPlayingSetting.hidesWhilePaused.rawValue
        static let showsTrackBanner = NowPlayingSetting.showsTrackBanner.rawValue
        static let tintsFromArtwork = NowPlayingSetting.tintsFromArtwork.rawValue
        static let usesVividColors = NowPlayingSetting.usesVividColors.rawValue
    }

    private let makeAdapter: @MainActor () -> AdapterSupervisor?
    private let makeRunner: @MainActor () -> AdapterCommandRunner?
    private let codeCheckIsSkipped: Bool
    private let scripted: (any ScriptedPlayerControl)?
    private let forcedReason: NowPlayingController.MissingReason?
    private let fixture: NowPlayingFixture?
    private let makeServices: (@MainActor (NotchModuleContext, AdapterCommandRunner?, (any ScriptedPlayerControl)?) -> NowPlayingServices)?
    private static let appLaunchGate = AdapterStreamGate()
    var launchGate: AdapterStreamGate?
    private var context: NotchModuleContext?
    private var powerObservers: [any NSObjectProtocol] = []

    /// The running adapter's supervisor, nil while the module is off or the build has no adapter.
    public private(set) var adapter: AdapterSupervisor?
    /// What Now Playing knows, nil while the module is off.
    public private(set) var controller: NowPlayingController?

    /// A module that runs the adapter embedded in the app, checked by `codeCheck` before
    /// each launch, with `scripted` as the fallback. `forcesAdapterGiveUp` (a Debug launch
    /// option) starts on the scripted route as if the adapter had given up.
    public convenience init(
        codeCheck: AdapterCodeCheck,
        scripted: (any ScriptedPlayerControl)? = nil,
        forcesAdapterGiveUp: Bool = false,
        fixture: NowPlayingFixture? = nil
    ) {
        let stream = AdapterCommand.stream(options: ["--micros"])
        self.init(
            codeCheckIsSkipped: codeCheck.isSkipped,
            scripted: scripted,
            forcedReason: forcesAdapterGiveUp ? .adapterGaveUp : nil,
            fixture: fixture,
            runner: { stream.flatMap { AdapterCommandRunner(stream: $0, codeCheck: codeCheck) } },
            adapter: { stream.map { AdapterSupervisor(command: $0, codeCheck: codeCheck) } }
        )
        launchGate = Self.appLaunchGate
    }

    /// A module whose `start` takes its adapter from `adapter`; nil means the build has none.
    public init(
        codeCheckIsSkipped: Bool = false,
        scripted: (any ScriptedPlayerControl)? = nil,
        forcedReason: NowPlayingController.MissingReason? = nil,
        fixture: NowPlayingFixture? = nil,
        runner: @escaping @MainActor () -> AdapterCommandRunner? = { nil },
        services: (@MainActor (NotchModuleContext, AdapterCommandRunner?, (any ScriptedPlayerControl)?) -> NowPlayingServices)? = nil,
        adapter: @escaping @MainActor () -> AdapterSupervisor?
    ) {
        self.codeCheckIsSkipped = codeCheckIsSkipped
        self.scripted = scripted
        self.forcedReason = forcedReason
        self.fixture = fixture
        makeRunner = runner
        makeServices = services
        makeAdapter = adapter
    }

    public func start(context: NotchModuleContext) throws {
        self.context = context
        if let fixture {
            // Debug's fixture: no adapter, runner, announcements or scripted route.
            let services = makeServices?(context, nil, nil) ?? NowPlayingServices.from(context, runner: nil, scripted: nil)
            let controller = NowPlayingController(adapter: nil, services: services)
            Self.loadSettings(into: controller, from: context.defaults)
            self.controller = controller
            controller.startFixture(fixture)
            context.log(.notice, "started on the \(fixture.rawValue) fixture")
            return
        }
        let adapter = forcedReason == nil ? makeAdapter() : nil
        if adapter == nil, forcedReason == nil {
            context.log(.warning, "started without the MediaRemote adapter, which this build lacks")
        }
        if adapter != nil, codeCheckIsSkipped {
            context.log(.warning, "the adapter's code check is skipped: this build has no signing team")
        }
        if let adapter {
            adapter.launchGate = launchGate
            adapter.log = { level, message in context.log(level, message) }
            #if DEBUG
                // The first lines only: describing one parses it again on the main thread.
                var described = 0
                adapter.onLine = { line in
                    guard described < 5 else { return }
                    described += 1
                    context.log(.debug, "adapter line: \(AdapterLineSummary.describe(line))")
                }
            #endif
        }
        self.adapter = adapter
        var runner = adapter == nil ? nil : makeRunner()
        runner?.onRefused = { reason in
            Task { @MainActor in context.log(.warning, "the adapter's command was refused by its code check: \(reason)") }
        }
        let services = makeServices?(context, runner, scripted) ?? NowPlayingServices.from(context, runner: runner, scripted: scripted)
        let controller = NowPlayingController(adapter: adapter, services: services, forcedReason: forcedReason)
        Self.loadSettings(into: controller, from: context.defaults)
        self.controller = controller
        observePower()
        controller.start()
        context.log(.notice, "started")
    }

    public func stop() {
        let center = NSWorkspace.shared.notificationCenter
        for observer in powerObservers {
            center.removeObserver(observer)
        }
        powerObservers = []
        controller?.stop()
        controller = nil
        adapter = nil
        context = nil
    }

    // MARK: Views

    public func compactView(for activity: ActivityID, lane: ActivityLane) -> AnyView? {
        // "demo" is the suite's Debug demo activity (-RebrabNotchDemoActivity nowPlaying).
        guard activity.module == id, [NowPlayingActivity.playing, "demo"].contains(activity.key), let controller else { return nil }
        // The Capsule's pill is wider than an ear: it has room for the title.
        if lane == .center {
            return AnyView(NowPlayingCapsuleView(controller: controller))
        }
        return AnyView(NowPlayingCompactView(controller: controller))
    }

    public func bannerView(for activity: ActivityID) -> AnyView? {
        guard activity.module == id, activity.key == NowPlayingActivity.banner, let controller else { return nil }
        return AnyView(NowPlayingBannerView(controller: controller))
    }

    /// The preview while the pointer rests on the ear: the playing activity, or the demo one.
    public func previewView(for activity: ActivityID) -> AnyView? {
        guard activity.module == id, [NowPlayingActivity.playing, "demo"].contains(activity.key), let controller else { return nil }
        return AnyView(NowPlayingPreviewView(controller: controller))
    }

    public var trayPage: NotchTrayPage? {
        guard let controller else { return nil }
        return NotchTrayPage(id: id, title: String(localized: "Now Playing"), systemImage: "music.note") {
            AnyView(NowPlayingTrayView(controller: controller))
        }
    }

    /// The music widget for a side of the tray's Widgets page.
    public var trayWidgets: [NotchTrayWidget] {
        guard let controller else { return [] }
        let music = NotchTrayWidget(key: NowPlayingModule.musicWidget, title: String(localized: "Music"), systemImage: "music.note") { style in
            AnyView(NowPlayingMusicWidget(controller: controller, style: style))
        }
        let vinyl = NotchTrayWidget(key: NowPlayingModule.vinylWidget, title: String(localized: "Vinyl"), systemImage: "opticaldisc") { style in
            AnyView(NowPlayingVinylWidget(controller: controller, style: style))
        }
        return [music, vinyl]
    }

    /// What a profile's notch part may carry: how Now Playing looks, never what plays.
    public static var profileKeys: [String] {
        [NowPlayingSetting.hidesWhilePaused, .showsTrackBanner, .tintsFromArtwork, .usesVividColors].map(\.rawValue)
            + NowPlayingChoice.allCases.map(\.rawValue)
    }

    /// The widgets' keys, as stored in the user's choice.
    public static let musicWidget = "music"
    public static let vinylWidget = "vinyl"

    public func settingsView() -> AnyView? {
        guard let controller, let defaults = context?.defaults else { return nil }
        return AnyView(NowPlayingSettingsView(
            controller: controller,
            save: { setting, value in Self.save(setting, value, to: defaults) },
            saveChoice: { choice, value in defaults.set(value, forKey: choice.rawValue) }
        ))
    }

    /// Reads the stored settings into a new controller; a key never stored keeps its default.
    static func loadSettings(into controller: NowPlayingController, from defaults: NotchDefaults) {
        controller.hidesWhilePaused = defaults.bool(forKey: SettingKey.hidesWhilePaused, default: true)
        controller.showsTrackBanner = defaults.bool(forKey: SettingKey.showsTrackBanner, default: NowPlayingController.showsTrackBannerByDefault)
        controller.tintsFromArtwork = defaults.bool(forKey: SettingKey.tintsFromArtwork, default: true)
        controller.usesVividColors = defaults.bool(forKey: SettingKey.usesVividColors, default: false)
        controller.visualizerStyle = defaults.string(forKey: NowPlayingChoice.visualizerStyle.rawValue)
            .flatMap(NowPlayingVisualizerStyle.init(rawValue:)) ?? .off
        controller.earContent = defaults.string(forKey: NowPlayingChoice.earContent.rawValue)
            .flatMap(NowPlayingEarContent.init(rawValue:)) ?? .artwork
    }

    /// Stores one setting: only the key that changed, so the other keeps its default.
    public static func save(_ setting: NowPlayingSetting, _ value: Bool, to defaults: NotchDefaults) {
        defaults.set(value, forKey: setting.rawValue)
    }

    private func observePower() {
        let center = NSWorkspace.shared.notificationCenter
        powerObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.adapter?.systemWillSleep() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.adapter?.systemDidWake() }
            },
        ]
    }
}
