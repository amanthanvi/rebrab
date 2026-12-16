//
//  AudioOutputTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AVKit
import CoreAudio
import Foundation
@testable import NotchAudio
import NotchCoreUI
import NotchModuleTestSupport
import Testing

/// Outputs in memory, used as CoreAudio is: on its own serial queue. It records each call and
/// can hold writes, as a Bluetooth switch or a waking USB interface can.
final class FakeOutputSystem: AudioOutputSystem, @unchecked Sendable {
    struct Calls: Equatable {
        var states = 0
        var volumeStates = 0
        var defaultsSet: [AudioObjectID] = []
        var volumesSet: [Float] = []
        var volumeDevices: [AudioObjectID] = []
        var mutesSet: [Bool] = []
        var observes = 0
        var stops = 0
        var watched: AudioObjectID?
    }

    let queue = DispatchQueue(label: "test.audiooutput")
    private let lock = NSLock()
    private var devices = [
        AudioOutputDevice(id: 75, name: "MacBook Pro Speakers", kind: .builtInSpeakers),
        AudioOutputDevice(id: 90, name: "AirPods Pro", kind: .bluetooth),
    ]
    private var defaultID: AudioObjectID? = 75
    private var levels: [AudioObjectID: Float] = [75: 0.25]
    private var muted: Set<AudioObjectID> = []
    private var settable: Set<AudioObjectID> = [75]
    private var muteSettable: Set<AudioObjectID> = [75]
    private var acceptsDefault = true
    private var acceptsVolume = true
    private var acceptsMute = true
    /// Whether a level written is stored as a sixteenth, as some devices step it.
    private var quantizes = false
    /// While set, reads (the volume, or the whole state) wait on it.
    private var readHold: DispatchSemaphore?
    /// Whether a read, or a write, is waiting on its hold now.
    private var readWaiting = false
    private var writeWaiting = false
    private var onChange: (@Sendable (AudioOutputChange) -> Void)?
    private var calls = Calls()
    /// While set, writes wait on it.
    private var hold: DispatchSemaphore?

    private func locked<R>(_ body: (FakeOutputSystem) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(self)
    }

    // MARK: Test controls

    var recorded: Calls { locked { $0.calls } }
    var isObserving: Bool { locked { $0.onChange != nil } }
    var isReadWaiting: Bool { locked { $0.readWaiting } }
    var isWriteWaiting: Bool { locked { $0.writeWaiting } }

    func configure(_ change: (FakeOutputSystem) -> Void) {
        locked(change)
    }

    func set(devices: [AudioOutputDevice]? = nil, default id: AudioObjectID?? = nil, level: (AudioObjectID, Float)? = nil, muted device: AudioObjectID? = nil) {
        locked { system in
            if let devices { system.devices = devices }
            if let id { system.defaultID = id }
            if let level { system.levels[level.0] = level.1 }
            if let device { system.muted.insert(device) }
        }
    }

    func refuseDefault() { locked { $0.acceptsDefault = false } }
    func refuseVolume() { locked { $0.acceptsVolume = false } }
    func refuseMute() { locked { $0.acceptsMute = false } }
    func makeSettable(_ device: AudioObjectID) { locked { _ = $0.settable.insert(device) } }
    func muteNotSettable(_ device: AudioObjectID) { locked { _ = $0.muteSettable.remove(device) } }
    func quantizeLevels() { locked { $0.quantizes = true } }

    func holdReads() -> DispatchSemaphore {
        let semaphore = DispatchSemaphore(value: 0)
        locked { $0.readHold = semaphore }
        return semaphore
    }

    func releaseReads() { locked { $0.readHold = nil } }

    func holdWrites() -> DispatchSemaphore {
        let semaphore = DispatchSemaphore(value: 0)
        locked { $0.hold = semaphore }
        return semaphore
    }

    func releaseWrites() { locked { $0.hold = nil } }

    /// What a CoreAudio listener does: report a change, on the queue.
    func change(_ change: AudioOutputChange) {
        let onChange = locked { $0.onChange }
        queue.async { onChange?(change) }
    }

    /// Waits on `hold`, if one is set, flagging the wait in `flag` while it lasts.
    private func waitOn(_ hold: DispatchSemaphore?, flag: ReferenceWritableKeyPath<FakeOutputSystem, Bool>) {
        guard let hold else { return }
        locked { $0[keyPath: flag] = true }
        hold.wait()
        locked { $0[keyPath: flag] = false }
    }

    // MARK: AudioOutputSystem

    func state() -> AudioOutputState {
        waitOn(locked { $0.readHold }, flag: \.readWaiting)
        return locked { system in
            system.calls.states += 1
            let current = system.defaultID.flatMap { id in system.devices.first { $0.id == id } }
            return AudioOutputState(outputs: system.devices, current: current, volume: current.map { system.volume($0.id) } ?? .none)
        }
    }

    func volumeState(of device: AudioObjectID) -> AudioOutputVolumeState {
        waitOn(locked { $0.readHold }, flag: \.readWaiting)
        return locked { system in
            system.calls.volumeStates += 1
            return system.volume(device)
        }
    }

    private func volume(_ device: AudioObjectID) -> AudioOutputVolumeState {
        AudioOutputVolumeState(level: levels[device], canSet: settable.contains(device), isMuted: muted.contains(device), canSetMute: muteSettable.contains(device))
    }

    func setDefaultOutput(_ device: AudioObjectID) -> Bool {
        waitOn(locked { $0.hold }, flag: \.writeWaiting)
        return locked { system in
            system.calls.defaultsSet.append(device)
            guard system.acceptsDefault, system.devices.contains(where: { $0.id == device }) else {
                // A refused switch: the device has gone.
                system.devices.removeAll { $0.id == device }
                return false
            }
            system.defaultID = device
            return true
        }
    }

    func setVolume(_ volume: Float, of device: AudioObjectID) -> Bool {
        waitOn(locked { $0.hold }, flag: \.writeWaiting)
        return locked { system in
            system.calls.volumesSet.append(volume)
            system.calls.volumeDevices.append(device)
            guard system.acceptsVolume else { return false }
            // No echo is sent either way: only a read shows what the device took.
            system.levels[device] = system.quantizes ? (volume * 16).rounded() / 16 : volume
            return true
        }
    }

    func setMuted(_ isMuted: Bool, of device: AudioObjectID) -> Bool {
        locked { system in
            system.calls.mutesSet.append(isMuted)
            guard system.acceptsMute else { return false }
            if isMuted { system.muted.insert(device) } else { system.muted.remove(device) }
            return true
        }
    }

    func observe(onChange: @escaping @Sendable (AudioOutputChange) -> Void) {
        locked { system in
            system.calls.observes += 1
            system.onChange = onChange
        }
    }

    func watch(device: AudioObjectID?) {
        locked { $0.calls.watched = device }
    }

    func stopObserving() {
        locked { system in
            system.calls.stops += 1
            system.onChange = nil
            system.calls.watched = nil
        }
    }
}

/// Waits, a bounded while, for the main actor to see `condition`.
@MainActor
func eventually(_ condition: @MainActor () -> Bool) async {
    for _ in 0 ..< 400 where !condition() {
        try? await Task.sleep(for: .milliseconds(5))
    }
}

/// Lets what is already queued on the main queue run.
@MainActor
func hopToMain() async {
    await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
    }
}

/// Lets queued work on `system`'s queue and then the main actor run.
@MainActor
func drain(_ system: FakeOutputSystem) async {
    await withCheckedContinuation { continuation in
        system.queue.async { DispatchQueue.main.async { continuation.resume() } }
    }
    await Task.yield()
}

@Suite("Audio output decisions")
struct AudioOutputDecisionTests {
    @Test("Unnamed devices get the localized kind and diagnostics retain only the English category")
    func localizedOutputKinds() {
        let keys = [
            "Built-in speakers", "Headphones", "Bluetooth", "Bluetooth headphones", "AirPlay", "USB",
            "Thunderbolt", "Display", "Multi-output device", "Aggregate device", "Aggregate device",
            "Virtual device", "Audio output",
        ]
        #expect(AudioOutputKind.allCases.map(\.labelResource.key) == keys)
        for kind in AudioOutputKind.allCases {
            #expect(AudioOutputDevice.displayName(nil, kind: kind) == String(localized: kind.labelResource))
            #expect(AudioOutputDevice.displayName(" Fixture output ", kind: kind) == "Fixture output")
        }
    }

    @Test func theKindComesFromTheRouteTheTerminalTypeTheDataSourceThenTheTransport() {
        let builtIn = kAudioDeviceTransportTypeBuiltIn
        #expect(AudioOutputKind.from(transport: builtIn, terminalTypes: [kAudioStreamTerminalTypeSpeaker]) == .builtInSpeakers)
        #expect(AudioOutputKind.from(transport: builtIn, terminalTypes: [kAudioStreamTerminalTypeHeadphones]) == .headphones, "Apple silicon's own headphones device")
        #expect(AudioOutputKind.from(transport: kAudioDeviceTransportTypeUSB, terminalTypes: [kAudioStreamTerminalTypeHeadphones]) == .headphones, "USB-C headphones")
        #expect(AudioOutputKind.from(transport: builtIn, dataSources: [0x6973_706B, AudioOutputKind.headphonesDataSource]) == .headphones)
        #expect(AudioOutputKind.from(transport: builtIn) == .builtInSpeakers)
        #expect(AudioOutputKind.from(transport: kAudioDeviceTransportTypeBluetooth, terminalTypes: [kAudioStreamTerminalTypeHeadphones]) == .bluetoothHeadphones)
        #expect(AudioOutputKind.from(transport: kAudioDeviceTransportTypeBluetooth, terminalTypes: [kAudioStreamTerminalTypeSpeaker]) == .bluetooth)
        #expect(AudioOutputKind.from(transport: kAudioDeviceTransportTypeBluetoothLE) == .bluetooth)
        #expect(AudioOutputKind.bluetooth.systemImage == "hifispeaker", "a speaker unless its terminal says headphones")
        #expect(AudioOutputKind.from(transport: kAudioDeviceTransportTypeAirPlay) == .airPlay)
        #expect(AudioOutputKind.from(transport: kAudioDeviceTransportTypeUSB) == .usb)
        #expect(AudioOutputKind.from(transport: kAudioDeviceTransportTypeThunderbolt) == .thunderbolt)
        #expect(AudioOutputKind.from(transport: kAudioDeviceTransportTypeThunderbolt, terminalTypes: [kAudioStreamTerminalTypeDisplayPort]) == .display)
        #expect(AudioOutputKind.from(transport: kAudioDeviceTransportTypeThunderbolt, terminalTypes: [kAudioStreamTerminalTypeHDMI]) == .display)
        #expect(AudioOutputKind.from(transport: kAudioDeviceTransportTypeHDMI) == .display)
        #expect(AudioOutputKind.from(transport: kAudioDeviceTransportTypeDisplayPort) == .display)
        #expect(AudioOutputKind.from(transport: kAudioDeviceTransportTypeAggregate) == .aggregate)
        #expect(AudioOutputKind.from(transport: kAudioDeviceTransportTypeAggregate, isStacked: true) == .multiOutput)
        #expect(AudioOutputKind.from(transport: kAudioDeviceTransportTypeAggregate, terminalTypes: [kAudioStreamTerminalTypeHeadphones], isStacked: true) == .multiOutput, "a multi-output device with headphones in it")
        #expect(AudioOutputKind.from(transport: kAudioDeviceTransportTypeAggregate, terminalTypes: [kAudioStreamTerminalTypeHeadphones]) == .aggregate)
        #expect(AudioOutputKind.from(transport: kAudioDeviceTransportTypeAutoAggregate) == .autoAggregate)
        #expect(AudioOutputKind.from(transport: kAudioDeviceTransportTypeAutoAggregate, isStacked: true) == .autoAggregate, "stacked only tells user-made aggregates apart")
        #expect(AudioOutputKind.multiOutput.label == "Multi-output device")
        #expect(AudioOutputKind.aggregate.label == "Aggregate device")
        #expect(AudioOutputKind.autoAggregate.label == "Aggregate device")
        #expect(AudioOutputKind.from(transport: kAudioDeviceTransportTypeUSB, terminalTypes: [kAudioStreamTerminalTypeHDMI]) == .display, "USB HDMI audio, as a dock gives")
        #expect(AudioOutputKind.from(transport: kAudioDeviceTransportTypeVirtual, terminalTypes: [kAudioStreamTerminalTypeHeadphones]) == .virtual)
        #expect(AudioOutputKind.from(transport: kAudioDeviceTransportTypeVirtual) == .virtual)
        #expect(AudioOutputKind.from(transport: 0) == .other)
        #expect(AudioOutputKind.headphonesDataSource == 0x6864_706E, "'hdpn'")
    }

    @Test func aDeviceWithoutANameIsNamedForItsKind() {
        #expect(AudioOutputDevice.displayName(nil, kind: .airPlay) == "AirPlay")
        #expect(AudioOutputDevice.displayName("  ", kind: .headphones) == "Headphones")
        #expect(AudioOutputDevice.displayName(" Studio Display ", kind: .display) == "Studio Display")
        let device = AudioOutputDevice(id: 7, rawName: nil, transport: kAudioDeviceTransportTypeBuiltIn, terminalTypes: [kAudioStreamTerminalTypeHeadphones])
        #expect(device.name == "Headphones")
        #expect(device.kind == .headphones)
        #expect(AudioOutputKind.allCases.allSatisfy { !$0.label.isEmpty && !$0.systemImage.isEmpty })
    }

    @Test func builtInSpeakersAreALaptopsOnlyOnALaptop() {
        #expect(AudioOutputKind.builtInSpeakers.systemImage(onLaptop: true) == "laptopcomputer")
        #expect(AudioOutputKind.builtInSpeakers.systemImage(onLaptop: false) == "hifispeaker", "a desktop Mac's own speaker")
        #expect(AudioOutputKind.headphones.systemImage(onLaptop: false) == "headphones")
        #expect(AudioOutputKind.builtInSpeakers.systemImage == AudioOutputKind.builtInSpeakers.systemImage(onLaptop: AudioOutputKind.isLaptop))
    }

    @Test func theVolumeStaysWithinRange() {
        #expect(AudioOutputVolume.clamp(-0.5) == 0)
        #expect(AudioOutputVolume.clamp(1.5) == 1)
        #expect(AudioOutputVolume.clamp(.nan) == 0)
        #expect(AudioOutputVolume.clamp(.infinity) == 1)
        #expect(AudioOutputVolume.clamp(-.infinity) == 0)
        #expect(AudioOutputVolume.clamp(0.4) == 0.4)
        #expect(AudioOutputVolume.systemImage(for: nil) == "speaker.slash")
        #expect(AudioOutputVolume.systemImage(for: 0) == "speaker.fill")
        #expect(AudioOutputVolume.systemImage(for: 0.2) == "speaker.wave.1.fill")
        #expect(AudioOutputVolume.systemImage(for: 0.5) == "speaker.wave.2.fill")
        #expect(AudioOutputVolume.systemImage(for: 1) == "speaker.wave.3.fill")
        #expect(AudioOutputVolume.systemImage(for: 0.5, muted: true) == "speaker.slash", "muted shows as off at any level")
    }
}

@MainActor
@Suite("AudioOutputController")
struct AudioOutputControllerTests {
    private func running(_ system: FakeOutputSystem, _ recorder: ContextRecorder) async -> AudioOutputController {
        let controller = AudioOutputController(system: system, context: recorder.context)
        controller.start()
        await eventually { controller.current != nil }
        return controller
    }

    @Test func startReadsTheCurrentOutputAndWatchesIt() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()

        let controller = await running(system, recorder)
        defer { controller.stop() }

        #expect(controller.current?.id == 75)
        #expect(controller.outputs.count == 2)
        #expect(controller.volume == AudioOutputVolumeState(level: 0.25, canSet: true, isMuted: false, canSetMute: true))
        #expect(system.recorded.watched == 75)
        #expect(recorder.published.isEmpty)
    }

    @Test func aNewOutputShowsBrieflyAndAnExternalSwitchIsntFought() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        let controller = await running(system, recorder)
        defer { controller.stop() }

        system.set(default: 90)
        system.change(.devices)
        await eventually { controller.current?.id == 90 }

        #expect(controller.current?.name == "AirPods Pro")
        #expect(controller.volume.level == nil)
        #expect(!controller.volume.canSet)
        #expect(system.recorded.watched == 90)
        #expect(system.recorded.defaultsSet.isEmpty, "a switch made elsewhere is followed, never undone")
        let activity = try #require(recorder.published.first)
        #expect(activity.id.key == AudioOutputController.routeActivity)
        #expect(activity.lanes == [.trailing, .center])
        let inputs = ArbitrationInputs(now: recorder.now)
        let pill = SurfaceSlots.capsule(id: "pill")
        let notch = SurfaceSlots.notch(id: "notch", leadingEarAvailable: true)
        let floating = SurfaceArbiter.arbitrate([activity], on: [pill], inputs: inputs)
        let notched = SurfaceArbiter.arbitrate([activity], on: [notch], inputs: inputs)
        #expect(floating.activities(in: .center, on: pill.id) == [activity.id])
        #expect(notched.activities(in: .trailing, on: notch.id) == [activity.id])
        let after = ArbitrationInputs(now: recorder.now.addingTimeInterval(AudioOutputController.routeActivityDuration))
        #expect(SurfaceArbiter.arbitrate([activity], on: [pill], inputs: after).unplaced[activity.id] == .expired)
        #expect(activity.interruption == .passive)
        #expect(activity.expiresAt == recorder.now.addingTimeInterval(AudioOutputController.routeActivityDuration))

        system.change(.devices)
        await drain(system)
        await drain(system)
        #expect(recorder.published.count == 1, "nothing new to show")
    }

    @Test func theSameDeviceTurningIntoHeadphonesShowsToo() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        let controller = await running(system, recorder)
        defer { controller.stop() }

        system.set(devices: [AudioOutputDevice(id: 75, name: "MacBook Pro Speakers", kind: .headphones)])
        system.change(.devices)
        await eventually { controller.current?.kind == .headphones }

        #expect(recorder.published.count == 1)
        #expect(system.recorded.watched == 75, "the same device keeps its listeners")
    }

    @Test func aVolumeChangeReadsOnlyTheVolume() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        let controller = await running(system, recorder)
        defer { controller.stop() }
        let before = system.recorded.states

        system.set(level: (75, 0.75))
        system.change(.volume)
        await eventually { controller.volume.level == 0.75 }

        #expect(controller.volume.level == 0.75)
        #expect(system.recorded.states == before, "no device list is read for a volume change")
        #expect(system.recorded.volumeStates == 1)
        #expect(recorder.published.isEmpty)
    }

    @Test func selectingSwitchesAndAGoneDeviceIsntOffered() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        let controller = await running(system, recorder)
        defer { controller.stop() }

        controller.select(controller.outputs[0])
        controller.select(AudioOutputDevice(id: 404, name: "Gone", kind: .usb))
        await drain(system)
        #expect(system.recorded.defaultsSet.isEmpty, "already the output, and one no longer listed")

        controller.select(controller.outputs[1])
        await eventually { controller.current?.id == 90 }
        #expect(system.recorded.defaultsSet == [90])
    }

    @Test func aFailedSwitchPrunesTheList() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        let controller = await running(system, recorder)
        defer { controller.stop() }

        system.refuseDefault()
        controller.select(controller.outputs[1])
        await eventually { controller.outputs.count == 1 }

        #expect(controller.outputs.map(\.id) == [75])
        #expect(controller.current?.id == 75)
        #expect(recorder.logs.contains { $0.level == .warning && $0.message == "CoreAudio didn't take Bluetooth as the output" })
    }

    @Test func aFailedVolumeWriteReadsEverythingAgain() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        let controller = await running(system, recorder)
        defer { controller.stop() }
        let before = system.recorded.states

        system.refuseVolume()
        controller.setVolume(0.9)
        await eventually { system.recorded.states > before }
        await eventually { controller.volume.level == 0.25 }

        #expect(system.recorded.states == before + 1)
        #expect(controller.volume.level == 0.25, "the device's own level, read back")
        #expect(recorder.logs.contains { $0.message == "CoreAudio didn't take the volume" })
    }

    @Test func slowWritesKeepTheMainActorFreeAndOnlyTheLatestWaits() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        let controller = await running(system, recorder)
        defer { controller.stop() }
        let hold = system.holdWrites()

        controller.setVolume(0.3)
        controller.setVolume(0.4)
        controller.setVolume(0.5)
        controller.setVolume(0.6)
        #expect(controller.volume.level == 0.6, "the slider's value shows at once, while the write waits")
        await Task.yield()
        #expect(system.recorded.volumesSet.isEmpty)

        system.releaseWrites()
        hold.signal()
        await eventually { system.recorded.volumesSet.count == 2 }
        await drain(system)

        #expect(system.recorded.volumesSet == [0.3, 0.6], "one in flight, then only the latest")
        #expect(controller.volume.level == 0.6)
    }

    @Test func aMutedDeviceShowsMutedAndASliderMoveUnmutes() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        system.set(level: (75, 0.5), muted: 75)
        let controller = await running(system, recorder)
        defer { controller.stop() }

        #expect(controller.volume == AudioOutputVolumeState(level: 0.5, canSet: true, isMuted: true, canSetMute: true))

        controller.setVolume(0.6)
        await eventually { !controller.volume.isMuted }

        #expect(system.recorded.mutesSet == [false])
        #expect(!controller.volume.isMuted)
    }

    @Test func stopForgetsAndARestartWatchesAgain() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        let controller = await running(system, recorder)

        controller.stop()
        controller.select(AudioOutputDevice(id: 90, name: "AirPods Pro", kind: .bluetooth))
        controller.setVolume(0.9)
        await drain(system)
        #expect(controller.current == nil)
        #expect(controller.outputs.isEmpty)
        #expect(controller.volume == .none)
        #expect(!system.isObserving)
        #expect(system.recorded.watched == nil)
        #expect(system.recorded.defaultsSet.isEmpty)
        #expect(system.recorded.volumesSet.isEmpty)
        #expect(recorder.ended.map(\.key) == [AudioOutputController.routeActivity])

        controller.start()
        await eventually { controller.current != nil }
        #expect(system.recorded.watched == 75, "watched again after the restart")
        controller.stop()
    }

    @Test func noOutputAtAllIsShownAsNoneAndEndsTheEar() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        let controller = await running(system, recorder)
        defer { controller.stop() }

        system.set(devices: [], default: .some(nil))
        system.change(.devices)
        await eventually { controller.current == nil }

        #expect(controller.volume == .none)
        #expect(system.recorded.watched == nil)
        #expect(recorder.ended.map(\.key) == [AudioOutputController.routeActivity])
    }
}

@MainActor
@Suite("AudioOutputController, review round 2")
struct AudioOutputControllerRoundTwoTests {
    private func running(_ system: FakeOutputSystem, _ recorder: ContextRecorder) async -> AudioOutputController {
        let controller = AudioOutputController(system: system, context: recorder.context)
        controller.start()
        await eventually { controller.current != nil }
        return controller
    }

    @Test func anOutputChangeDuringAWriteShowsTheNewDevicesVolume() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        let controller = await running(system, recorder)
        defer { controller.stop() }
        let hold = system.holdWrites()

        controller.setVolume(0.6)
        system.set(default: 90)
        system.change(.devices)
        system.releaseWrites()
        hold.signal()
        await eventually { controller.current?.id == 90 }
        await drain(system)
        await drain(system)

        #expect(controller.current?.id == 90)
        #expect(controller.volume == .none, "the AirPods' own volume state, not the speakers' 0.6")
        #expect(system.recorded.volumesSet == [0.6])
    }

    @Test func aDragGoingOnAcrossASwitchNeverWritesTheOldLevelToTheNewDevice() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        let controller = await running(system, recorder)
        defer { controller.stop() }
        // The new device has a settable volume too, so only the switch can stop the drag.
        system.set(devices: [
            AudioOutputDevice(id: 75, name: "MacBook Pro Speakers", kind: .builtInSpeakers),
            AudioOutputDevice(id: 91, name: "Studio Display", kind: .display),
        ], level: (91, 0.1))
        system.makeSettable(91)

        system.set(default: 91)
        system.change(.devices)
        var level: Float = 0.3
        // A drag begun on the speakers, as the tray's slider passes it.
        for _ in 0 ..< 2000 where controller.current?.id != 91 {
            level = min(1, level + 0.001)
            controller.setVolume(level, on: 75)
            await Task.yield()
        }
        #expect(controller.current?.id == 91)
        #expect(!controller.setVolume(0.9, on: 75), "the drag goes on past the switch and sets nothing")
        await drain(system)
        await drain(system)

        #expect(!system.recorded.volumeDevices.contains(91), "no level dragged on the speakers is written to the display")
        #expect(!system.recorded.volumesSet.contains(0.9))
        #expect(controller.volume.level == 0.1, "the display's own level")
        #expect(controller.setVolume(0.2, on: 91), "a drag begun on the display sets it")
    }

    @Test func anEchoDuringAWriteDoesntMoveTheSlider() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        let controller = await running(system, recorder)
        defer { controller.stop() }
        let hold = system.holdWrites()

        controller.setVolume(0.6)
        system.change(.volume)
        await Task.yield()
        #expect(controller.volume.level == 0.6, "the old level's echo is held back while the write is under way")

        system.releaseWrites()
        hold.signal()
        await eventually { system.recorded.volumeStates >= 2 }
        await drain(system)
        #expect(system.recorded.volumeStates == 2, "the echo's read, and one after the last write")
        #expect(controller.volume.level == 0.6, "read again after the last write: what the device has")
    }

    @Test func aReadHeldAcrossAMoveDoesntUndoIt() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        let controller = await running(system, recorder)
        defer { controller.stop() }
        let reads = system.holdReads()
        let writes = system.holdWrites()

        system.change(.volume)
        await eventually { system.isReadWaiting }
        controller.setVolume(0.7)
        system.releaseReads()
        reads.signal()
        // The read of the old 0.25 has gone to the main actor; the write waits behind it.
        await eventually { system.isWriteWaiting }
        await hopToMain()
        #expect(system.recorded.volumeStates == 1)
        #expect(controller.volume.level == 0.7, "the stale 0.25 read lands while the write is under way and is dropped")

        system.releaseWrites()
        writes.signal()
        await eventually { system.recorded.volumeStates == 2 }
        await drain(system)
        #expect(controller.volume.level == 0.7)
    }

    @Test func aFullReadHeldAcrossAMoveDoesntUndoIt() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        let controller = await running(system, recorder)
        defer { controller.stop() }
        let reads = system.holdReads()
        let writes = system.holdWrites()
        let before = system.recorded.states

        // The same device's data source changed: everything is read, the volume with it.
        system.change(.devices)
        await eventually { system.isReadWaiting }
        controller.setVolume(0.7)
        system.releaseReads()
        reads.signal()
        await eventually { system.isWriteWaiting }
        await hopToMain()
        #expect(system.recorded.states == before + 1)
        #expect(controller.volume.level == 0.7, "the state's old 0.25 doesn't undo the move while it's written")

        system.releaseWrites()
        writes.signal()
        await eventually { system.recorded.volumesSet == [0.7] && system.recorded.volumeStates == 1 }
        await drain(system)
        #expect(controller.volume.level == 0.7)
    }

    @Test func aSwitchDuringAWriteTakesTheNewDevicesVolumeAtOnce() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        system.set(devices: [
            AudioOutputDevice(id: 75, name: "MacBook Pro Speakers", kind: .builtInSpeakers),
            AudioOutputDevice(id: 91, name: "Studio Display", kind: .display),
        ], level: (91, 0.1))
        system.makeSettable(91)
        let controller = await running(system, recorder)
        defer { controller.stop() }

        // The switch is read before the move; its result reaches the main actor after it.
        system.set(default: 91)
        controller.refreshAll()
        system.queue.sync {}
        let writes = system.holdWrites()
        controller.setVolume(0.6)
        controller.setVolume(0.65)
        await eventually { controller.current?.id == 91 }
        await eventually { system.isWriteWaiting }

        #expect(system.isWriteWaiting, "the speakers' write is still held")
        #expect(controller.volume.level == 0.1, "the display's own level, not the 0.6 dragged on the speakers")

        system.releaseWrites()
        writes.signal()
        await eventually { system.recorded.volumesSet.count == 1 && system.recorded.volumeStates == 1 }
        await drain(system)
        await drain(system)
        #expect(system.recorded.volumesSet == [0.6], "the 0.65 waiting for the speakers is dropped")
        #expect(system.recorded.volumeDevices == [75])
        #expect(controller.volume.level == 0.1)
    }

    @Test func theLastWriteIsReadBack() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        system.quantizeLevels()
        let controller = await running(system, recorder)
        defer { controller.stop() }

        controller.setVolume(0.6)
        await eventually { controller.volume.level == 0.625 }
        await drain(system)

        #expect(system.recorded.volumesSet == [0.6])
        #expect(controller.volume.level == 0.625, "what the device took, read back with no echo")
    }

    @Test func unmutingOnlyWhereMuteCanBeSet() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        system.set(level: (75, 0.5), muted: 75)
        system.muteNotSettable(75)
        let controller = await running(system, recorder)
        defer { controller.stop() }

        controller.setVolume(0.6)
        await eventually { system.recorded.volumesSet == [0.6] }
        await drain(system)

        #expect(system.recorded.mutesSet.isEmpty)
        #expect(controller.volume.isMuted)
    }

    @Test func aFailedUnmuteIsntAFailedVolumeWrite() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        system.set(level: (75, 0.5), muted: 75)
        system.refuseMute()
        let controller = await running(system, recorder)
        defer { controller.stop() }
        let before = system.recorded.states

        controller.setVolume(0.6)
        await eventually { recorder.logs.contains { $0.message == "CoreAudio didn't unmute the output" } }
        await drain(system)

        #expect(recorder.logs.contains { $0.message == "CoreAudio didn't unmute the output" })
        #expect(!recorder.logs.contains { $0.message == "CoreAudio didn't take the volume" })
        #expect(system.recorded.states == before, "no device list is read again")
    }

    @Test func nothingIsAnnouncedBeforeTheFirstRead() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        let controller = AudioOutputController(system: system, context: recorder.context)
        defer { controller.stop() }

        // A read asked for at once: the start's own result is dropped as older, so this one is
        // the run's first applied state, and it isn't announced although it asked to be.
        controller.start()
        controller.refreshAll()
        await eventually { controller.current != nil }
        await drain(system)
        await drain(system)

        #expect(controller.current?.id == 75)
        #expect(recorder.published.isEmpty)
    }
}

/// Values seen from CoreAudio's queue.
final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String] = []

    func add(_ value: String) {
        lock.lock()
        defer { lock.unlock() }
        seen.append(value)
    }

    var values: [String] {
        lock.lock()
        defer { lock.unlock() }
        return seen
    }
}

@Suite("CoreAudio listener bookkeeping")
struct AudioOutputListenerTests {
    /// Device IDs no CoreAudio device has, so watching them sets the bookkeeping and registers
    /// nothing.
    private static let deviceA: AudioObjectID = 4_000_000
    private static let deviceB: AudioObjectID = 4_000_001

    @Test func aLateControlListCallbackForAnotherDeviceOrAfterStopChangesNothing() {
        let system = CoreAudioOutputSystem()
        system.queue.sync {
            system.observe { _ in }
            system.watch(device: Self.deviceB)
            let registered = system.listenerCounts.registrations

            system.controlListChanged(on: Self.deviceA)
            #expect(system.watchedDevice == Self.deviceB, "B stays watched")
            #expect(system.listenerCounts.registrations == registered)

            system.stopObserving()
            system.controlListChanged(on: Self.deviceB)
            #expect(system.watchedDevice == nil)
            #expect(system.listenerCounts.registrations == registered, "nothing comes back after a stop")
            #expect(system.listenerCounts.live == 0)
        }
    }

    @Test func aControlListChangeReportsToTheCurrentObservation() {
        let system = CoreAudioOutputSystem()
        let seen = Seen()
        system.queue.sync {
            system.observe { _ in seen.add("first") }
            // A new observation replaces the first, as a restart does.
            system.observe { change in seen.add(change == .volume ? "volume" : "devices") }
            system.watch(device: Self.deviceB)
            system.controlListChanged(on: Self.deviceB)
            system.stopObserving()
        }
        #expect(seen.values == ["volume"], "the observation current now, never one replaced")
    }

    @Test func listenersOnThisMacsOutputAreAddedAndRemovedCleanly() {
        let system = CoreAudioOutputSystem()
        system.queue.sync {
            let current = system.state().current?.id
            system.observe { _ in }
            system.watch(device: current)
            let counts = system.listenerCounts
            #expect(counts.live == counts.registrations)
            system.controlListChanged(on: Self.deviceA)
            #expect(system.listenerCounts.registrations == counts.registrations, "a stale callback adds nothing")
            system.stopObserving()
            #expect(system.listenerCounts.live == 0)
            #expect(system.listenerCounts.failedRemovals == 0)
        }
    }
}

@MainActor
@Suite("AudioOutputModule wiring")
struct AudioOutputModuleWiringTests {
    @Test func aSecondStartLeavesOneSetOfListeners() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        let module = AudioOutputModule(system: { system })

        try module.start(context: recorder.context)
        try module.start(context: recorder.context)
        await eventually { module.controller?.current != nil }
        await drain(system)

        let calls = system.recorded
        #expect(calls.observes - calls.stops == 1)
        module.stop()
        await drain(system)
        #expect(!system.isObserving)
    }

    @Test func theRoutePickersCoordinatorFollowsThePopover() {
        var seen: [Bool] = []
        let coordinator = RoutePickerCoordinator { seen.append($0) }

        coordinator.routePickerViewWillBeginPresentingRoutes(AVRoutePickerView())
        coordinator.routePickerViewWillBeginPresentingRoutes(AVRoutePickerView())
        coordinator.routePickerViewDidEndPresentingRoutes(AVRoutePickerView())

        #expect(seen == [true, false])
        #expect(!coordinator.isPresenting)
        #expect(!AudioOutputTrayView.showsRoutePicker, "off until the Island holds the tray for a popover (#37)")
    }
}

@Suite("CoreAudio, read only")
struct AudioOutputCoreAudioTests {
    /// Reads this Mac's outputs, changes nothing, and asserts only what holds on any host.
    @Test func coreAudioReadsAndListensWithoutChangingAnything() {
        let system = CoreAudioOutputSystem()
        system.queue.sync {
            let state = system.state()
            #expect(state.outputs.allSatisfy { !$0.name.isEmpty })
            #expect(Set(state.outputs.map(\.id)).count == state.outputs.count)
            if let level = state.volume.level {
                #expect((0 ... 1).contains(level))
            }
            system.observe { _ in }
            system.watch(device: state.current?.id)
            system.watch(device: state.current?.id)
            system.stopObserving()
            #expect(!system.setDefaultOutput(AudioObjectID(kAudioObjectUnknown)), "an unknown device is never made the output")
        }
    }
}
