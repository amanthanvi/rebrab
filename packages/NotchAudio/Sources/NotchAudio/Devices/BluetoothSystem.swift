//
//  BluetoothSystem.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import IOBluetooth

/// One registration IOBluetooth hands back: the connect notice, or a device's one-shot disconnect
/// notice. Its identity names the watch it belongs to.
protocol BluetoothNotice: AnyObject {
    func unregister()
}

/// A paired device, as the watcher touches it: IOBluetooth's own in the app, a fake in tests.
protocol BluetoothDeviceHandle: AnyObject {
    /// IOBluetooth's address string, which keys the device's watch; in memory only, never logged.
    var watchKey: String? { get }
    func isConnected() -> Bool
    /// What the controller sees: its identity, name and kind, read from its cached service records.
    func describeDevice() -> ConnectedDevice?
    /// Registers the device's one-shot disconnect notice with `receiver`; nil if IOBluetooth refuses.
    func watchDisconnect(with receiver: BluetoothReceiver) -> (any BluetoothNotice)?
}

/// The paired devices and the global connect notice: IOBluetooth in the app, a fake in tests.
protocol BluetoothSystem {
    func paired() -> [any BluetoothDeviceHandle]
    /// Registers `receiver` for every paired device's connects; nil if IOBluetooth refuses.
    func watchConnects(with receiver: BluetoothReceiver) -> (any BluetoothNotice)?
}

extension IOBluetoothUserNotification: BluetoothNotice {}

extension IOBluetoothDevice: BluetoothDeviceHandle {
    var watchKey: String? {
        addressString
    }

    func describeDevice() -> ConnectedDevice? {
        IOBluetoothDeviceSource.describe(self)
    }

    func watchDisconnect(with receiver: BluetoothReceiver) -> (any BluetoothNotice)? {
        register(forDisconnectNotification: receiver, selector: #selector(BluetoothReceiver.deviceDisconnected(_:fromDevice:)))
    }
}

/// Public IOBluetooth, as Triggers uses it (S10 plan §9): `pairedDevices()` and
/// `register(forConnectNotifications:selector:)`.
struct IOBluetoothSystem: BluetoothSystem {
    func paired() -> [any BluetoothDeviceHandle] {
        IOBluetoothDevice.pairedDevices()?.compactMap { $0 as? IOBluetoothDevice } ?? []
    }

    func watchConnects(with receiver: BluetoothReceiver) -> (any BluetoothNotice)? {
        IOBluetoothDevice.register(forConnectNotifications: receiver, selector: #selector(BluetoothReceiver.deviceConnected(_:fromDevice:)))
    }
}

/// The target of one registration's callbacks. IOBluetooth can deliver them off the main thread
/// (Triggers saw it live on 27.2), so each hops to the main queue first, carrying its registration's
/// generation and the notice it came through. Nothing is logged.
final class BluetoothReceiver: NSObject, @unchecked Sendable {
    nonisolated let generation: Int
    private weak var owner: IOBluetoothDeviceSource?

    init(generation: Int, owner: IOBluetoothDeviceSource) {
        self.generation = generation
        self.owner = owner
    }

    @objc nonisolated func deviceConnected(_ notice: IOBluetoothUserNotification, fromDevice device: IOBluetoothDevice) {
        forward(device: device, notice: notice, connected: true)
    }

    @objc nonisolated func deviceDisconnected(_ notice: IOBluetoothUserNotification, fromDevice device: IOBluetoothDevice) {
        forward(device: device, notice: notice, connected: false)
    }

    /// The callbacks' one path, which tests drive with fake devices and notices.
    nonisolated func forward(device: any BluetoothDeviceHandle, notice: any BluetoothNotice, connected: Bool) {
        nonisolated(unsafe) let device = device
        nonisolated(unsafe) let notice = notice
        let generation = generation
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.owner?.received(generation: generation, connected: connected, device: device, notice: notice)
            }
        }
    }
}
