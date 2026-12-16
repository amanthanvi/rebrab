//
//  DevicesSettlementTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchAudio
import NotchCoreUI
import NotchModuleTestSupport
import Testing

/// The controller's start-up, wake, request and switch rules (S10, #123 round 3 items 2, 4, 5, 6
/// and 8), the revocation and start-up cases through the real IOBluetooth adapter and its receiver.
@MainActor
@Suite("Devices controller: round 3", .serialized)
struct DevicesSettlementTests {
    private let pods = ConnectedDevice(identity: DeviceIdentity(address: "aa-bb"), name: "Test Pods", kind: .airPods(product: 0x2014))
    private let mouse = ConnectedDevice(identity: DeviceIdentity(address: "cc-dd"), name: "Test Mouse", kind: .generic)
    private let firstKey = DevicesController.deviceKey + "-1"

    private func granted() throws -> ContextRecorder {
        try ContextRecorder(module: "huds", permissionStatus: { $0 == .bluetooth ? .granted : .notAsked })
    }

    private func make(
        _ recorder: ContextRecorder,
        bluetooth: any BluetoothDeviceSource,
        batteries: FakeBatteries = FakeBatteries(),
        power: FakePower = FakePower(),
        isForeground: @escaping @MainActor () -> Bool = { true },
        configure: (DeviceSettings) -> Void
    ) -> DevicesController {
        let settings = DeviceSettings(defaults: recorder.context.defaults)
        configure(settings)
        return DevicesController(context: recorder.context, settings: settings, bluetooth: bluetooth, batteries: batteries, power: power, isForeground: isForeground)
    }

    // MARK: Item 2: start-up

    @Test("A device seeded from the first snapshot and gone by the watcher's banners on its next connect")
    func seededThenGone() throws {
        let recorder = try granted()
        defer { recorder.tearDown() }
        let bluetooth = FakeBluetooth()
        bluetooth.connected = [pods]
        bluetooth.second = []
        let controller = make(recorder, bluetooth: bluetooth) {
            $0.airPods = true
            $0.macBattery = false
        }
        controller.start()
        defer { controller.stop() }
        #expect(recorder.published.isEmpty)
        bluetooth.send(pods, true)
        #expect(controller.model.banners[firstKey] == DeviceBanner(content: .connected(name: "Test Pods", kind: .airPods(product: 0x2014), levels: nil)))
    }

    @Test("A device only the watcher's snapshot shows is a connect, once: its queued callback adds nothing")
    func newBetweenSnapshots() throws {
        let recorder = try granted()
        defer { recorder.tearDown() }
        let bluetooth = FakeBluetooth()
        bluetooth.second = [mouse]
        let controller = make(recorder, bluetooth: bluetooth) {
            $0.devices = true
            $0.macBattery = false
        }
        controller.start()
        defer { controller.stop() }
        #expect(controller.model.banners[firstKey] == DeviceBanner(content: .connected(name: "Test Mouse", kind: .generic, levels: nil)))
        let published = recorder.published.count
        bluetooth.send(mouse, true)
        #expect(recorder.published.count == published, "Deduplicated against that state")
        bluetooth.send(mouse, false)
        #expect(controller.model.banners[firstKey] == DeviceBanner(content: .disconnected(name: "Test Mouse", kind: .generic)))
    }

    // MARK: Item 4: the live wiring

    @Test("Revoked with a banner up and a watch active: the registered callback looks at nothing, watches nothing, unregisters, and the banner goes")
    func revocationThroughTheReceiver() async throws {
        let recorder = try granted()
        defer { recorder.tearDown() }
        let system = FakeSystem()
        let device = FakeDevice("cc-dd", connected: false)
        system.devices = [device]
        let controller = make(recorder, bluetooth: IOBluetoothDeviceSource(system: system)) {
            $0.devices = true
            $0.macBattery = false
        }
        controller.start()
        defer { controller.stop() }
        device.connected = true
        system.connect(device)
        await drainMainQueue()
        #expect(controller.model.banners[firstKey] != nil, "A banner up")
        let watch = try #require(device.live.first, "A watch active")
        let connectNotice = try #require(system.connectNotices.last?.notice)
        let descriptions = device.descriptions, watches = device.watchCalls, enumerations = system.enumerations
        recorder.permissionStatus = { _ in .denied }
        device.describable = false
        device.dropConnection()
        await drainMainQueue()
        #expect(device.descriptions == descriptions, "Nothing looked at")
        #expect(device.watchCalls == watches, "Nothing watched")
        #expect(system.enumerations == enumerations)
        #expect(watch.unregistered && connectNotice.unregistered, "Unregistered")
        #expect(recorder.ended.contains(ActivityID(module: "huds", key: firstKey)), "The activity goes")
        #expect(controller.model.banners[firstKey] == nil, "And its model entry")
    }

    @Test("Status reset during the first enumeration: no later enumeration or registration")
    func resetDuringFirstEnumeration() throws {
        let recorder = try granted()
        defer { recorder.tearDown() }
        let system = FakeSystem()
        system.devices = [FakeDevice("cc-dd", connected: true)]
        system.duringEnumeration = { _ in recorder.permissionStatus = { _ in .notAsked } }
        let controller = make(recorder, bluetooth: IOBluetoothDeviceSource(system: system)) {
            $0.devices = true
            $0.macBattery = false
        }
        controller.start()
        defer { controller.stop() }
        #expect(system.enumerations == 1)
        #expect(system.connectRegistrations == 0)
        #expect(system.devices[0].watchCalls == 0)
    }

    @Test("Status reset as the connect notice registers: no second enumeration and no device watched")
    func resetDuringRegistration() throws {
        let recorder = try granted()
        defer { recorder.tearDown() }
        let system = FakeSystem()
        system.devices = [FakeDevice("cc-dd", connected: true)]
        system.duringConnectRegistration = { recorder.permissionStatus = { _ in .notAsked } }
        let controller = make(recorder, bluetooth: IOBluetoothDeviceSource(system: system)) {
            $0.devices = true
            $0.macBattery = false
        }
        controller.start()
        defer { controller.stop() }
        #expect(system.enumerations == 1)
        #expect(system.devices[0].watchCalls == 0)
        #expect(system.connectNotices.allSatisfy { $0.notice.unregistered }, "Its notice is unregistered")
    }

    // MARK: Item 5: wake

    @Test("Allowed while dormant: the wake starts Bluetooth silently, with no activation and no request")
    func wakeRecoversAGrant() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: { _ in .notAsked })
        defer { recorder.tearDown() }
        let bluetooth = FakeBluetooth()
        bluetooth.connected = [pods]
        bluetooth.second = [pods, mouse]
        let controller = make(recorder, bluetooth: bluetooth) {
            $0.airPods = true
            $0.devices = true
            $0.macBattery = false
        }
        controller.start()
        defer { controller.stop() }
        #expect(bluetooth.onChange == nil, "Dormant")
        recorder.permissionStatus = { $0 == .bluetooth ? .granted : .notAsked }
        controller.didWake()
        #expect(bluetooth.onChange != nil, "Started")
        #expect(bluetooth.resyncs == 0)
        #expect(recorder.published.isEmpty, "Seeded silently, the second snapshot's devices too")
        #expect(recorder.permissionRequests.isEmpty)
        bluetooth.send(mouse, true)
        #expect(recorder.published.isEmpty, "Its replayed callback is suppressed")
        bluetooth.send(mouse, false)
        #expect(controller.model.banners[firstKey] == DeviceBanner(content: .disconnected(name: "Test Mouse", kind: .generic)))
    }

    // MARK: Item 6: one request

    @Test("The switches and Allow… share one request; it asks only in the foreground and still unasked; Allow… comes back")
    func oneRequest() async throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: { _ in .notAsked })
        defer { recorder.tearDown() }
        @MainActor final class App {
            var isForeground = true
        }
        let app = App()
        let controller = make(recorder, bluetooth: FakeBluetooth(), isForeground: { app.isForeground }) {
            $0.devices = true
            $0.macBattery = false
        }
        controller.start()
        defer { controller.stop() }
        controller.requestBluetooth()
        controller.requestBluetooth()
        #expect(controller.model.requestingBluetooth, "Allow… hides")
        await controller.bluetoothRequest?.value
        #expect(recorder.permissionRequests == [.bluetooth], "One request")
        #expect(!controller.model.requestingBluetooth, "No decision: Allow… comes back")
        #expect(controller.bluetoothRequest == nil)
        app.isForeground = false
        controller.requestBluetooth()
        await controller.bluetoothRequest?.value
        #expect(recorder.permissionRequests.count == 1, "Not in the foreground")
        app.isForeground = true
        recorder.permissionStatus = { _ in .denied }
        controller.requestBluetooth()
        await controller.bluetoothRequest?.value
        #expect(recorder.permissionRequests.count == 1, "Decided since: a fresh status read")
    }

    @Test("A stop cancels the request in flight before it asks")
    func stopCancelsTheRequest() async throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: { _ in .notAsked })
        defer { recorder.tearDown() }
        let controller = make(recorder, bluetooth: FakeBluetooth()) {
            $0.devices = true
            $0.macBattery = false
        }
        controller.start()
        controller.requestBluetooth()
        let task = controller.bluetoothRequest
        controller.stop()
        await task?.value
        #expect(recorder.permissionRequests.isEmpty)
        #expect(!controller.model.requestingBluetooth)
    }

    // MARK: Item 8: banners end with their switch

    @Test("Mac battery off ends its banners and clears their entries")
    func macBannersEndWithTheSwitch() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let power = FakePower()
        power.state = MacPowerState(level: 8, isPluggedIn: false, isCharging: false, charged: nil)
        var settings: DeviceSettings?
        let controller = make(recorder, bluetooth: FakeBluetooth(), power: power) { settings = $0 }
        controller.start()
        defer { controller.stop() }
        power.state = MacPowerState(level: 9, isPluggedIn: true, isCharging: true, charged: nil)
        controller.powerChanged()
        #expect(controller.model.banners[DevicesController.macKey] != nil)
        #expect(controller.model.banners[DevicesController.macLowKey] == nil, "Charging dismisses the low warning")
        #expect(recorder.ended.contains(ActivityID(module: "huds", key: DevicesController.macLowKey)))
        settings?.macBattery = false
        controller.sync()
        #expect(controller.model.banners[DevicesController.macKey] == nil)
        #expect(controller.model.banners[DevicesController.macLowKey] == nil)
        #expect(recorder.ended.contains(ActivityID(module: "huds", key: DevicesController.macKey)))
        #expect(recorder.ended.contains(ActivityID(module: "huds", key: DevicesController.macLowKey)))
    }

    @Test("AirPods off ends the accessory banners, the low one too; another device's stays")
    func accessoryBannersEndWithTheSwitch() throws {
        let recorder = try granted()
        defer { recorder.tearDown() }
        let bluetooth = FakeBluetooth(), batteries = FakeBatteries()
        batteries.levels[pods.identity] = DeviceBatteryLevels(left: 5)
        var settings: DeviceSettings?
        let controller = make(recorder, bluetooth: bluetooth, batteries: batteries) {
            $0.airPods = true
            $0.devices = true
            $0.macBattery = false
            settings = $0
        }
        controller.start()
        defer { controller.stop() }
        bluetooth.send(pods, true)
        bluetooth.send(mouse, true)
        let podsKey = firstKey, lowKey = DevicesController.deviceLowKey + "-1", mouseKey = DevicesController.deviceKey + "-2"
        #expect(controller.model.banners[podsKey] != nil && controller.model.banners[lowKey] != nil && controller.model.banners[mouseKey] != nil)
        settings?.airPods = false
        controller.sync()
        #expect(controller.model.banners[podsKey] == nil)
        #expect(controller.model.banners[lowKey] == nil)
        #expect(recorder.ended.contains(ActivityID(module: "huds", key: podsKey)))
        #expect(recorder.ended.contains(ActivityID(module: "huds", key: lowKey)))
        #expect(controller.model.banners[mouseKey] != nil, "Other Bluetooth devices is still on")
    }
}
