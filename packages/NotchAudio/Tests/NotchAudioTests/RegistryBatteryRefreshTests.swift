//
//  RegistryBatteryRefreshTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

@testable import NotchAudio
import NotchCoreUI
import NotchModuleTestSupport
import Testing

@MainActor
@Suite("Bluetooth battery refreshes")
final class RegistryBatteryRefreshTests {
    private let mouse = ConnectedDevice(identity: DeviceIdentity(address: "11-22-33-44-55-66"), name: "Mouse", kind: .generic)
    private let keyboard = ConnectedDevice(identity: DeviceIdentity(address: "aa-bb-cc-dd-ee-ff"), name: "Keyboard", kind: .generic)
    private let recorder: ContextRecorder
    private let settings: DeviceSettings
    private let bluetooth = FakeBluetooth()
    private var scans = 0
    private var records: [[String: Any]] = []

    init() throws {
        recorder = try ContextRecorder(module: "huds", permissionStatus: { _ in .granted })
        settings = DeviceSettings(defaults: recorder.context.defaults)
        settings.devices = true
        settings.deviceBattery = true
        settings.macBattery = false
        bluetooth.connected = [mouse, keyboard]
    }

    isolated deinit {
        recorder.tearDown()
    }

    private func makeController() -> DevicesController {
        let reader = RegistryBatteryReader {
            self.scans += 1
            return self.records
        }
        return DevicesController(
            context: recorder.context, settings: settings, bluetooth: bluetooth,
            batteries: reader, power: FakePower(), retryDelay: .zero
        )
    }

    @Test("Each refresh takes one new reading for all eligible devices", arguments: [1, 2])
    func refreshes(count: Int) {
        bluetooth.connected = Array(bluetooth.connected.prefix(count))
        records = bluetooth.connected.map { ["DeviceAddress": $0.identity.address, "BatteryPercent": 80] }
        let controller = makeController()
        defer { controller.stop() }
        controller.start()
        #expect(scans == 1)
        controller.sync()
        #expect(scans == 2)
        controller.didWake()
        #expect(scans == 3)
        #expect(controller.model.banners.isEmpty)

        records = [
            ["DeviceAddress": keyboard.identity.address, "BatteryPercent": 7],
            ["DeviceAddress": mouse.identity.address, "BatteryPercent": 3],
        ]
        controller.reread()
        #expect(scans == 4)
        let banners = controller.model.banners.values.map(\.content)
        #expect(banners.count == count)
        #expect(banners.contains(.deviceLow(name: "Mouse", components: [.init(component: nil, level: 3)], isAccessory: false)))
        if count == 2 {
            #expect(banners.contains(.deviceLow(name: "Keyboard", components: [.init(component: nil, level: 7)], isAccessory: false)))
        }
    }

    @Test("An empty scan covers this refresh only. A later reading can start periodic checks.")
    func emptyRegistry() {
        let controller = makeController()
        defer { controller.stop() }
        controller.didWake()
        #expect(scans == 1)
        #expect(!controller.isRereading)
        records = [["DeviceAddress": keyboard.identity.address, "BatteryPercent": 80]]
        controller.didWake()
        #expect(scans == 2)
        #expect(controller.isRereading)
    }

    @Test("Only enabled alarms refresh at startup and wake. A later connection reads current levels.")
    func mixedDevices() {
        let pods = ConnectedDevice(identity: DeviceIdentity(address: "00-00-00-00-00-01"), name: "Pods", kind: .airPods(product: 0x2014))
        settings.airPods = true
        settings.airPodsLow = false
        settings.deviceBattery = false
        bluetooth.connected = [mouse, pods]
        records = [["DeviceAddress": keyboard.identity.address, "BatteryPercent": 80]]
        let controller = makeController()
        defer { controller.stop() }
        controller.start()
        #expect(scans == 0)
        controller.didWake()
        #expect(scans == 0)
        controller.sync()
        #expect(scans == 0)
        #expect(!controller.isRereading)
        settings.deviceBattery = true
        records = [["DeviceAddress": keyboard.identity.address, "BatteryPercent": 3]]
        bluetooth.send(keyboard, true)
        #expect(scans == 1)
        #expect(controller.model.banners.values.contains {
            $0.content == .connected(name: "Keyboard", kind: .generic, levels: DeviceBatteryLevels(single: 3))
        })
    }

    @Test("Disabled readings, invalid addresses and denied access never scan the registry")
    func noEligibleDevice() {
        settings.deviceBattery = false
        let controller = makeController()
        defer { controller.stop() }
        controller.sync()
        #expect(scans == 0)
        settings.deviceBattery = true
        bluetooth.connected = [ConnectedDevice(identity: DeviceIdentity(address: "invalid"), name: nil, kind: .generic)]
        controller.didWake()
        #expect(scans == 0)
        bluetooth.connected = [mouse]
        recorder.permissionStatus = { _ in .denied }
        controller.didWake()
        #expect(scans == 0)
    }

    @Test("Losing access after the first reading prevents a second device from using it")
    func revokedDuringRefresh() {
        records = bluetooth.connected.map { ["DeviceAddress": $0.identity.address, "BatteryPercent": 3] }
        recorder.permissionStatus = { [weak self] _ in self?.scans == 0 ? .granted : .denied }
        let controller = makeController()
        defer { controller.stop() }
        controller.sync()
        #expect(scans == 1)
        #expect(controller.model.bluetoothStatus == .denied)
        #expect(controller.model.banners.count == 1)
    }

    @Test("A new connection and its retry each look again for a late registry entry")
    func arrivalAndRetry() async throws {
        bluetooth.connected = [mouse]
        bluetooth.second = [mouse, keyboard]
        let controller = makeController()
        defer { controller.stop() }
        controller.sync()
        #expect(scans == 2)
        let retry = try #require(controller.batteryRetries[keyboard.identity])
        records = [["DeviceAddress": keyboard.identity.address, "BatteryPercent": 80]]
        await retry.value
        #expect(scans == 3)
        #expect(controller.isRereading)
    }
}
