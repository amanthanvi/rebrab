//
//  HUDPresenterTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
@testable import NotchAudio
import NotchCoreUI
import NotchModuleTestSupport
import Testing

/// The app's half of admission, as a test sets it.
@MainActor
final class FakeHost {
    var island = HUDAdmission.admitted(surface: "notch-1", generation: 3)
    var placed = true
    var quiet: Bool? = false
    var confirmations = 0
    var sessionAllowed = true
    var saver: Bool? = false
    var reading: HUDSessionState.Reading? = .init(onConsole: true, locked: false)
    var onInputs: (@MainActor (HUDInputKind) -> Void)?

    var host: HUDHost {
        HUDHost(
            islandAdmission: { [unowned self] _ in island },
            isPlaced: { [unowned self] _, _ in placed },
            quietState: { [unowned self] in quiet },
            confirmQuiet: { [unowned self] in confirmations += 1 },
            activeDisplay: { 1 },
            observeAdmissionInputs: { [unowned self] handler in
                onInputs = handler
                return { [unowned self] in onInputs = nil }
            }
        )
    }
}

@MainActor
@Suite("HUD presenter and admission", .serialized)
struct HUDPresenterTests {
    private func settings(_ recorder: ContextRecorder) -> HUDSettings {
        HUDSettings(defaults: recorder.context.defaults)
    }

    @Test("A presentation publishes one HUD activity in the HUD tier, pinned to its Surface, for its part's length")
    func publishesPinnedHUD() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let fake = FakeHost()
        let presenter = HUDPresenter(context: recorder.context, host: fake.host, currentGeneration: { 7 }, mayDraw: { _ in true }, seconds: { _ in 1 })
        let answer = presenter.present(HUDPresentation(request: 1, part: .volume, level: HUDLevel(value: 0.5625), surface: "notch-1", generation: 7))
        #expect(answer == .placed(request: 1, surface: "notch-1", generation: 7))
        let activity = try #require(recorder.published.last)
        #expect(activity.id == ActivityID(module: "huds", key: "hud"))
        #expect(activity.hudSurface == "notch-1")
        #expect(activity.lanes == [.overlay])
        #expect(activity.expiresAt == recorder.now.addingTimeInterval(1))
        #expect(presenter.model.level?.value == 0.5625)
    }

    @Test("An unplaced HUD answers unplaced and ends; a presentation under an older admission isn't published")
    func unplacedAndStale() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let fake = FakeHost()
        fake.placed = false
        let presenter = HUDPresenter(context: recorder.context, host: fake.host, currentGeneration: { 7 }, mayDraw: { _ in true }, seconds: { _ in 1 })
        #expect(presenter.present(HUDPresentation(request: 1, part: .volume, level: HUDLevel(value: 0.5), surface: "notch-1", generation: 7)) == .unplaced)
        #expect(recorder.ended == [ActivityID(module: "huds", key: "hud")])
        let published = recorder.published.count
        fake.placed = true
        #expect(presenter.present(HUDPresentation(request: 2, part: .volume, level: HUDLevel(value: 0.5), surface: "notch-1", generation: 6)) == .unplaced)
        #expect(recorder.published.count == published)
    }

    @Test("Showing a write's result follows the press on screen: its placement, not the keeper's generation")
    func showFollowsPlacement() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let fake = FakeHost()
        let presenter = HUDPresenter(context: recorder.context, host: fake.host, currentGeneration: { 9 }, mayDraw: { _ in true }, seconds: { _ in 1 })
        presenter.show(HUDPresentation(request: 1, part: .volume, level: HUDLevel(value: 0.5), failed: true, surface: "notch-1", generation: 7))
        #expect(presenter.model.failed, "Placed: \"couldn't change\" shows though the generation moved")
        let published = recorder.published.count
        fake.placed = false
        presenter.show(HUDPresentation(request: 2, part: .volume, level: HUDLevel(value: 0.4), surface: "notch-1", generation: 9))
        #expect(recorder.published.count == published, "Not placed there: nothing shows")
    }

    @Test("Admission holds only with the Island admitting, Quiet known and off, and the session allowing it")
    func admissionInputs() throws {
        let fake = FakeHost()
        let store = HUDSnapshotStore()
        let now = ContinuousClock.now
        let keeper = HUDAdmissionKeeper(store: store, host: fake.host, session: HUDSessionState { fake.sessionAllowed }, now: { now }, isBuiltIn: { _ in true })
        keeper.refresh()
        #expect(store.snapshot.admission.admits(at: now))
        #expect(store.snapshot.admission.surface == "notch-1")
        #expect(store.snapshot.admission.validUntil == now + HUDAdmissionKeeper.lifetime)
        fake.quiet = nil
        keeper.refresh()
        #expect(!store.snapshot.admission.admits(at: now), "Quiet unknown passes")
        fake.quiet = true
        keeper.refresh()
        #expect(!store.snapshot.admission.admits(at: now))
        fake.quiet = false
        fake.sessionAllowed = false
        keeper.refresh()
        #expect(!store.snapshot.admission.admits(at: now), "Locked, or off the console")
        fake.sessionAllowed = true
        fake.island = .unknown
        keeper.refresh()
        #expect(!store.snapshot.admission.admits(at: now), "Visibility still being rechecked")
        fake.island = .refused(.trayOpen)
        keeper.refresh()
        #expect(!store.snapshot.admission.admits(at: now))
    }

    @Test("A raw signal makes admission unknown at once and moves the generation; a refresh renews it")
    func invalidation() throws {
        let fake = FakeHost()
        let store = HUDSnapshotStore()
        let now = ContinuousClock.now
        let keeper = HUDAdmissionKeeper(store: store, host: fake.host, session: HUDSessionState { true }, now: { now }, isBuiltIn: { _ in false })
        keeper.refresh()
        let before = store.snapshot.admission.generation
        // The HUD's own render signals the Island's state: nothing changed, so the generation stays.
        keeper.invalidate()
        #expect(store.snapshot.admission.generation == before)
        #expect(store.snapshot.admission.admits(at: now))
        keeper.refresh()
        #expect(store.snapshot.admission.generation == before)
        fake.island = .refused(.notShown)
        keeper.invalidate()
        #expect(store.snapshot.admission.generation > before, "A real change")
        #expect(!store.snapshot.admission.admits(at: now))
        #expect(!store.snapshot.admission.displayIsBuiltIn)
        fake.island = .admitted(surface: "notch-1", generation: 4)
        keeper.refresh()
        #expect(store.snapshot.admission.admits(at: now))
    }

    @Test("Invalidation makes admission unknown before anything is re-read")
    func invalidationOrder() throws {
        let fake = FakeHost()
        let store = HUDSnapshotStore()
        let now = ContinuousClock.now
        var unknownWhenRead: [Bool] = []
        var host = fake.host
        let island = host.islandAdmission
        host.islandAdmission = { display in
            unknownWhenRead.append(store.snapshot.admission.validUntil == nil)
            return island(display)
        }
        let keeper = HUDAdmissionKeeper(store: store, host: host, session: HUDSessionState { true }, now: { now })
        keeper.refresh()
        keeper.invalidate()
        #expect(unknownWhenRead == [true, true])
    }

    @Test("While the tap exists, each refresh reads the permissions and the feedback setting from source; a loss flips the snapshot and is reported")
    func sourceReads() throws {
        let fake = FakeHost()
        let store = HUDSnapshotStore()
        let now = ContinuousClock.now
        var permissions = true, feedback = false, lost = 0
        let reads = HUDSourceReads(permissions: { permissions }, feedbackOn: { feedback })
        let keeper = HUDAdmissionKeeper(store: store, host: fake.host, session: HUDSessionState { true }, reads: reads, now: { now })
        keeper.onPermissionLost = { lost += 1 }
        keeper.refresh()
        #expect(!store.snapshot.permissionsGranted, "No tap: the source reads are skipped")
        keeper.setTimer(running: true)
        defer { keeper.setTimer(running: false) }
        keeper.refresh()
        #expect(store.snapshot.permissionsGranted)
        #expect(!store.snapshot.volumeFeedbackOn)
        feedback = true
        keeper.refresh()
        #expect(store.snapshot.volumeFeedbackOn)
        permissions = false
        keeper.refresh()
        #expect(!store.snapshot.permissionsGranted)
        #expect(lost == 1)
        keeper.refresh()
        #expect(lost == 1, "Reported once")
    }

    @Test("A missed screen-saver start and a missed stop are both corrected at the next tick; unknown fails closed")
    func screenSaverFromSource() throws {
        let fake = FakeHost()
        let store = HUDSnapshotStore()
        let now = ContinuousClock.now
        let session = HUDSessionState(readSession: { fake.reading }, readSaver: { fake.saver })
        let keeper = HUDAdmissionKeeper(store: store, host: fake.host, session: session, now: { now })
        keeper.refresh()
        #expect(store.snapshot.admission.admits(at: now))
        fake.saver = true
        keeper.refresh()
        #expect(!store.snapshot.admission.admits(at: now), "A missed start, caught by the process read")
        fake.saver = false
        keeper.refresh()
        #expect(store.snapshot.admission.admits(at: now), "A missed stop: not stuck refused")
        fake.saver = nil
        keeper.refresh()
        #expect(!store.snapshot.admission.admits(at: now), "Unknown fails closed")
        fake.saver = false
        fake.reading = HUDSessionState.Reading(onConsole: true, locked: true)
        keeper.refresh()
        #expect(!store.snapshot.admission.admits(at: now), "Locked, from the session read")
        fake.reading = nil
        keeper.refresh()
        #expect(!store.snapshot.admission.admits(at: now), "Session unknown")
    }

    @Test("A refreshing input (the Island's own state during a HUD) recomputes without making admission unknown")
    func refreshDoesntInvalidate() throws {
        let fake = FakeHost()
        let store = HUDSnapshotStore()
        let now = ContinuousClock.now
        var unknownWhenRead: [Bool] = []
        var host = fake.host
        let island = host.islandAdmission
        host.islandAdmission = { display in
            unknownWhenRead.append(store.snapshot.admission.validUntil == nil)
            return island(display)
        }
        let keeper = HUDAdmissionKeeper(store: store, host: host, session: HUDSessionState { true }, now: { now })
        keeper.start()
        defer { keeper.stop() }
        unknownWhenRead = []
        fake.onInputs?(.refresh)
        #expect(unknownWhenRead == [false], "Admission stayed valid while it was recomputed")
        fake.onInputs?(.invalidate)
        #expect(unknownWhenRead == [false, true])
    }

    @Test("A press whose display moved is admitted on the new one only if the HUD would be seen there")
    func retarget() throws {
        let fake = FakeHost()
        let store = HUDSnapshotStore()
        let keeper = HUDAdmissionKeeper(store: store, host: fake.host, session: HUDSessionState { true })
        fake.island = .admitted(surface: "notch-2", generation: 9)
        let moved = try #require(keeper.admission(on: 2))
        #expect(moved.display == 2)
        #expect(moved.surface == "notch-2")
        #expect(moved.generation == keeper.generation)
        fake.quiet = nil
        #expect(keeper.admission(on: 2) == nil)
    }

    @Test("Settings read each HUD's length from the HUD list only: 1 s by default, and nothing longer than 5 s")
    func settingsLengths() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        #expect(settings(recorder).volumeSeconds == 1)
        recorder.context.defaults.set(10.0, forKey: HUDSettings.Key.volumeSeconds)
        recorder.context.defaults.set(3.0, forKey: HUDSettings.Key.brightnessSeconds)
        let read = settings(recorder)
        #expect(read.volumeSeconds == 1, "10 s isn't a HUD length")
        #expect(read.brightnessSeconds == 3)
        #expect(read.seconds(for: .brightness) == 3)
    }
}
