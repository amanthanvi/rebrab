//
//  NowPlayingTargetTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
@testable import NotchNowPlaying
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct NowPlayingTargetTests {
    @Test func seekInputsStayWithTheirRenderedTrack() async {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        defer { controller.stop() }
        let seeker = ScrubberSeeker.wired(to: controller, settle: .seconds(30))
        let empty = seeker.render(position: 0, duration: 0)
        await harness.emit(samplePayload())
        let a = seeker.render(position: 30, duration: 200)
        seeker.valueSet(64, rendered: empty)
        #expect(seeker.dragged == nil, "An edit that had no track can't borrow the current one")

        seeker.valueSet(50, rendered: a)
        let held = seeker.render(position: 30, duration: 200)
        await harness.emit(samplePayload(title: "Song B"))
        seeker.valueSet(51, rendered: held)
        #expect(seeker.dragged == nil, "A step calculated from A's held position is discarded")

        let b = seeker.render(position: 30, duration: 200)
        let pointer = UUID()
        seeker.valueSet(17, rendered: b, pointer: pointer)
        seeker.editingChanged(true, rendered: b, pointer: pointer)
        seeker.editingChanged(false, rendered: b, pointer: pointer)
        await settle()
        #expect(harness.adapterRuns == [["seek", "17000000"]], "A binding write before drag start belongs to this render")
    }

    @Test(arguments: [false, true])
    func aClickSeeksOnceAcrossCallbackTurns(valueFirst: Bool) async {
        let target = NowPlayingSeekTarget(press: .init(route: .adapter, player: nil, instance: nil, session: 0), revision: 0)
        var sent: [Double] = []
        var targets: [NowPlayingSeekTarget] = []
        let seeker = ScrubberSeeker(settle: .seconds(30), currentTarget: { target }) { position, captured in
            sent.append(position)
            targets.append(captured)
        }
        let rendered = seeker.render(position: 15, duration: 100)
        let pointer = UUID()
        if valueFirst { seeker.valueSet(42, rendered: rendered, pointer: pointer) }
        await settle()
        seeker.editingChanged(true, rendered: rendered, pointer: pointer)
        await settle()
        if !valueFirst { seeker.valueSet(42, rendered: rendered, pointer: pointer) }
        await settle()
        seeker.editingChanged(false, rendered: rendered, pointer: pointer)
        await settle()
        #expect(sent == [42])
        #expect(targets == [target])
    }

    @Test func aClickReleaseCannotBorrowAnEarlierStep() async {
        let target = NowPlayingSeekTarget(press: .init(route: .adapter, player: nil, instance: nil, session: 0), revision: 0)
        var sent: [Double] = []
        let seeker = ScrubberSeeker(settle: .seconds(30), currentTarget: { target }) { position, _ in sent.append(position) }
        seeker.valueSet(44, rendered: seeker.render(position: 15, duration: 100))
        let rendered = seeker.render(position: 15, duration: 100)
        #expect(rendered.position == 44)
        let pointer = UUID()
        seeker.editingChanged(true, rendered: rendered, pointer: pointer)
        seeker.editingChanged(false, rendered: rendered, pointer: pointer)
        await settle()
        #expect(sent.isEmpty)
    }

    @Test func anEqualValuedStepOutlivesAnOlderCompletion() async {
        let target = NowPlayingSeekTarget(press: .init(route: .adapter, player: nil, instance: nil, session: 0), revision: 0)
        let gate = Gate()
        let seeker = ScrubberSeeker(settle: .seconds(30), currentTarget: { target }) { _, _ in await gate.wait() }
        let rendered = seeker.render(position: 0, duration: 100)
        let pointer = UUID()
        seeker.editingChanged(true, rendered: rendered, pointer: pointer)
        seeker.valueSet(30, rendered: rendered, pointer: pointer)
        seeker.editingChanged(false, rendered: rendered, pointer: pointer)
        #expect(gate.entered == 1)

        seeker.valueSet(30, rendered: rendered)
        gate.open()
        await settle()
        #expect(seeker.dragged == 30)
        seeker.cancel()
    }

    enum Change: Sendable, CaseIterable {
        case disappearance, pid, contentID, uniqueID, numericID, source, title
    }

    @Test(arguments: Change.allCases)
    func seekTargetRejectsObservedRoundTrip(change: Change) async throws {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        defer { controller.stop() }
        var a = samplePayload()
        a["processIdentifier"] = 42
        a["contentItemIdentifier"] = "content"
        a["uniqueIdentifier"] = change == .numericID ? 2_147_483_648 as Any : "unique"
        await harness.emit(a)
        let target = try #require(controller.currentSeekTarget)

        switch change {
        case .disappearance:
            await harness.emit([:])
            #expect(controller.currentSeekTarget == nil)
            await harness.emit(a)
        case .pid: await harness.emit(["processIdentifier": 43], diff: true)
        case .contentID: await harness.emit(["contentItemIdentifier": "next"], diff: true)
        case .uniqueID: await harness.emit(["uniqueIdentifier": "next"], diff: true)
        case .numericID: await harness.emit(["uniqueIdentifier": 2_147_483_649], diff: true)
        case .source: await harness.emit(["bundleIdentifier": "fixture.helper"], diff: true)
        case .title: await harness.emit(["title": "Replacement"], diff: true)
        }
        await controller.seek(to: 30, for: target)
        #expect(harness.adapterRuns.isEmpty)
        await controller.seek(to: 30)
        #expect(harness.adapterRuns == [["seek", "30000000"]])
    }

    @Test func seekDragAcceptsProgressPauseAndArtworkUpdates() async throws {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        defer { controller.stop() }
        await harness.emit(samplePayload())
        let seeker = ScrubberSeeker.wired(to: controller, settle: .seconds(30))
        let rendered = seeker.render(position: 30, duration: 200)
        let pointer = UUID()
        seeker.editingChanged(true, rendered: rendered, pointer: pointer)
        seeker.valueSet(70, rendered: rendered, pointer: pointer)
        await harness.emit(["elapsedTimeMicros": 35_000_000, "timestampEpochMicros": 1_800_000_001_000_000], diff: true)
        await harness.emit(["playing": false, "playbackRate": 0.5], diff: true)
        let artwork = Data([1, 2, 3])
        await harness.emit(["artworkData": artwork.base64EncodedString()], diff: true)
        #expect(controller.track?.elapsed == 35)
        #expect(controller.track?.playbackRate == 0.5)
        #expect(controller.track?.isPlaying == false)
        #expect(controller.track?.artworkID == NowPlayingTrack.artworkID(for: artwork))
        seeker.editingChanged(false, rendered: rendered, pointer: pointer)
        await settle()
        #expect(harness.adapterRuns == [["seek", "70000000"]])
    }

    private func spotify(length: Double = 180, position: Double? = 10, title: String = "Fixture") -> PlayerAnnouncement {
        PlayerAnnouncement(
            player: .spotify,
            fields: .init(name: title, state: "Playing", lengthMillis: length * 1_000, position: position),
            at: Date(timeIntervalSince1970: 10_000)
        )
    }

    @Test func seekDropsAfterSameAppRelaunch() async throws {
        let harness = ControllerHarness()
        harness.running = [.spotify]
        let controller = harness.controller(adapter: false)
        controller.start()
        defer { controller.stop() }
        controller.receive(spotify())
        let old = try #require(controller.currentSeekTarget)
        harness.scripted.instances[.spotify] = .init(player: .spotify, pid: 201)
        await controller.seek(to: 10, for: old)
        #expect(harness.requests.isEmpty)
        #expect(harness.scripted.sent.isEmpty)
    }

    @Test(arguments: [false, true])
    func cachedAnnouncementDoesNotFollowAReplacementProcess(reportQuit: Bool) async {
        let harness = ControllerHarness()
        harness.running = [.spotify]
        let controller = harness.controller()
        controller.start()
        defer { controller.stop() }
        harness.scripted.instances[.spotify] = .init(player: .spotify, pid: 100)
        controller.receive(spotify())
        harness.scripted.instances[.spotify] = .init(player: .spotify, pid: 101)
        if reportQuit {
            harness.announcer.onPlayerQuit?(ScriptedPlayer.spotify.bundleIdentifier, 100)
            controller.runningPlayersChanged()
        }
        controller.enterScriptedRoute(.adapterGaveUp)
        #expect(controller.scriptedInstance?.pid == 101)
        #expect(controller.track == nil)
        await controller.seek(to: 30)
        #expect(harness.requests.isEmpty)
        #expect(harness.scripted.sent.isEmpty)
        controller.receive(spotify(title: "New playback"))
        await controller.seek(to: 30)
        #expect(harness.scripted.sentInstances.map(\.pid) == [101])
    }

    @Test(arguments: [false, true])
    func scriptedControlsNameTheDestinationBeforeSending(alreadyGranted: Bool) async {
        let harness = ControllerHarness()
        let permission = NotchPermission.automation(bundleIdentifier: ScriptedPlayer.spotify.bundleIdentifier)
        if alreadyGranted { harness.statuses[permission] = .granted }
        harness.running = [.spotify]
        let controller = harness.controller()
        controller.start()
        defer { controller.stop() }
        let adapterPress = controller.currentPress
        controller.enterScriptedRoute(.adapterGaveUp)
        await settle()
        let named = controller.currentPress
        #expect(named.destinationName == "Spotify")
        #expect(NowPlayingControlName.next.label(in: named.destinationName) == "Next in Spotify")
        #expect(harness.requests.isEmpty)
        #expect(harness.scripted.sent.isEmpty)
        await controller.transport(.nextTrack, pressedFor: adapterPress)
        #expect(harness.requests.isEmpty)
        #expect(harness.scripted.sent.isEmpty)
        #expect(harness.adapterRuns.isEmpty)
        await controller.transport(.nextTrack, pressedFor: named)
        #expect(harness.requests == (alreadyGranted ? [] : [permission]))
        #expect(harness.scripted.sentInstances == [.init(player: .spotify, pid: 200)])
    }

    @Test func aStaleNamedPressCannotRequestConsent() async {
        let harness = ControllerHarness()
        harness.running = [.spotify]
        let controller = harness.controller(adapter: false)
        controller.start()
        defer { controller.stop() }
        let old = controller.currentPress
        harness.scripted.instances[.spotify] = .init(player: .spotify, pid: 201)
        await controller.transport(.nextTrack, pressedFor: old)
        #expect(harness.requests.isEmpty)
        #expect(harness.scripted.sent.isEmpty)
    }

    enum PromptChange: Sendable, CaseIterable {
        case shorter, positionLost, trackChanged, instanceChanged
    }

    @Test(arguments: PromptChange.allCases)
    func scriptedSeekRechecksTrackAfterAutomationAnswer(change: PromptChange) async {
        let harness = ControllerHarness()
        harness.running = [.spotify]
        let gate = Gate()
        var services = harness.services
        services.requestPermission = { _ in await gate.wait(); return true }
        let controller = NowPlayingController(adapter: nil, services: services)
        controller.start()
        defer { controller.stop() }
        controller.receive(spotify())
        let seek = Task { await controller.seek(to: 150) }
        while gate.entered == 0 { await Task.yield() }
        switch change {
        case .shorter: controller.receive(spotify(length: 32))
        case .positionLost: controller.receive(spotify(position: nil))
        case .trackChanged: controller.receive(spotify(title: "Replacement"))
        case .instanceChanged: harness.scripted.instances[.spotify] = .init(player: .spotify, pid: 201)
        }
        gate.open()
        await seek.value
        let expected: [ScriptedCommand] = if case .shorter = change { [.seek(32)] } else { [] }
        #expect(harness.scripted.sent.map(\.0) == expected)
    }

    /// A started controller on a first payload, whose adapter sends wait on the gate; every run is recorded.
    private func controllerHoldingSends(_ harness: ControllerHarness) async -> (gate: Gate, controller: NowPlayingController) {
        let gate = Gate()
        var services = harness.services
        services.runAdapter = { args in
            harness.adapterRuns.append(args)
            if args.first == "send" { await gate.wait() }
            return .exited(0)
        }
        let controller = NowPlayingController(adapter: harness.supervisor(), services: services)
        controller.start()
        await harness.emit(samplePayload())
        return (gate, controller)
    }

    @Test func queuedSeekRechecksTheTrackAtDispatch() async throws {
        let harness = ControllerHarness()
        let (gate, controller) = await controllerHoldingSends(harness)
        defer { controller.stop() }
        let handoff = Task { await controller.nextTrack() }
        while gate.entered == 0 { await Task.yield() }
        let target = try #require(controller.currentSeekTarget)
        let queued = Task { await controller.seek(to: 71, for: target) }
        while controller.commands.waitingCount == 0 { await Task.yield() }
        await harness.emit(samplePayload(title: "Replacement"))
        gate.open()
        _ = await (handoff.value, queued.value)
        #expect(harness.adapterRuns == [["send", "4"]])
    }

    @Test func anOldSeekSubmittedLastCannotReplaceTheCurrentSeek() async throws {
        let harness = ControllerHarness()
        let (gate, controller) = await controllerHoldingSends(harness)
        defer { controller.stop() }
        let old = try #require(controller.currentSeekTarget)
        let handoff = Task.immediate { await controller.nextTrack() }
        #expect(await gate.entersBeforeTimeout())
        await harness.emit(samplePayload(title: "Replacement"))
        let current = Task.immediate { await controller.seek(to: 71) }
        #expect(controller.commands.waitingCount == 1)
        let stale = Task.immediate { await controller.seek(to: 20, for: old) }
        let otherRoute = NowPlayingPress(route: .scripted, player: .music, instance: nil, session: controller.currentPress.session)
        let wrong = Task.immediate {
            await controller.seek(to: 20, for: NowPlayingSeekTarget(press: otherRoute, revision: controller.playbackRevision))
        }
        gate.open()
        _ = await (handoff.value, current.value, stale.value, wrong.value)
        #expect(harness.adapterRuns == [["send", "4"], ["seek", "71000000"]])
    }

    @Test func aGrantedSeekStillRechecksAtDispatch() async {
        let harness = ControllerHarness()
        harness.running = [.spotify]
        let box = ControllerBox()
        var changesTrack = false
        var services = harness.services
        services.permissionStatus = { _ in
            if changesTrack {
                changesTrack = false
                box.controller?.receive(self.spotify(title: "Replacement"))
            }
            return .granted
        }
        let controller = NowPlayingController(adapter: nil, services: services)
        box.controller = controller
        controller.start()
        defer { controller.stop() }
        controller.receive(spotify())
        changesTrack = true
        await controller.seek(to: 70)
        #expect(controller.track?.title == "Replacement")
        #expect(harness.requests.isEmpty)
        #expect(harness.scripted.sent.isEmpty)
    }

    @Test func adapterPlayerQuitClearsTrack() async {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        defer { controller.stop() }
        var track = samplePayload()
        track["processIdentifier"] = 44
        await harness.emit(track)
        harness.announcer.onPlayerQuit?("fixture.unrelated", 46)
        #expect(controller.track?.title == "Song A")
        harness.announcer.onPlayerQuit?("com.apple.Safari", 45)
        #expect(controller.track == nil)
        #expect(controller.currentSeekTarget == nil)
        #expect(controller.decoder.track == nil)
        await harness.emit(["elapsedTimeMicros": 35_000_000], diff: true)
        var untitled = track
        untitled.removeValue(forKey: "title")
        await harness.emit(untitled)
        #expect(!controller.decoder.playbackSource.isIdentified)
        await harness.emit(["title": "Late title"], diff: true)
        await harness.emit(track)
        #expect(controller.track == nil)
        await controller.seek(to: 30)
        #expect(harness.adapterRuns.isEmpty)
        track["processIdentifier"] = 47
        track["title"] = "Replacement"
        await harness.emit(track)
        #expect(controller.track?.title == "Replacement")
        await controller.seek(to: 30)
        #expect(harness.adapterRuns == [["seek", "30000000"]])
    }

    @Test(arguments: [false, true])
    func aQuitWithNoDisplayedTrackRejectsBufferedPlayback(untitledBase: Bool) async {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        defer { controller.stop() }
        var safari = samplePayload()
        safari["processIdentifier"] = 44
        if untitledBase {
            var untitled = safari
            untitled.removeValue(forKey: "title")
            await harness.emit(untitled)
            #expect(controller.decoder.playbackSource.process == 44)
        } else {
            await harness.emit([:])
        }
        #expect(controller.track == nil)
        harness.announcer.onPlayerQuit?("com.apple.Safari", 45)
        #expect(!controller.decoder.playbackSource.isIdentified)
        await harness.emit(safari)
        #expect(controller.track == nil)
        await controller.seek(to: 30)
        #expect(harness.adapterRuns.isEmpty)

        safari["bundleIdentifier"] = "com.apple.Safari"
        safari.removeValue(forKey: "parentApplicationBundleIdentifier")
        safari["processIdentifier"] = 46
        safari["title"] = "Replacement"
        await harness.emit(safari)
        #expect(controller.track?.title == "Replacement")
        await controller.seek(to: 30)
        #expect(harness.adapterRuns == [["seek", "30000000"]])
    }

    @Test func anotherBaseDoesNotReviveAQuitSource() async {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        defer { controller.stop() }
        var safari = samplePayload()
        safari["processIdentifier"] = 44
        await harness.emit(safari)
        harness.announcer.onPlayerQuit?("com.apple.Safari", 45)

        var music = samplePayload(title: "Music")
        music["bundleIdentifier"] = "com.apple.Music"
        music.removeValue(forKey: "parentApplicationBundleIdentifier")
        music["processIdentifier"] = 50
        await harness.emit(music)
        #expect(controller.track?.title == "Music")

        // A second terminator and a new base must leave the first quit record intact.
        harness.announcer.onPlayerQuit?("com.example.Other", 55)
        await harness.emit(safari)
        #expect(controller.track == nil)
        await harness.emit(["title": "Late Safari diff"], diff: true)
        #expect(controller.track == nil)
        await controller.seek(to: 30)
        #expect(harness.adapterRuns.isEmpty)

        await harness.emit(music)
        #expect(controller.track?.title == "Music")
        await controller.seek(to: 30)
        #expect(harness.adapterRuns == [["seek", "30000000"]])
    }

    @Test func anAdapterRestartKeepsALiveQuitRecord() async throws {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        defer { controller.stop() }
        var stale = samplePayload()
        stale["processIdentifier"] = 44
        await harness.emit(stale)
        harness.announcer.onPlayerQuit?("com.apple.Safari", 45)
        #expect(controller.track == nil)

        let old = try #require(harness.launcher.children.first)
        old.finish(.exited(0))
        await settle()
        harness.schedule.fireRetries()
        #expect(harness.launcher.children.count == 2)

        await harness.emit(stale)
        #expect(controller.track == nil)
        await controller.seek(to: 30)
        #expect(harness.adapterRuns.isEmpty)
    }

    @Test func aRelaunchedAppClearsOnlyItsOwnQuitRecords() async {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        defer { controller.stop() }
        await harness.emit([:])
        harness.announcer.onPlayerQuit?("com.apple.Safari", 45)
        harness.announcer.onPlayerQuit?("fixture.other", 55)

        var helper = samplePayload(title: "New helper")
        helper["processIdentifier"] = 64
        harness.announcer.onPlayerLaunch?("com.apple.Safari", 45)
        await harness.emit(helper)
        #expect(controller.track == nil)

        harness.announcer.onPlayerLaunch?("com.apple.Safari", 63)
        await harness.emit(helper)
        #expect(controller.track?.title == "New helper")
        await controller.seek(to: 30)
        #expect(harness.adapterRuns == [["seek", "30000000"]])

        let other: [String: Any] = ["bundleIdentifier": "fixture.other", "processIdentifier": 55, "title": "Stale track"]
        await harness.emit(other)
        #expect(controller.track == nil)
    }

    @Test func unidentifiedPlaybackReturnsWhenAQuitRecordExpires() async {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        defer { controller.stop() }
        harness.announcer.onPlayerQuit?("com.apple.Safari", 45)
        var unidentified = samplePayload()
        unidentified.removeValue(forKey: "bundleIdentifier")
        unidentified.removeValue(forKey: "parentApplicationBundleIdentifier")

        harness.monotonicNow = harness.monotonicNow.advanced(by: .seconds(29))
        harness.now += 3600
        await harness.emit(unidentified)
        #expect(controller.track == nil)

        harness.monotonicNow = harness.monotonicNow.advanced(by: .seconds(1))
        await harness.emit(unidentified)
        #expect(controller.track?.title == "Song A")
        await controller.seek(to: 30)
        #expect(harness.adapterRuns == [["seek", "30000000"]])
    }

    @Test func quitRecordsEvictTheOldestAtTheLimit() {
        let harness = ControllerHarness()
        let controller = harness.controller()
        controller.start()
        defer { controller.stop() }
        for index in 0 ... QuitSource.limit {
            harness.announcer.onPlayerQuit?("fixture.\(index)", pid_t(100 + index))
        }
        #expect(controller.quitSources.map(\.pid) == Array(101 ... pid_t(100 + QuitSource.limit)))
    }

    @Test func stopAndRestartInstallsOneReceiver() async {
        let harness = ControllerHarness()
        harness.running = [.spotify]
        let adapter = harness.supervisor()
        let controller = NowPlayingController(adapter: adapter, services: harness.services)
        controller.start()
        await harness.emit([:])
        controller.receive(spotify())
        #expect(controller.decoder.saysNothingPlays)
        controller.stop()
        #expect(!controller.decoder.saysNothingPlays)
        #expect(controller.announcements.isEmpty)

        var obsoleteReceives = 0
        adapter.onEnvelope = { _ in obsoleteReceives += 1 }
        var rawReceives = 0
        adapter.onLine = { _ in rawReceives += 1 }
        controller.start()
        await harness.emit(samplePayload())
        #expect(controller.track?.title == "Song A")
        #expect(rawReceives == 1)
        #expect(obsoleteReceives == 0)

        let permission = NotchPermission.automation(bundleIdentifier: ScriptedPlayer.spotify.bundleIdentifier)
        harness.statuses[permission] = .granted
        controller.enterScriptedRoute(.routeClosed)
        #expect(controller.missingReason == .routeClosed)
        #expect(controller.scriptedPlayer == .spotify)
        #expect(controller.scriptedAutomation == .granted)
        controller.stop()
        #expect(controller.missingReason == nil)
        #expect(controller.scriptedPlayer == nil)
        #expect(controller.scriptedInstance == nil)
        #expect(controller.scriptedAutomation == .notAsked)
    }
}
