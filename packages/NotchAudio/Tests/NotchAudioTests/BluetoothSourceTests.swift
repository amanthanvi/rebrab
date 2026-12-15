//
//  BluetoothSourceTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchAudio
import NotchCoreUI
import NotchModuleTestSupport
import Testing

/// One registration handle. A disconnect notice fires once: a fired or unregistered one never fires again.
final class FakeNotice: BluetoothNotice {
    private(set) var unregistered = false
    var fired = false

    func unregister() {
        unregistered = true
    }
}

/// A paired device, with its connection state and its disconnect notices. Used on the main thread only.
final class FakeDevice: BluetoothDeviceHandle {
    let watchKey: String?
    var connected: Bool
    /// Whether describing it gives a device; after a revocation the test makes it nil.
    var describable = true
    private(set) var descriptions = 0
    private(set) var watchCalls = 0
    private(set) var notices: [(notice: FakeNotice, receiver: BluetoothReceiver)] = []

    init(_ address: String, connected: Bool) {
        watchKey = address
        self.connected = connected
    }

    func isConnected() -> Bool {
        connected
    }

    func describeDevice() -> ConnectedDevice? {
        descriptions += 1
        guard describable, let watchKey else { return nil }
        return ConnectedDevice(identity: DeviceIdentity(address: watchKey), name: nil, kind: .generic)
    }

    func watchDisconnect(with receiver: BluetoothReceiver) -> (any BluetoothNotice)? {
        watchCalls += 1
        let notice = FakeNotice()
        notices.append((notice, receiver))
        return notice
    }

    /// The notices still able to fire: registered, not unregistered, not fired.
    var live: [FakeNotice] {
        notices.map(\.notice).filter { !$0.unregistered && !$0.fired }
    }

    /// The device goes down: IOBluetooth fires each live notice once, through its receiver's real path.
    func dropConnection(reconnectBeforeDelivery: Bool = false) {
        connected = false
        for (notice, receiver) in notices where !notice.unregistered && !notice.fired {
            notice.fired = true
            receiver.forward(device: self, notice: notice, connected: false)
        }
        if reconnectBeforeDelivery { connected = true }
    }
}

/// The paired devices and the connect notice, counting every touch. Used on the main thread only.
final class FakeSystem: BluetoothSystem {
    var devices: [FakeDevice] = []
    private(set) var enumerations = 0
    private(set) var connectRegistrations = 0
    private(set) var connectNotices: [(notice: FakeNotice, receiver: BluetoothReceiver)] = []
    /// Runs inside an enumeration, before it returns: the nth (from 1) gets its index.
    var duringEnumeration: (Int) -> Void = { _ in /* Nothing. */ }
    /// Runs as the connect notice registers.
    var duringConnectRegistration: () -> Void = { /* Nothing. */ }

    func paired() -> [any BluetoothDeviceHandle] {
        enumerations += 1
        duringEnumeration(enumerations)
        return devices
    }

    func watchConnects(with receiver: BluetoothReceiver) -> (any BluetoothNotice)? {
        connectRegistrations += 1
        duringConnectRegistration()
        let notice = FakeNotice()
        connectNotices.append((notice, receiver))
        return notice
    }

    /// A connect callback through the current connect notice's receiver.
    func connect(_ device: FakeDevice) {
        guard let current = connectNotices.last, !current.notice.unregistered else { return }
        current.receiver.forward(device: device, notice: current.notice, connected: true)
    }
}

/// Runs every block already on the main queue, the receiver's hops among them.
@MainActor
func drainMainQueue() async {
    await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
    }
}

/// The IOBluetooth adapter's own lines, through the receiver's real path: `forward`, the main-queue
/// hop, `received`, `deliver` and the watch rules (S10, #123 round 3 items 1, 2 and 4).
@MainActor
@Suite("Bluetooth source", .serialized)
struct BluetoothSourceTests {
    private struct Event: Equatable {
        var address: String
        var connected: Bool
    }

    private final class Recorder {
        var events: [Event] = []
        var lost = 0
        var allowed = true
    }

    private func start(_ source: IOBluetoothDeviceSource, _ recorder: Recorder) -> [ConnectedDevice] {
        source.start(
            generation: 1,
            mayTouch: { recorder.allowed },
            lost: { recorder.lost += 1 },
            onChange: { device, connected, _ in recorder.events.append(Event(address: device.identity.address, connected: connected)) }
        )
    }

    @Test("An old notice's disconnect, after a connect replaced the watch, does nothing and leaves the new watch live")
    func oldNoticeAfterReplacement() async throws {
        let system = FakeSystem(), recorder = Recorder()
        let device = FakeDevice("aa", connected: true)
        system.devices = [device]
        let source = IOBluetoothDeviceSource(system: system)
        defer { source.stop() }
        _ = start(source, recorder)
        let old = try #require(device.notices.last?.notice)
        let oldReceiver = try #require(device.notices.last?.receiver)
        // A connect (a replay, or a reconnect whose disconnect was missed) replaces the watch.
        system.connect(device)
        await drainMainQueue()
        #expect(recorder.events == [Event(address: "aa", connected: true)])
        #expect(old.unregistered, "The replaced watch is unregistered")
        let new = try #require(device.notices.last?.notice)
        #expect(new !== old)
        // The old notice's disconnect, already on its way, arrives once the device is down.
        device.connected = false
        old.fired = true
        oldReceiver.forward(device: device, notice: old, connected: false)
        await drainMainQueue()
        #expect(recorder.events.count == 1, "Not through the device's current watch")
        #expect(!new.unregistered, "The current watch stays")
        #expect(device.watchCalls == 2)
        device.connected = true
        device.dropConnection()
        await drainMainQueue()
        #expect(recorder.events.last == Event(address: "aa", connected: false), "The current watch still sees the disconnect")
        #expect(recorder.events.count == 2)
    }

    @Test("A disconnect through the current notice uses it up: back already, a fresh watch sees the next disconnect though the reconnect callback was missed")
    func usedUpNoticeThenMissedReconnect() async throws {
        let system = FakeSystem(), recorder = Recorder()
        let device = FakeDevice("aa", connected: true)
        system.devices = [device]
        let source = IOBluetoothDeviceSource(system: system)
        defer { source.stop() }
        _ = start(source, recorder)
        let first = try #require(device.notices.last?.notice)
        // Down and back before the callback is delivered; no connect callback comes.
        device.dropConnection(reconnectBeforeDelivery: true)
        await drainMainQueue()
        #expect(recorder.events.isEmpty, "Connected again: nothing shown")
        #expect(first.unregistered, "The used-up notice is unregistered")
        #expect(device.live.count == 1, "A fresh watch replaces it")
        device.dropConnection()
        await drainMainQueue()
        #expect(recorder.events == [Event(address: "aa", connected: false)], "The next disconnect is still seen")
        #expect(device.live.isEmpty, "A used-up watch isn't kept")
        #expect(device.notices.allSatisfy { $0.notice.unregistered }, "Each used-up notice is unregistered")
    }

    @Test("A queued connect for a device that's down by the time it's delivered shows nothing and watches nothing")
    func queuedConnectForADownDevice() async {
        let system = FakeSystem(), recorder = Recorder()
        let device = FakeDevice("aa", connected: true)
        system.devices = [device]
        let source = IOBluetoothDeviceSource(system: system)
        defer { source.stop() }
        device.connected = false
        _ = start(source, recorder)
        // Queued before sleep, delivered after wake: the device is down now.
        system.connect(device)
        await drainMainQueue()
        #expect(recorder.events.isEmpty)
        #expect(device.watchCalls == 0)
    }

    @Test("Start registers the connect notice before its snapshot: a device that connects as it registers is in the snapshot and watched")
    func startOrdering() {
        let system = FakeSystem(), recorder = Recorder()
        let device = FakeDevice("aa", connected: false)
        system.devices = [device]
        // Connected after the controller's snapshot, as the notice registers, with no callback of its own.
        system.duringConnectRegistration = { device.connected = true }
        let source = IOBluetoothDeviceSource(system: system)
        defer { source.stop() }
        let second = start(source, recorder)
        #expect(second.map(\.identity.address) == ["aa"])
        #expect(device.live.count == 1)
        #expect(system.enumerations == 1)
        #expect(system.connectRegistrations == 1)
    }

    @Test("A stop unregisters every notice, and a callback of the stopped registration does nothing")
    func stopUnregisters() async throws {
        let system = FakeSystem(), recorder = Recorder()
        let device = FakeDevice("aa", connected: true)
        system.devices = [device]
        let source = IOBluetoothDeviceSource(system: system)
        _ = start(source, recorder)
        let notice = try #require(device.notices.last)
        source.stop()
        #expect(notice.notice.unregistered)
        #expect(system.connectNotices.allSatisfy { $0.notice.unregistered })
        notice.receiver.forward(device: device, notice: notice.notice, connected: false)
        await drainMainQueue()
        #expect(recorder.events.isEmpty)
        #expect(device.descriptions == 1, "Only start's snapshot looked at it")
    }
}
