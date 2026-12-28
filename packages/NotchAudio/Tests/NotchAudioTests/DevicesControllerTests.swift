//
//  DevicesControllerTests.swift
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
final class FakeBluetooth: BluetoothDeviceSource {
    var connected: [ConnectedDevice] = []
    var onChange: ((ConnectedDevice, Bool, Int) -> Void)?
    var generation = 0
    var reads = 0

    func connectedDevices() -> [ConnectedDevice] {
        reads += 1
        return connected
    }

    var resyncs = 0

    func resync() -> [ConnectedDevice] {
        resyncs += 1
        return connected
    }

    var mayTouch: () -> Bool = { false }
    var lost: () -> Void = { /* Not started. */ }
    var described = 0
    var watched = 0

    /// The watcher's own snapshot, once registered; the controller's otherwise.
    var second: [ConnectedDevice]?

    func start(
        generation: Int,
        mayTouch: @escaping @MainActor () -> Bool,
        lost: @escaping @MainActor () -> Void,
        onChange: @escaping @MainActor (ConnectedDevice, Bool, Int) -> Void
    ) -> [ConnectedDevice] {
        guard mayTouch() else {
            lost()
            return []
        }
        self.generation = generation
        self.mayTouch = mayTouch
        self.lost = lost
        self.onChange = onChange
        return second ?? connected
    }

    func stop() {
        onChange = nil
    }

    /// Through the same guards as the receiver: generation, status, then the device and its watch.
    func send(_ device: ConnectedDevice, _ isConnected: Bool) {
        guard let onChange else { return }
        IOBluetoothDeviceSource.deliver(
            registration: generation,
            current: generation,
            mayTouch: mayTouch,
            lost: lost,
            describe: {
                described += 1
                return device
            },
            watch: {
                watched += 1
                return true
            },
            deliver: { onChange($0, isConnected, self.generation) }
        )
    }
}

@MainActor
final class FakeBatteries: DeviceBatteryReader {
    var levels: [DeviceIdentity: DeviceBatteryLevels] = [:]
    var reads = 0

    func levels(of device: DeviceIdentity) -> DeviceBatteryLevels? {
        reads += 1
        return levels[device]
    }
}

@MainActor
final class FakePower: MacPowerSource {
    var state: MacPowerState?
    var onChange: (() -> Void)?

    func read() -> MacPowerState? {
        state
    }

    func start(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
    }

    func stop() {
        onChange = nil
    }
}

@MainActor
func make(
    _ recorder: ContextRecorder,
    bluetooth: any BluetoothDeviceSource = FakeBluetooth(),
    batteries: FakeBatteries = FakeBatteries(),
    power: FakePower = FakePower(),
    configure: (DeviceSettings) -> Void = { _ in /* Defaults. */ },
    isForeground: @escaping @MainActor () -> Bool = { true }
) -> DevicesController {
    let settings = DeviceSettings(defaults: recorder.context.defaults)
    configure(settings)
    return DevicesController(context: recorder.context, settings: settings, bluetooth: bluetooth, batteries: batteries, power: power, isForeground: isForeground)
}

@MainActor
@Suite("Devices controller", .serialized)
struct DevicesControllerTests {
    private let pods = ConnectedDevice(identity: DeviceIdentity(address: "aa-bb"), name: "Test Pods", kind: .airPods(product: 0x2014))
    private let mouse = ConnectedDevice(identity: DeviceIdentity(address: "cc-dd"), name: "Test Mouse", kind: .generic)

    @Test("Bluetooth stays untouched while its switches are off or it isn't allowed, and nothing is asked")
    func bluetoothOnlyWhenAllowed() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: { _ in .notAsked })
        defer { recorder.tearDown() }
        let bluetooth = FakeBluetooth()
        let controller = make(recorder, bluetooth: bluetooth) { $0.airPods = true }
        controller.start()
        defer { controller.stop() }
        #expect(bluetooth.reads == 0)
        #expect(bluetooth.onChange == nil)
        #expect(recorder.permissionRequests.isEmpty)
        let off = make(recorder, bluetooth: bluetooth) { $0.airPods = false }
        recorder.permissionStatus = { _ in .granted }
        off.start()
        defer { off.stop() }
        #expect(bluetooth.reads == 0, "Allowed, but no switch is on")
    }

    @Test("A device connected at start gets no banner; a new one does, with its kind's length; a disconnect banners too")
    func banners() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: { $0 == .bluetooth ? .granted : .notAsked })
        defer { recorder.tearDown() }
        let bluetooth = FakeBluetooth()
        bluetooth.connected = [pods]
        let controller = make(recorder, bluetooth: bluetooth) {
            $0.airPods = true
            $0.devices = true
            $0.macBattery = false
        }
        controller.start()
        defer { controller.stop() }
        bluetooth.send(pods, true)
        #expect(recorder.published.isEmpty, "Registration's callback for a device already connected")
        bluetooth.send(mouse, true)
        let banner = try #require(recorder.published.last)
        #expect(banner.id.key == DevicesController.deviceKey + "-1")
        #expect(banner.expiresAt == recorder.now.addingTimeInterval(3))
        #expect(controller.model.banners[DevicesController.deviceKey + "-1"] == DeviceBanner(content: .connected(name: "Test Mouse", kind: .generic, levels: nil)))
        bluetooth.send(pods, false)
        #expect(controller.model.banners[DevicesController.deviceKey + "-2"] == DeviceBanner(content: .disconnected(name: "Test Pods", kind: .airPods(product: 0x2014))), "Each device's banner has its own key")
        #expect(controller.model.banners[DevicesController.deviceKey + "-1"] != nil, "The mouse's is still there")
        bluetooth.send(pods, true)
        #expect(recorder.published.last?.expiresAt == recorder.now.addingTimeInterval(5), "AirPods' own length")
    }

    @Test("No device name or address is ever logged")
    func noNamesInLogs() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: { $0 == .bluetooth ? .granted : .notAsked })
        defer { recorder.tearDown() }
        let bluetooth = FakeBluetooth()
        let controller = make(recorder, bluetooth: bluetooth) { $0.devices = true }
        controller.start()
        defer { controller.stop() }
        bluetooth.send(mouse, true)
        bluetooth.send(mouse, false)
        #expect(!recorder.logs.isEmpty)
        for line in recorder.logs {
            #expect(!line.message.contains("Test Mouse"))
            #expect(!line.message.contains("cc-dd"))
        }
    }

    @Test("A callback after Bluetooth is switched off does nothing")
    func lateCallback() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: { $0 == .bluetooth ? .granted : .notAsked })
        defer { recorder.tearDown() }
        let bluetooth = FakeBluetooth()
        var settings: DeviceSettings?
        let controller = make(recorder, bluetooth: bluetooth) {
            $0.devices = true
            settings = $0
        }
        controller.start()
        defer { controller.stop() }
        let generation = bluetooth.generation
        settings?.devices = false
        controller.sync()
        controller.bluetoothChanged(mouse, connected: true, generation: generation)
        #expect(recorder.published.isEmpty)
    }

    @Test("A component's level below its threshold warns once, at connect too; levels come only from the reader")
    func airPodsLowBattery() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: { $0 == .bluetooth ? .granted : .notAsked })
        defer { recorder.tearDown() }
        let bluetooth = FakeBluetooth(), batteries = FakeBatteries()
        let controller = make(recorder, bluetooth: bluetooth, batteries: batteries) {
            $0.airPods = true
            $0.macBattery = false
        }
        controller.start()
        defer { controller.stop() }
        batteries.levels[pods.identity] = DeviceBatteryLevels(left: 8, right: 60, batteryCase: 90)
        bluetooth.send(pods, true)
        let low = recorder.published.filter { $0.id.key.hasPrefix(DevicesController.deviceLowKey) }
        #expect(low.count == 1)
        #expect(controller.model.banners[DevicesController.deviceLowKey + "-1"] == DeviceBanner(content: .deviceLow(name: "Test Pods", components: [DeviceBanner.Low(component: "Left", level: 8)])))
        #expect(controller.model.banners[DevicesController.deviceKey + "-1"] == DeviceBanner(content: .connected(name: "Test Pods", kind: .airPods(product: 0x2014), levels: DeviceBatteryLevels(left: 8, right: 60, batteryCase: 90))))
    }

    @Test("The Mac: a first reading below warns on battery; plugging in banners; only an observed charge to the full flag says charged and re-arms")
    func macBattery() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let power = FakePower()
        power.state = MacPowerState(level: 8, isPluggedIn: false, isCharging: false, charged: nil)
        let controller = make(recorder, power: power)
        controller.start()
        defer { controller.stop() }
        #expect(controller.model.banners[DevicesController.macLowKey] == DeviceBanner(content: .macLow(level: 8)))
        power.state = MacPowerState(level: 9, isPluggedIn: true, isCharging: true, charged: nil)
        controller.powerChanged()
        #expect(controller.model.banners[DevicesController.macKey] == DeviceBanner(content: .charging(level: 9)))
        power.state = MacPowerState(level: 100, isPluggedIn: true, isCharging: false, charged: .full)
        controller.powerChanged()
        #expect(controller.model.banners[DevicesController.macKey] == DeviceBanner(content: .charged))
        let lowBefore = recorder.published.filter { $0.id.key == DevicesController.macLowKey }.count
        power.state = MacPowerState(level: 7, isPluggedIn: false, isCharging: false, charged: nil)
        controller.powerChanged()
        #expect(recorder.published.filter { $0.id.key == DevicesController.macLowKey }.count == lowBefore + 1, "Re-armed by the observed charge")
    }

    @Test("A launch below the threshold while plugged in doesn't warn; unplugged, it does")
    func pluggedInAtLaunch() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let power = FakePower()
        power.state = MacPowerState(level: 6, isPluggedIn: true, isCharging: false, charged: nil)
        let controller = make(recorder, power: power)
        controller.start()
        defer { controller.stop() }
        #expect(controller.model.banners[DevicesController.macLowKey] == nil)
        power.state = MacPowerState(level: 6, isPluggedIn: false, isCharging: false, charged: nil)
        controller.powerChanged()
        #expect(controller.model.banners[DevicesController.macLowKey] == DeviceBanner(content: .macLow(level: 6)))
    }

    @Test("The Mac's power is read again at wake whatever the Bluetooth switches say")
    func wakeReadsPower() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let power = FakePower()
        power.state = MacPowerState(level: 50, isPluggedIn: true, isCharging: true, charged: nil)
        let controller = make(recorder, power: power)
        controller.start()
        defer { controller.stop() }
        power.state = MacPowerState(level: 50, isPluggedIn: false, isCharging: false, charged: nil)
        power.state = MacPowerState(level: 4, isPluggedIn: false, isCharging: false, charged: nil)
        controller.didWake()
        #expect(controller.model.banners[DevicesController.macLowKey] == DeviceBanner(content: .macLow(level: 4)))
    }

    @Test("The full flag alone shows \"Charged\" once; only an observed charge to it re-arms")
    func chargedNeedsTheTransition() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let power = FakePower()
        power.state = MacPowerState(level: 9, isPluggedIn: false, isCharging: false, charged: nil)
        let controller = make(recorder, power: power)
        controller.start()
        defer { controller.stop() }
        // A charging pause before sleep, then the full flag at wake.
        power.state = MacPowerState(level: 99, isPluggedIn: true, isCharging: false, charged: nil)
        controller.powerChanged()
        power.state = MacPowerState(level: 100, isPluggedIn: true, isCharging: false, charged: .full)
        controller.didWake()
        #expect(controller.model.banners[DevicesController.macKey] == DeviceBanner(content: .charged))
        let charged = recorder.published.filter { $0.id.key == DevicesController.macKey }.count
        controller.powerChanged()
        #expect(recorder.published.filter { $0.id.key == DevicesController.macKey }.count == charged, "Once")
        let lows = recorder.published.filter { $0.id.key == DevicesController.macLowKey }.count
        power.state = MacPowerState(level: 8, isPluggedIn: false, isCharging: false, charged: nil)
        controller.powerChanged()
        #expect(recorder.published.filter { $0.id.key == DevicesController.macLowKey }.count == lows, "Not re-armed: no charge was seen")
    }

    @Test("A threshold edit is re-evaluated at once")
    func thresholdEdit() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let power = FakePower()
        power.state = MacPowerState(level: 12, isPluggedIn: false, isCharging: false, charged: nil)
        var settings: DeviceSettings?
        let controller = make(recorder, power: power) { settings = $0 }
        controller.start()
        defer { controller.stop() }
        #expect(controller.model.banners[DevicesController.macLowKey] == nil)
        settings?.macThreshold = 15
        controller.sync()
        #expect(controller.model.banners[DevicesController.macLowKey] == DeviceBanner(content: .macLow(level: 12)))
    }

    @Test("Bluetooth revoked with a banner up and a watch active: the next callback looks at nothing and watches nothing, and the banner goes")
    func revocation() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: { $0 == .bluetooth ? .granted : .notAsked })
        defer { recorder.tearDown() }
        let bluetooth = FakeBluetooth()
        let controller = make(recorder, bluetooth: bluetooth) {
            $0.devices = true
            $0.macBattery = false
        }
        controller.start()
        defer { controller.stop() }
        bluetooth.send(mouse, true)
        let published = recorder.published.count
        let reads = bluetooth.reads, described = bluetooth.described, watched = bluetooth.watched
        recorder.permissionStatus = { _ in .denied }
        bluetooth.send(mouse, false)
        #expect(bluetooth.described == described && bluetooth.watched == watched, "Nothing looked at, nothing watched")
        #expect(recorder.published.count == published)
        #expect(bluetooth.reads == reads)
        #expect(bluetooth.onChange == nil, "Stopped")
        #expect(recorder.ended.contains(ActivityID(module: "huds", key: DevicesController.deviceKey + "-1")), "The banner already up goes")
    }

    @Test("A wake after the status reset (tccutil reset reads as not asked) enumerates and resyncs nothing")
    func wakeAfterReset() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: { $0 == .bluetooth ? .granted : .notAsked })
        defer { recorder.tearDown() }
        let bluetooth = FakeBluetooth()
        let controller = make(recorder, bluetooth: bluetooth) {
            $0.devices = true
            $0.macBattery = false
        }
        controller.start()
        defer { controller.stop() }
        let reads = bluetooth.reads
        recorder.permissionStatus = { _ in .notAsked }
        controller.didWake()
        #expect(bluetooth.resyncs == 0)
        #expect(bluetooth.reads == reads)
        #expect(bluetooth.onChange == nil)
    }

    @Test("A re-read tick after the status reset reads nothing and stops")
    func rereadAfterReset() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: { $0 == .bluetooth ? .granted : .notAsked })
        defer { recorder.tearDown() }
        let bluetooth = FakeBluetooth(), batteries = FakeBatteries()
        let controller = make(recorder, bluetooth: bluetooth, batteries: batteries) {
            $0.airPods = true
            $0.macBattery = false
        }
        controller.start()
        defer { controller.stop() }
        batteries.levels[pods.identity] = DeviceBatteryLevels(left: 60)
        bluetooth.send(pods, true)
        #expect(controller.isRereading)
        recorder.permissionStatus = { _ in .notAsked }
        let reads = batteries.reads
        controller.reread()
        #expect(batteries.reads == reads)
        #expect(bluetooth.onChange == nil)
        #expect(!controller.isRereading)
    }

    @Test("An AirPods threshold edit re-evaluates connected accessories at once; AirPods off and on restarts the re-read")
    func accessorySettings() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: { $0 == .bluetooth ? .granted : .notAsked })
        defer { recorder.tearDown() }
        let bluetooth = FakeBluetooth(), batteries = FakeBatteries()
        var settings: DeviceSettings?
        let controller = make(recorder, bluetooth: bluetooth, batteries: batteries) {
            $0.airPods = true
            $0.devices = true
            $0.macBattery = false
            settings = $0
        }
        controller.start()
        defer { controller.stop() }
        batteries.levels[pods.identity] = DeviceBatteryLevels(left: 12)
        bluetooth.send(pods, true)
        #expect(controller.model.banners[DevicesController.deviceLowKey + "-1"] == nil)
        settings?.airPodsThreshold = 15
        controller.sync()
        #expect(controller.model.banners[DevicesController.deviceLowKey + "-1"] == DeviceBanner(content: .deviceLow(name: "Test Pods", components: [DeviceBanner.Low(component: "Left", level: 12)])))
        settings?.airPods = false
        controller.sync()
        #expect(!controller.isRereading)
        settings?.airPods = true
        controller.sync()
        #expect(controller.isRereading, "Restarted")
    }

    @Test("Two accessories' banners have keys of their own, so neither replaces the other")
    func twoDevices() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: { $0 == .bluetooth ? .granted : .notAsked })
        defer { recorder.tearDown() }
        let bluetooth = FakeBluetooth(), batteries = FakeBatteries()
        let other = ConnectedDevice(identity: DeviceIdentity(address: "ee-ff"), name: "Other Pods", kind: .airPods(product: 0x2013))
        let controller = make(recorder, bluetooth: bluetooth, batteries: batteries) {
            $0.airPods = true
            $0.macBattery = false
        }
        controller.start()
        defer { controller.stop() }
        batteries.levels[pods.identity] = DeviceBatteryLevels(left: 5)
        batteries.levels[other.identity] = DeviceBatteryLevels(right: 6)
        bluetooth.send(pods, true)
        bluetooth.send(other, true)
        let keys = Set(recorder.published.map(\.id.key).filter { $0.hasPrefix(DevicesController.deviceLowKey) })
        #expect(keys.count == 2)
        #expect(keys.allSatisfy { !$0.contains("Pods") && !$0.contains("ee-ff") && !$0.contains("aa-bb") }, "Opaque keys")
    }

    @Test("At wake the watches are resynced: a device only the wake shows as connected is watched, and its reconnect banners")
    func wakeResync() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: { $0 == .bluetooth ? .granted : .notAsked })
        defer { recorder.tearDown() }
        let bluetooth = FakeBluetooth()
        let controller = make(recorder, bluetooth: bluetooth) {
            $0.devices = true
            $0.macBattery = false
        }
        controller.start()
        defer { controller.stop() }
        bluetooth.connected = [mouse]
        controller.didWake()
        #expect(bluetooth.resyncs == 1)
        #expect(recorder.published.isEmpty, "Seeded silently")
        bluetooth.send(mouse, false)
        #expect(controller.model.banners[DevicesController.deviceKey + "-1"] == DeviceBanner(content: .disconnected(name: "Test Mouse", kind: .generic)))
        bluetooth.send(mouse, true)
        #expect(controller.model.banners[DevicesController.deviceKey + "-1"] == DeviceBanner(content: .connected(name: "Test Mouse", kind: .generic, levels: nil)))
    }

    @Test("Two components low in one reading share a banner; a Mac alert landing with them keeps its own")
    func severalLow() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: { $0 == .bluetooth ? .granted : .notAsked })
        defer { recorder.tearDown() }
        let bluetooth = FakeBluetooth(), batteries = FakeBatteries(), power = FakePower()
        power.state = MacPowerState(level: 5, isPluggedIn: false, isCharging: false, charged: nil)
        let controller = make(recorder, bluetooth: bluetooth, batteries: batteries, power: power) { $0.airPods = true }
        controller.start()
        defer { controller.stop() }
        batteries.levels[pods.identity] = DeviceBatteryLevels(left: 8, right: 7, batteryCase: 90)
        bluetooth.send(pods, true)
        #expect(controller.model.banners[DevicesController.deviceLowKey + "-1"] == DeviceBanner(content: .deviceLow(
            name: "Test Pods", components: [DeviceBanner.Low(component: "Left", level: 8), DeviceBanner.Low(component: "Right", level: 7)]
        )))
        #expect(controller.model.banners[DevicesController.macLowKey] == DeviceBanner(content: .macLow(level: 5)))
        #expect(recorder.published.filter { $0.id.key.hasPrefix(DevicesController.deviceLowKey) }.count == 1)
    }

    @Test("The 60 s re-read runs only while a connected accessory has shown a level, and stops with AirPods off")
    func rereadTimer() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: { $0 == .bluetooth ? .granted : .notAsked })
        defer { recorder.tearDown() }
        let bluetooth = FakeBluetooth(), batteries = FakeBatteries()
        var settings: DeviceSettings?
        let controller = make(recorder, bluetooth: bluetooth, batteries: batteries) {
            $0.airPods = true
            $0.devices = true
            $0.macBattery = false
            settings = $0
        }
        controller.start()
        defer { controller.stop() }
        #expect(!controller.isRereading)
        batteries.levels[pods.identity] = DeviceBatteryLevels(left: 60, right: 60)
        bluetooth.send(pods, true)
        #expect(controller.isRereading)
        settings?.airPods = false
        controller.sync()
        #expect(!controller.isRereading, "Other devices still watched, but no accessory re-read")
    }

    @Test("A component that went low keeps its state across a disconnect and reconnect")
    func reconnectKeepsState() throws {
        let recorder = try ContextRecorder(module: "huds", permissionStatus: { $0 == .bluetooth ? .granted : .notAsked })
        defer { recorder.tearDown() }
        let bluetooth = FakeBluetooth(), batteries = FakeBatteries()
        let controller = make(recorder, bluetooth: bluetooth, batteries: batteries) {
            $0.airPods = true
            $0.macBattery = false
        }
        controller.start()
        defer { controller.stop() }
        batteries.levels[pods.identity] = DeviceBatteryLevels(left: 8)
        bluetooth.send(pods, true)
        bluetooth.send(pods, false)
        bluetooth.send(pods, true)
        #expect(recorder.published.filter { $0.id.key.hasPrefix(DevicesController.deviceLowKey) }.count == 1, "Warned once")
    }

    @Test("A pause of unknown reason while plugged in isn't called charged")
    func unknownPause() throws {
        let recorder = try ContextRecorder(module: "huds")
        defer { recorder.tearDown() }
        let power = FakePower()
        power.state = MacPowerState(level: 60, isPluggedIn: false, isCharging: false, charged: nil)
        let controller = make(recorder, power: power)
        controller.start()
        defer { controller.stop() }
        power.state = MacPowerState(level: 60, isPluggedIn: true, isCharging: false, charged: nil)
        controller.powerChanged()
        #expect(controller.model.banners[DevicesController.macKey] == DeviceBanner(content: .pluggedIn(level: 60)))
    }
}
