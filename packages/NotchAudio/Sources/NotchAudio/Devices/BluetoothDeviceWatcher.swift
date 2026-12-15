//
//  BluetoothDeviceWatcher.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import IOBluetooth

/// One connected device, as the controller sees it. The name is for the banner only and never logged.
struct ConnectedDevice: Sendable, Equatable {
    var identity: DeviceIdentity
    var name: String?
    var kind: DeviceKind
}

/// Where the devices come from: IOBluetooth in the app, a fake in tests. Every touch follows a fresh
/// status read: the controller's before `connectedDevices()` and `resync()`, and `mayTouch` in
/// `start` and in every callback.
@MainActor
protocol BluetoothDeviceSource: AnyObject {
    /// The paired devices connected now.
    func connectedDevices() -> [ConnectedDevice]
    /// At wake: every connected device's disconnect watch is registered afresh, and the connected
    /// devices are returned.
    func resync() -> [ConnectedDevice]
    /// Starts the callbacks for one registration, tagged with `generation`, and returns the devices
    /// connected once they're registered. Each callback checks `mayTouch` before it looks at the
    /// device or touches a watch, and calls `lost` if it's false.
    func start(
        generation: Int,
        mayTouch: @escaping @MainActor () -> Bool,
        lost: @escaping @MainActor () -> Void,
        onChange: @escaping @MainActor (_ device: ConnectedDevice, _ connected: Bool, _ generation: Int) -> Void
    ) -> [ConnectedDevice]
    func stop()
}

/// Public IOBluetooth, as Triggers uses it (S10 plan §9): `pairedDevices()`,
/// `register(forConnectNotifications:selector:)` and each device's
/// `register(forDisconnectNotification:selector:)`. Target-action registrations, no private
/// selector, and nothing polls.
@MainActor
final class IOBluetoothDeviceSource: BluetoothDeviceSource {
    private let system: any BluetoothSystem
    private var receiver: BluetoothReceiver?
    /// Receivers of earlier registrations, kept for the source's lifetime: IOBluetooth doesn't say
    /// whether it retains its observer, and a callback may already be on its way.
    private var retired: [BluetoothReceiver] = []
    private var generation = 0
    private var mayTouch: @MainActor () -> Bool = { false }
    private var lost: @MainActor () -> Void = { /* Not started. */ }
    private var onChange: (@MainActor (ConnectedDevice, Bool, Int) -> Void)?
    private var connectNotice: (any BluetoothNotice)?
    private var watches = DeviceWatches()
    private var notices: [String: any BluetoothNotice] = [:]

    init(system: any BluetoothSystem = IOBluetoothSystem()) {
        self.system = system
    }

    func connectedDevices() -> [ConnectedDevice] {
        system.paired().filter { $0.isConnected() }.compactMap { $0.describeDevice() }
    }

    func resync() -> [ConnectedDevice] {
        let connected = system.paired().filter { $0.isConnected() }
        let plan = watches.resyncPlan(connected: Set(connected.compactMap(\.watchKey)))
        for address in plan.unregister { unwatch(address) }
        for device in connected where plan.register.contains(device.watchKey ?? "") {
            watchDisconnect(of: device)
        }
        return connected.compactMap { $0.describeDevice() }
    }

    /// Status, then the connect notice, then status again, then the snapshot and its watches: a
    /// device that connects as this runs is in the snapshot or brings a callback.
    func start(
        generation: Int,
        mayTouch: @escaping @MainActor () -> Bool,
        lost: @escaping @MainActor () -> Void,
        onChange: @escaping @MainActor (ConnectedDevice, Bool, Int) -> Void
    ) -> [ConnectedDevice] {
        stop()
        guard mayTouch() else {
            lost()
            return []
        }
        self.generation = generation
        self.mayTouch = mayTouch
        self.lost = lost
        self.onChange = onChange
        let receiver = BluetoothReceiver(generation: generation, owner: self)
        self.receiver = receiver
        connectNotice = system.watchConnects(with: receiver)
        guard mayTouch() else {
            lost()
            return []
        }
        let connected = system.paired().filter { $0.isConnected() }
        for device in connected { watchDisconnect(of: device) }
        return connected.compactMap { $0.describeDevice() }
    }

    func stop() {
        connectNotice?.unregister()
        connectNotice = nil
        for address in Array(notices.keys) { unwatch(address) }
        watches.removeAll()
        onChange = nil
        if let receiver { retired.append(receiver) }
        receiver = nil
        // Callbacks from the old registration carry its generation and do nothing.
        generation += 1
    }

    /// The receiver's callback, on the main actor.
    func received(generation: Int, connected: Bool, device: any BluetoothDeviceHandle, notice: any BluetoothNotice) {
        Self.deliver(
            registration: generation,
            current: self.generation,
            mayTouch: mayTouch,
            lost: lost,
            describe: { device.describeDevice() },
            watch: { [weak self] in self?.watchChange(device, connected: connected, notice: notice) ?? false },
            deliver: { [weak self] described in self?.onChange?(described, connected, generation) }
        )
    }

    /// A connect counts only while the device is connected, and installs its watch. A disconnect
    /// counts only through the device's current watch, which it uses up: if the device is back
    /// already, a fresh watch replaces it and nothing is shown. Returns whether to deliver.
    private func watchChange(_ device: any BluetoothDeviceHandle, connected: Bool, notice: any BluetoothNotice) -> Bool {
        guard let address = device.watchKey else { return false }
        if connected {
            guard device.isConnected() else { return false }
            watchDisconnect(of: device)
            return true
        }
        let token = ObjectIdentifier(notice)
        guard watches.tokens[address] == token else { return false }
        notices.removeValue(forKey: address)?.unregister()
        if watches.disconnect(address, token: token, stillConnected: device.isConnected()) { return true }
        watchDisconnect(of: device)
        return false
    }

    /// The guards, apart from IOBluetooth, so they can be tested: a stale registration does nothing,
    /// and with Bluetooth no longer allowed nothing is looked at or watched: the controller stops.
    static func deliver(
        registration: Int,
        current: Int,
        mayTouch: () -> Bool,
        lost: () -> Void,
        describe: () -> ConnectedDevice?,
        watch: () -> Bool,
        deliver: (ConnectedDevice) -> Void
    ) {
        guard registration == current else { return }
        guard mayTouch() else {
            lost()
            return
        }
        guard let described = describe(), watch() else { return }
        deliver(described)
    }

    nonisolated static func describe(_ device: IOBluetoothDevice) -> ConnectedDevice? {
        guard let address = device.addressString?.lowercased().replacingOccurrences(of: ":", with: "-"), !address.isEmpty else { return nil }
        return ConnectedDevice(identity: DeviceIdentity(address: address), name: device.name, kind: DeviceClassifier.kind(of: deviceIDRecords(of: device)))
    }

    /// Every PnP Information record of the device, from its cached service records (`services`),
    /// read as plain attribute maps.
    nonisolated static func deviceIDRecords(of device: IOBluetoothDevice) -> [DeviceIDRecord] {
        let services = (device.services as? [IOBluetoothSDPServiceRecord]) ?? []
        return DeviceIDExtraction.records(from: services.map(attributeMap))
    }

    /// A service record's attributes: the class list as 16-bit UUIDs, the rest as numbers.
    nonisolated static func attributeMap(_ record: IOBluetoothSDPServiceRecord) -> [Int: Any] {
        var map: [Int: Any] = [:]
        for (key, value) in (record.attributes as? [NSNumber: IOBluetoothSDPDataElement]) ?? [:] {
            let id = key.intValue
            if id == DeviceIDExtraction.serviceClassIDList {
                let elements = (value.getArrayValue() as? [IOBluetoothSDPDataElement]) ?? []
                map[id] = elements.compactMap { element -> Int? in
                    guard let short = element.getUUIDValue()?.getWithLength(2), short.length == 2 else { return nil }
                    let raw = short.bytes.assumingMemoryBound(to: UInt8.self)
                    return Int(raw[0]) << 8 | Int(raw[1])
                }
            } else if let number = value.getNumberValue() {
                map[id] = number.intValue
            }
        }
        return map
    }

    /// Records a watch only when IOBluetooth hands back its notice.
    private func watchDisconnect(of device: any BluetoothDeviceHandle) {
        guard let address = device.watchKey, let receiver else { return }
        unwatch(address)
        guard let notice = device.watchDisconnect(with: receiver) else { return }
        notices[address] = notice
        watches.install(address, token: ObjectIdentifier(notice))
    }

    private func unwatch(_ address: String) {
        notices[address]?.unregister()
        notices[address] = nil
        watches.remove(address)
    }
}

/// An AirPods or Beats device's battery levels, from public IOKit registry properties read
/// in-process (S10 plan §9). The first spike found none; the scan with AirPods connected is on the
/// user's list. Until it names properties, nothing is read and the banner shows the connection
/// without levels.
struct DeviceBatteryLevels: Sendable, Equatable {
    var left: Int?
    var right: Int?
    var batteryCase: Int?
    var single: Int?

    var isEmpty: Bool {
        left == nil && right == nil && batteryCase == nil && single == nil
    }
}

@MainActor
protocol DeviceBatteryReader {
    func levels(of device: DeviceIdentity) -> DeviceBatteryLevels?
}

/// No public battery property is known yet: every read is nil.
struct NoDeviceBatteryReader: DeviceBatteryReader {
    func levels(of _: DeviceIdentity) -> DeviceBatteryLevels? {
        nil
    }
}
