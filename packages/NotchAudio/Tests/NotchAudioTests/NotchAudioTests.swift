//
//  NotchAudioTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchAudio
import NotchCoreUI
import NotchModuleTestSupport
import Testing

@MainActor
@Suite("AudioOutputModule")
struct AudioOutputModuleTests {
    @Test func declaresItsIDAndPermissions() {
        let module = AudioOutputModule()
        #expect(module.id.rawValue == "audioOutput")
        #expect(module.permissions == [])
    }

    @Test func declaresItsStaticMetadata() {
        #expect(AudioOutputModule.moduleID.rawValue == "audioOutput")
        #expect(AudioOutputModule().id == AudioOutputModule.moduleID)
        #expect(AudioOutputModule.networkHosts.isEmpty)
        #expect(AudioOutputModule.acknowledgement == nil)
        #expect(!AudioOutputModule.acceptsDrops)
    }

    @Test func startReadsTheOutputAndAsksNothing() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        let module = AudioOutputModule(system: { system })

        try module.start(context: recorder.context)
        defer { module.stop() }
        await eventually { module.controller?.current != nil }

        #expect(recorder.logs.count == 1)
        #expect(recorder.logs.first?.level == .info)
        #expect(recorder.published.isEmpty, "the first read isn't a change")
        #expect(recorder.permissionRequests.isEmpty)
        #expect(recorder.networkReads == 0)
        #expect(module.controller?.current?.name == "MacBook Pro Speakers")
        #expect(module.trayPage?.id == "audioOutput")
        #expect(system.isObserving)
    }

    @Test func stopAfterStartIsFine() async throws {
        let recorder = try ContextRecorder(module: "audioOutput")
        defer { recorder.tearDown() }
        let system = FakeOutputSystem()
        let module = AudioOutputModule(system: { system })

        try module.start(context: recorder.context)
        await eventually { system.isObserving }
        module.stop()
        await drain(system)

        #expect(recorder.logs.count == 1)
        #expect(!system.isObserving)
        #expect(module.trayPage == nil)
    }

    @Test func drawsOnlyItsOwnActivities() {
        let module = AudioOutputModule()

        #expect(module.compactView(for: ActivityID(module: "audioOutput", key: "demo"), lane: .trailing) != nil)
        #expect(module.compactView(for: ActivityID(module: "audioOutput", key: AudioOutputController.routeActivity), lane: .trailing) != nil)
        #expect(module.compactView(for: ActivityID(module: "audioOutput", key: "unknown"), lane: .trailing) == nil)
        #expect(module.compactView(for: ActivityID(module: "otherModule", key: "demo"), lane: .trailing) == nil)
    }
}

@MainActor
@Suite("HUDModule")
struct HUDModuleTests {
    private var devices: DeviceSources {
        DeviceSources(bluetooth: { FakeBluetooth() }, batteries: { FakeBatteries() }, power: { FakePower() })
    }

    @Test func declaresItsIDAndPermissions() {
        let module = HUDModule(devices: devices)
        #expect(module.id.rawValue == "huds")
        #expect(module.permissions == [.inputMonitoring], "Bluetooth only while a device switch is on")
        #expect(HUDModule.mayRequest == [.bluetooth], "The fixed bound: Bluetooth only, Input Monitoring is read, never asked for")
    }

    @Test func declaresItsStaticMetadata() {
        #expect(HUDModule.moduleID.rawValue == "huds")
        #expect(HUDModule().id == HUDModule.moduleID)
        #expect(HUDModule.networkHosts.isEmpty)
        #expect(HUDModule.acknowledgement == nil)
        #expect(!HUDModule.acceptsDrops)
    }

    @Test("Without the app's half of admission it logs once, takes no key and asks for nothing")
    func startLogsOnceAndStartsNothing() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let module = HUDModule(devices: devices)

        try module.start(context: recorder.context)

        #expect(recorder.logs.count == 1)
        #expect(recorder.logs.first?.level == .notice)
        #expect(recorder.published.isEmpty)
        #expect(recorder.ended.isEmpty)
        #expect(recorder.permissionRequests.isEmpty)
        #expect(recorder.networkReads == 0)
        module.stop()
    }

    @Test("The live declaration follows the device switches")
    func permissionsTrackTheSwitches() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        recorder.context.defaults.set(true, forKey: DeviceSettings.Key.devices)
        let module = HUDModule(devices: devices)
        try module.start(context: recorder.context)
        defer { module.stop() }
        #expect(module.permissions == [.inputMonitoring, .bluetooth])
        module.currentDeviceSettings?.devices = false
        #expect(module.permissions == [.inputMonitoring])
    }

    @Test func stopAfterStartIsFine() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let module = HUDModule(devices: devices)

        try module.start(context: recorder.context)
        module.stop()

        #expect(recorder.logs.count == 1)
    }

    @Test func drawsOnlyItsOwnActivities() {
        let module = HUDModule(devices: devices)

        #expect(module.compactView(for: ActivityID(module: "huds", key: "demo"), lane: .trailing) != nil)
        #expect(module.compactView(for: ActivityID(module: "huds", key: "hud"), lane: .trailing) == nil, "The HUD draws in the overlay lane")
        #expect(module.bannerView(for: ActivityID(module: "huds", key: "hud")) == nil, "Nothing before start")
        #expect(module.compactView(for: ActivityID(module: "otherModule", key: "demo"), lane: .trailing) == nil)
    }
}

@MainActor
@Suite("NotchAudio modules")
struct NotchAudioModulesTests {
    @Test func neitherModuleDrawsTheOthersActivities() {
        #expect(AudioOutputModule().compactView(for: ActivityID(module: "huds", key: "demo"), lane: .trailing) == nil)
        #expect(HUDModule().compactView(for: ActivityID(module: "audioOutput", key: "demo"), lane: .trailing) == nil)
    }
}
