//
//  NowPlayingVisualizerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCore
import NotchModuleTestSupport
@testable import NotchNowPlaying
import SwiftUI
import Testing

/// The animated visualizer (NS-MEDIA-007).
@MainActor
@Suite("The animated visualizer")
struct NowPlayingVisualizerTests {
    private static let moving = NowPlayingVisualizerMotion.Conditions(
        style: .bars, playing: true, onScreen: true, reduceMotion: false, lowPower: false, screenLocked: false
    )

    // MARK: The motion rule

    @Test("It moves only while it's on, playing, on screen, with Reduce Motion and Low Power off and the screen unlocked")
    func movesOnlyWhenEveryConditionHolds() {
        #expect(NowPlayingVisualizerMotion.moves(Self.moving))
        var wave = Self.moving
        wave.style = .wave
        #expect(NowPlayingVisualizerMotion.moves(wave))
        let stoppers: [(inout NowPlayingVisualizerMotion.Conditions) -> Void] = [
            { $0.style = .off }, { $0.playing = false }, { $0.onScreen = false },
            { $0.reduceMotion = true }, { $0.lowPower = true }, { $0.screenLocked = true },
        ]
        for stop in stoppers {
            var conditions = Self.moving
            stop(&conditions)
            #expect(!NowPlayingVisualizerMotion.moves(conditions))
        }
    }

    // MARK: The layers

    private func view(reduceMotion: Bool = false, lowPower: Bool = false) -> NowPlayingVisualizerView {
        let view = NowPlayingVisualizerView(frame: CGRect(x: 0, y: 0, width: 18, height: 14))
        view.system = .init(reduceMotion: { reduceMotion }, increaseContrast: { false }, lowPower: { lowPower })
        view.onScreenOverride = true
        return view
    }

    @Test("Bars step together on one clock, 6 times a second, each with its own heights; the wave carries none")
    func barsStepOnTheSharedClock() throws {
        let view = view()
        view.update(style: .bars, playing: true, color: .white)
        #expect(view.isMoving)
        var sequences: [[Double]] = []
        for bar in view.bars {
            let animation = try #require(bar.animation(forKey: NowPlayingVisualizerView.animationKey) as? CAKeyframeAnimation)
            #expect(animation.keyPath == "transform.scale.y")
            #expect(animation.calculationMode == .discrete, "nothing is redrawn between steps")
            #expect(animation.duration == NowPlayingVisualizerMotion.cycleDuration, "one shared clock for every bar")
            #expect(animation.repeatCount == .infinity)
            #expect(animation.preferredFrameRateRange.maximum <= 6, "the render server redraws no faster than the steps")
            let values = (animation.values as? [NSNumber] ?? []).map(\.doubleValue)
            #expect(values.count == NowPlayingVisualizerMotion.stepsPerCycle)
            #expect(animation.keyTimes?.count == values.count + 1)
            #expect(values.allSatisfy { NowPlayingVisualizerMotion.barScales.contains(CGFloat($0)) })
            sequences.append(values)
        }
        #expect(Set(sequences).count == 4, "every bar has its own heights")
        #expect(Double(NowPlayingVisualizerMotion.stepsPerCycle) / NowPlayingVisualizerMotion.cycleDuration <= 6)
        #expect(view.wave.animation(forKey: NowPlayingVisualizerView.animationKey) == nil)
    }

    @Test("The wave steps through its shapes on the same clock; the bars carry none")
    func waveStepsItsPath() throws {
        let view = view()
        view.update(style: .wave, playing: true, color: .white)
        let animation = try #require(view.wave.animation(forKey: NowPlayingVisualizerView.animationKey) as? CAKeyframeAnimation)
        #expect(animation.keyPath == "path")
        #expect(animation.calculationMode == .discrete)
        #expect(animation.duration == NowPlayingVisualizerMotion.cycleDuration)
        #expect(animation.values?.count == NowPlayingVisualizerMotion.stepsPerCycle)
        #expect(animation.preferredFrameRateRange.maximum <= 6)
        #expect(view.bars.allSatisfy { $0.animation(forKey: NowPlayingVisualizerView.animationKey) == nil })
    }

    @Test("Pausing, going off screen, Reduce Motion, Low Power or turning it off leaves it still, at mid height")
    func stillWhenAnyConditionFails() {
        let paused = view()
        paused.update(style: .bars, playing: true, color: .white)
        paused.update(style: .bars, playing: false, color: .white)
        #expect(!paused.isMoving)
        #expect(paused.bars.allSatisfy { abs($0.transform.m22 - NowPlayingVisualizerMotion.stillScale) < 0.001 })

        let hidden = view()
        hidden.update(style: .bars, playing: true, color: .white)
        hidden.onScreenOverride = false
        #expect(!hidden.isMoving)

        let calm = view(reduceMotion: true)
        calm.update(style: .bars, playing: true, color: .white)
        #expect(!calm.isMoving)

        let saving = view(lowPower: true)
        saving.update(style: .wave, playing: true, color: .white)
        #expect(!saving.isMoving)

        let off = view()
        off.update(style: .off, playing: true, color: .white)
        #expect(!off.isMoving)
    }

    @Test("Without a window the view counts as off screen and doesn't move")
    func offScreenWithoutAWindow() {
        let view = NowPlayingVisualizerView(frame: CGRect(x: 0, y: 0, width: 18, height: 14))
        view.system = .init(reduceMotion: { false }, increaseContrast: { false }, lowPower: { false })
        view.update(style: .bars, playing: true, color: .white)
        #expect(!view.isMoving)
    }

    // MARK: No per-frame work

    @Test("No timer, TimelineView or display link anywhere in the visualizer's type tree")
    func noTimerInTheTypeTree() {
        let names = [
            String(reflecting: type(of: NowPlayingVisualizer(style: .bars, playing: true).body)),
            String(reflecting: NowPlayingVisualizerLayers.self),
            String(reflecting: NowPlayingVisualizerLayers.NSViewType.self),
        ] + Mirror(reflecting: view()).children.map { String(reflecting: type(of: $0.value)) }
        for name in names {
            for banned in ["TimelineView", "Timer", "DisplayLink", "CVDisplayLink", "TimelineSchedule"] {
                #expect(!name.contains(banned), "\(name) contains \(banned)")
            }
        }
    }

    // MARK: Settings

    @Test("It's off by default, with artwork in the ear; its choices are stored, loaded and carried by profiles")
    func settingsDefaultsAndStorage() throws {
        let recorder = try ContextRecorder(module: "nowPlaying")
        defer { recorder.tearDown() }
        let module = isolatedModule(adapter: { nil })
        try module.start(context: recorder.context)
        #expect(module.controller?.visualizerStyle == .off)
        #expect(module.controller?.earContent == .artwork)
        #expect(module.controller?.showsVisualizerInEar == false)
        module.stop()

        recorder.store.set("wave", forKey: "Notch.nowPlaying.visualizerStyle")
        recorder.store.set("visualizer", forKey: "Notch.nowPlaying.earContent")
        try module.start(context: recorder.context)
        defer { module.stop() }
        #expect(module.controller?.visualizerStyle == .wave)
        #expect(module.controller?.showsVisualizerInEar == true)
        module.controller?.visualizerStyle = .off
        #expect(module.controller?.showsVisualizerInEar == false, "the ear falls back to artwork while it's off")

        #expect(NowPlayingModule.profileKeys.contains("visualizerStyle") && NowPlayingModule.profileKeys.contains("earContent"))
        #expect(NowPlayingChoice.visualizerStyle.rawValue == "visualizerStyle", "stored keys are never renamed")
        #expect(NowPlayingVisualizerStyle.allCases.map(\.rawValue) == ["off", "bars", "wave"])
    }

    // MARK: The fixture

    @Test("The fixture starts Now Playing on a track with no adapter, playing or paused")
    func fixtureStartsWithoutAnAdapter() throws {
        let recorder = try ContextRecorder(module: "nowPlaying")
        defer { recorder.tearDown() }
        var madeAdapter = false
        let module = NowPlayingModule(fixture: .playing, adapter: {
            madeAdapter = true
            return nil
        })
        try module.start(context: recorder.context)
        defer { module.stop() }
        #expect(!madeAdapter)
        #expect(module.controller?.isPlaying == true)
        #expect(module.controller?.track?.title == "Fixture Track")
        #expect(recorder.published.contains { $0.id.key == NowPlayingActivity.playing })
        #expect(NowPlayingFixture.paused.track.isPlaying == false)
    }

    @Test("The alternating fixture plays in even minutes and pauses in odd ones, switching on the whole minute")
    func alternatingFixtureFollowsTheClock() {
        let even = Date(timeIntervalSince1970: 120 * 60 + 30)
        let odd = Date(timeIntervalSince1970: 121 * 60 + 59.9)
        #expect(NowPlayingFixture.alternatingPlays(at: even))
        #expect(!NowPlayingFixture.alternatingPlays(at: odd))
        #expect(NowPlayingFixture.alternating.track(at: even).isPlaying)
        #expect(!NowPlayingFixture.alternating.track(at: odd).isPlaying)
        #expect(NowPlayingFixture.nextSwitch(after: even) == Date(timeIntervalSince1970: 121 * 60))
        #expect(NowPlayingFixture.nextSwitch(after: Date(timeIntervalSince1970: 121 * 60)) == Date(timeIntervalSince1970: 122 * 60))
        #expect(NowPlayingFixture(rawValue: "alternating") == .alternating)
    }

    @Test("The rotating fixture plays and changes its title every 2 seconds, on the 2-second boundary")
    func rotatingFixtureChangesItsTitle() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let titles = (0 ..< 4).map { NowPlayingFixture.rotating.track(at: start.addingTimeInterval(Double($0))).title }
        #expect(titles[0] == titles[1], "One title for the two seconds inside one interval")
        #expect(titles[2] == titles[3])
        #expect(titles[0] != titles[2], "A new title every 2 seconds")
        #expect(NowPlayingFixture.rotating.track(at: start).isPlaying)
        #expect(NowPlayingFixture.rotating.track(at: start).artist == "Rebrab")
        #expect(NowPlayingFixture.nextChange(of: .rotating, after: start.addingTimeInterval(0.5)) == start.addingTimeInterval(2))
        #expect(NowPlayingFixture.nextChange(of: .rotating, after: start) == start.addingTimeInterval(2))
        #expect(NowPlayingFixture.nextChange(of: .playing, after: start) == nil)
        #expect(NowPlayingFixture.nextChange(of: .alternating, after: start) != nil)
        #expect(NowPlayingFixture(rawValue: "rotating") == .rotating)
        #expect(NowPlayingFixture.playing.track(at: start).title == "Fixture Track", "The others keep their title")
    }
}
