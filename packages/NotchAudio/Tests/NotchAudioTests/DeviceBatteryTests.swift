//
//  DeviceBatteryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchAudio
import NotchCoreUI
import NotchModuleTestSupport
import SwiftUI
import Testing

@MainActor
@Suite("Battery data and preferences")
struct DeviceBatteryTests {
    private let address = "aa-bb-cc-dd-ee-ff"
    private var device: DeviceIdentity { DeviceIdentity(address: address) }

    @Test("The public registry reader matches by address and separates the buds from the case")
    func matchingLevels() {
        let reader = RegistryBatteryReader(records: {
            [
                ["DeviceAddress": "11:22:33:44:55:66", "BatteryPercent": 1],
                ["DeviceAddress": "AA:BB:CC:DD:EE:FF", "BatteryPercentLeft": 0, "BatteryPercentRight": 100],
                ["BD_ADDR": "aabbccddeeff", "BatteryPercentCase": 8, "BatteryPercent": 50],
            ]
        })
        #expect(reader.levels(of: device) == DeviceBatteryLevels(left: 0, right: 100, batteryCase: 8))
    }

    @Test("Only Bluetooth serial numbers that match a complete device address can supply a single battery")
    func hidLevel() {
        let reader = RegistryBatteryReader(records: {
            [
                ["Transport": "USB", "SerialNumber": address, "BatteryPercent": 60],
                ["Transport": "Bluetooth Low Energy", "SerialNumber": address, "BatteryPercent": 30],
            ]
        })
        #expect(reader.levels(of: device) == DeviceBatteryLevels(single: 30))
    }

    @Test("Absent, ambiguous, invalid, stale or unrelated readings never become a low battery")
    func rejectsUnknown() {
        let records: [[String: Any]] = [
            ["Name": address, "BatteryPercent": 1],
            ["DeviceAddress": address, "Connected": false, "BatteryPercent": 1],
            ["DeviceAddress": address, "BatteryPercentLeft": true, "BatteryPercentRight": 1.5],
            ["DeviceAddress": address, "BatteryPercent": -1, "BatteryPercentCase": 255],
            ["DeviceAddress": address, "BatteryPercent": "4"],
            ["DeviceAddress": address, "BD_ADDR": "00:11:22:33:44:55", "BatteryPercent": 9],
        ]
        #expect(RegistryBatteryReader(records: { records }).levels(of: device) == nil)
        let conflict = [["DeviceAddress": address, "BatteryPercent": 3], ["DeviceAddress": address, "BatteryPercent": 65]] as [[String: Any]]
        #expect(RegistryBatteryReader(records: { conflict }).levels(of: device) == nil)
        #expect(RegistryBatteryReader(records: { [] }).levels(of: device) == nil)
        let invalid = DeviceIdentity(address: "aa--bbccddeeff")
        #expect(RegistryBatteryReader(records: { conflict }).levels(of: invalid) == nil)
    }

    @Test("Unrecognized source states or invalid capacities cannot trigger a Mac low alert")
    func rejectsUnknownPower() {
        let sample: [String: Any] = [
            "Type": "InternalBattery", "Current Capacity": 2, "Max Capacity": 100, "Power Source State": "Battery Power",
        ]
        for field in [["Power Source State": "Off Line"], ["Current Capacity": -1], ["Current Capacity": true], ["Max Capacity": 0]] as [[String: Any]] {
            #expect(MacPowerParser.parse(sample.merging(field) { _, new in new }) == nil)
        }
    }
}

extension DeviceBatteryTests {
    @Test("Plugging in, charging later and reaching full each cause one transition, following independent preferences")
    func macEvents() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let settings = DeviceSettings(defaults: recorder.context.defaults)
        let power = FakePower()
        let controller = DevicesController(context: recorder.context, settings: settings, bluetooth: FakeBluetooth(), batteries: FakeBatteries(), power: power)
        power.state = MacPowerState(level: 40, isPluggedIn: false, isCharging: false, charged: nil)
        controller.start()
        defer { controller.stop() }
        power.state?.isPluggedIn = true
        power.onChange?()
        let key = DevicesController.macKey
        #expect(controller.model.banners[key]?.content == .pluggedIn(level: 40))
        power.state?.isCharging = true
        power.onChange?()
        #expect(controller.model.banners[key]?.content == .charging(level: 40))
        power.state?.level = 60
        power.onChange?()
        #expect(recorder.published.count == 2)
        settings.macCharging = false
        controller.sync()
        #expect(controller.model.banners[key] == nil)
        power.state = MacPowerState(level: 100, isPluggedIn: true, isCharging: false, charged: .full)
        power.onChange?()
        #expect(controller.model.banners[key]?.content == .charged)
        settings.macCharged = false
        settings.macLow = false
        controller.sync()
        #expect(controller.model.banners[key] == nil)
        #expect(power.onChange == nil)
        power.state = MacPowerState(level: 5, isPluggedIn: false, isCharging: false, charged: nil)
        settings.macLow = true
        controller.sync()
        #expect(controller.model.banners[DevicesController.macLowKey]?.content == .macLow(level: 5))
        let restored = DeviceSettings(defaults: recorder.context.defaults)
        #expect(!restored.macCharging && !restored.macCharged && restored.macLow)
    }

    @Test("Other Bluetooth devices opt into battery alerts separately, stop on switch-off, and keep their type on disconnect")
    func genericBattery() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: { _ in .granted })
        defer { recorder.tearDown() }
        let settings = DeviceSettings(defaults: recorder.context.defaults)
        settings.devices = true
        settings.macBattery = false
        let bluetooth = FakeBluetooth(), batteries = FakeBatteries()
        let controller = DevicesController(context: recorder.context, settings: settings, bluetooth: bluetooth, batteries: batteries, power: FakePower())
        controller.start()
        defer { controller.stop() }
        let mouse = ConnectedDevice(identity: device, name: "Mouse", kind: .generic)
        batteries.levels[device] = DeviceBatteryLevels(single: 14)
        bluetooth.send(mouse, true)
        #expect(batteries.reads == 0)
        settings.deviceBattery = true
        settings.deviceThreshold = 15
        controller.sync()
        let low = DevicesController.deviceLowKey + "-1"
        #expect(controller.model.banners[low]?.content == .deviceLow(name: "Mouse", components: [.init(component: nil, level: 14)], isAccessory: false))
        #expect(controller.isRereading)
        settings.deviceBattery = false
        settings.deviceDisconnects = false
        controller.sync()
        #expect(!controller.isRereading)
        #expect(controller.model.banners[low] == nil)
        let count = recorder.published.count
        bluetooth.send(mouse, false)
        #expect(recorder.published.count == count)
        #expect(controller.model.banners[DevicesController.deviceKey + "-1"] == nil)
        let restored = DeviceSettings(defaults: recorder.context.defaults)
        #expect(!restored.deviceBattery && !restored.deviceDisconnects && restored.deviceThreshold == 15)
    }

    @Test("AirPods levels may be shown without alerts. A disconnect with missing service records keeps the connected identity")
    func airPodsLevelsOnly() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: { _ in .granted })
        defer { recorder.tearDown() }
        let settings = DeviceSettings(defaults: recorder.context.defaults)
        settings.airPods = true
        settings.airPodsLow = false
        let bluetooth = FakeBluetooth(), batteries = FakeBatteries()
        let controller = DevicesController(context: recorder.context, settings: settings, bluetooth: bluetooth, batteries: batteries, power: FakePower())
        controller.start()
        defer { controller.stop() }
        let beats = ConnectedDevice(identity: device, name: nil, kind: .beats(product: 0x2012))
        batteries.levels[device] = DeviceBatteryLevels(single: 3)
        bluetooth.send(beats, true)
        let key = DevicesController.deviceKey + "-1"
        #expect(controller.model.banners[key]?.content == .connected(name: nil, kind: beats.kind, levels: batteries.levels[device]))
        #expect(!controller.isRereading)
        settings.airPodsLow = true
        controller.sync()
        #expect(controller.isRereading)
        #expect(controller.model.banners[DevicesController.deviceLowKey + "-1"]?.content == .deviceLow(name: "Beats", components: [.init(component: nil, level: 3)]))
        bluetooth.send(ConnectedDevice(identity: device, name: nil, kind: .generic), false)
        #expect(controller.model.banners[key]?.content == .disconnected(name: nil, kind: beats.kind))
        #expect(!controller.isRereading)
        settings.airPodsDisconnects = false
        controller.sync()
        #expect(controller.model.banners[key] == nil)
    }
}

extension DeviceBatteryTests {
    @Test("A late level updates the existing connection without repeating it. A missing level gets just one retry.")
    func lateLevels() async throws {
        for found in [false, true] {
            let recorder = try ContextRecorder(module: "huds", permissionStatus: { _ in .granted })
            defer { recorder.tearDown() }
            let settings = DeviceSettings(defaults: recorder.context.defaults)
            settings.airPods = true
            let bluetooth = FakeBluetooth(), batteries = FakeBatteries()
            let controller = DevicesController(
                context: recorder.context, settings: settings, bluetooth: bluetooth, batteries: batteries, power: FakePower(), retryDelay: .zero
            )
            controller.start()
            defer { controller.stop() }
            let pods = ConnectedDevice(identity: device, name: "Pods", kind: .airPods(product: 0x2014))
            bluetooth.send(pods, true)
            if found { batteries.levels[device] = DeviceBatteryLevels(left: 9) }
            await controller.batteryRetries[device]?.value
            #expect(batteries.reads == 2)
            #expect(controller.batteryRetries.isEmpty)
            #expect(controller.isRereading == found)
            #expect(recorder.published.count == (found ? 2 : 1))
            let key = DevicesController.deviceKey + "-1"
            #expect(controller.model.banners[key]?.content == .connected(name: pods.name, kind: pods.kind, levels: batteries.levels[device]))
        }
    }

    @Test("A delayed battery check cannot outlive its device, switch, permission or module")
    func delayedCancellation() async throws {
        enum Change: CaseIterable { case disconnect, disable, revoke, stop }
        for change in Change.allCases {
            let recorder = try ContextRecorder(module: "huds", permissionStatus: { _ in .granted })
            defer { recorder.tearDown() }
            let settings = DeviceSettings(defaults: recorder.context.defaults)
            settings.airPods = true
            settings.devices = true
            let bluetooth = FakeBluetooth(), batteries = FakeBatteries()
            let controller = DevicesController(
                context: recorder.context, settings: settings, bluetooth: bluetooth, batteries: batteries, power: FakePower(), retryDelay: .zero
            )
            controller.start()
            defer { controller.stop() }
            let pods = ConnectedDevice(identity: device, name: "Pods", kind: .airPods(product: 0x2014))
            bluetooth.send(pods, true)
            let task = try #require(controller.batteryRetries[device])
            switch change {
            case .disconnect: bluetooth.send(pods, false)
            case .disable:
                settings.airPods = false
                controller.sync()
            case .revoke: recorder.permissionStatus = { _ in .denied }
            case .stop: controller.stop()
            }
            await task.value
            #expect(controller.batteryRetries.isEmpty)
            #expect(batteries.reads == 1)
            #expect(!controller.isRereading)
            if change == .revoke { #expect(bluetooth.onChange == nil) }
        }
    }

    @Test("A rapid switch off cancels a pending permission request before it asks")
    func noUnexpectedPermission() async throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: { _ in .notAsked })
        defer { recorder.tearDown() }
        let settings = DeviceSettings(defaults: recorder.context.defaults)
        settings.devices = true
        let controller = DevicesController(
            context: recorder.context, settings: settings, bluetooth: FakeBluetooth(), batteries: FakeBatteries(), power: FakePower(), isForeground: { true }
        )
        controller.start()
        defer { controller.stop() }
        controller.requestBluetooth()
        settings.devices = false
        controller.sync()
        await controller.bluetoothRequest?.value
        #expect(recorder.permissionRequests.isEmpty)
    }

    @Test("Only numeric amounts from a full address in network byte order match")
    func binaryAddress() {
        let reader = RegistryBatteryReader(records: {
            [
                ["DeviceAddress": Data([0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]), "BatteryPercent": 71],
                ["DeviceAddress": Data([0xAA, 0xBB, 0xCC]), "BatteryPercent": 1],
            ]
        })
        #expect(reader.levels(of: device) == DeviceBatteryLevels(single: 71))
    }
}

extension DeviceBatteryTests {
    @Test("The component detail survives long device names and the banners lay out without a window")
    func bannerDetails() {
        let name = String(repeating: "Sample ", count: 16)
        let components = DeviceBatteryLevels(left: 0, right: 79, batteryCase: 5)
        let pair = DeviceBanner.Content.connected(name: name, kind: .airPods(product: 0x2014), levels: components)
        let label = DeviceBannerView.label(pair)
        #expect(label.title.contains(name))
        #expect(label.levels == "left 0%, right 79%, case 5%")
        let low = DeviceBanner.Content.deviceLow(name: name, components: [.init(component: "Left", level: 0), .init(component: "Case", level: 5)])
        #expect(DeviceBannerView.label(low).levels == "Left 0%, Case 5%")
        let single = DeviceBanner.Content.deviceLow(name: name, components: [.init(component: nil, level: 8)])
        #expect(DeviceBannerView.label(single).levels == "8%")
        #expect(DeviceBannerView.summary(.init(single: 16)) == "16%")
        let model = DevicesModel()
        let samples: [DeviceBanner.Content] = [
            pair, low, .connected(name: nil, kind: .generic, levels: .init(single: 16)),
            .disconnected(name: nil, kind: .beats(product: 0x2012)), .macLow(level: 8),
            .pluggedIn(level: 10), .charging(level: 20), .charged,
        ]
        for sample in samples {
            model.banners["sample"] = DeviceBanner(content: sample)
            let host = NSHostingView(rootView: DeviceBannerView(model: model, key: "sample").frame(width: 310))
            #expect(host.window == nil)
            #expect(host.fittingSize.height > 0)
            #expect(!DeviceBannerView.label(sample).title.isEmpty)
        }
        #expect(DeviceBannerView.label(.charging(level: 19)).title == "Charging, 19%")
        #expect(DeviceBannerView.label(.charged).title == "Charged")
    }

    @Test("The alert options expand only for enabled groups. Rendering never requests Bluetooth.")
    func devicePreferences() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let settings = DeviceSettings(defaults: recorder.context.defaults)
        settings.macBattery = false
        let model = DevicesModel()
        func height() -> CGFloat {
            let view = DeviceSettingsView(
                settings: settings, model: model, requestBluetooth: { Issue.record("No request expected") }, changed: {}
            )
            let host = NSHostingView(rootView: view.frame(width: 450))
            #expect(host.window == nil)
            return host.fittingSize.height
        }
        let collapsed = height()
        settings.airPods = true
        let headphones = height()
        #expect(headphones > collapsed)
        settings.devices = true
        settings.deviceBattery = true
        settings.macBattery = true
        let all = height()
        #expect(all > headphones)
        model.bluetoothStatus = .denied
        #expect(height() > collapsed)
    }
}
