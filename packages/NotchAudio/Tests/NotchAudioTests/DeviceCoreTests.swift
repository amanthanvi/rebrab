//
//  DeviceCoreTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchAudio
import Testing

/// The device parts' pure rules (S10 plan §9).
@Suite("Devices and batteries")
struct DeviceCoreTests {
    private let airPods = DeviceIdentity(address: "aa-bb")
    private let mouse = DeviceIdentity(address: "cc-dd")

    // MARK: Classification

    @Test("Only a Device ID record from the Bluetooth SIG, Apple's vendor ID and a known product classifies a device")
    func classification() {
        let record = DeviceIDRecord(vendorIDSource: 1, vendorID: 0x004C, productID: 0x2014)
        #expect(DeviceClassifier.kind(of: [record]) == .airPods(product: 0x2014))
        #expect(DeviceClassifier.kind(of: [DeviceIDRecord(vendorIDSource: 1, vendorID: 0x004C, productID: 0x200B)]) == .beats(product: 0x200B))
        #expect(DeviceClassifier.kind(of: [record, record]) == .airPods(product: 0x2014), "The same record twice agrees")
        #expect(DeviceClassifier.kind(of: [record]) != DeviceClassifier.kind(of: [DeviceIDRecord(vendorIDSource: 1, vendorID: 0x004C, productID: 0x2013)]), "Products stay distinct")
        #expect(DeviceClassifier.kind(of: [DeviceIDRecord(vendorIDSource: 2, vendorID: 0x004C, productID: 0x2014)]) == .generic, "A USB-IF vendor source")
        #expect(DeviceClassifier.kind(of: [DeviceIDRecord(vendorIDSource: 1, vendorID: 0x0075, productID: 0x2014)]) == .generic)
        #expect(DeviceClassifier.kind(of: [DeviceIDRecord(vendorIDSource: 1, vendorID: 0x004C, productID: 0x0301)]) == .generic, "An Apple keyboard")
        #expect(DeviceClassifier.kind(of: [DeviceIDRecord(vendorIDSource: 1, vendorID: 0x004C, productID: nil)]) == .generic)
    }

    @Test("No record, a name alone, or records that disagree stay generic")
    func ambiguous() {
        #expect(DeviceClassifier.kind(of: []) == .generic, "A device named AirPods with no record")
        let records = [DeviceIDRecord(vendorIDSource: 1, vendorID: 0x004C, productID: 0x2014), DeviceIDRecord(vendorIDSource: 1, vendorID: 0x004C, productID: 0x200B)]
        #expect(DeviceClassifier.kind(of: records) == .generic)
        // A known Apple record followed by a conflicting one, as a device that caches two.
        let conflicting = [DeviceIDRecord(vendorIDSource: 1, vendorID: 0x004C, productID: 0x2014), DeviceIDRecord(vendorIDSource: 2, vendorID: 0x05AC, productID: 0x2014)]
        #expect(DeviceClassifier.kind(of: conflicting) == .generic)
    }

    // MARK: Connections

    @Test("A stale registration's callback, or one with Bluetooth no longer allowed, is rejected before the device is read or any watch is touched")
    @MainActor
    func staleRegistration() {
        var described = 0, watched = 0, delivered = 0, lost = 0
        let deliver = { (registration: Int, current: Int, allowed: Bool) in
            IOBluetoothDeviceSource.deliver(
                registration: registration,
                current: current,
                mayTouch: { allowed },
                lost: { lost += 1 },
                describe: {
                    described += 1
                    return ConnectedDevice(identity: DeviceIdentity(address: "aa-bb"), name: nil, kind: .generic)
                },
                watch: {
                    watched += 1
                    return true
                },
                deliver: { _ in delivered += 1 }
            )
        }
        // Connect, stop, start again: the old registration's block runs late.
        deliver(1, 1, true)
        deliver(1, 3, true)
        #expect(described == 1 && watched == 1 && delivered == 1, "Only the current registration's")
        deliver(3, 3, false)
        #expect(described == 1 && watched == 1, "Not allowed: nothing looked at or watched")
        #expect(lost == 1, "The controller stops")
    }

    // MARK: Watches

    @Test("A disconnect counts only from the device's current watch, named by its notice, and only if it really isn't connected")
    func watchTokens() {
        var watches = DeviceWatches()
        let old = NSObject(), new = NSObject()
        withExtendedLifetime((old, new)) {
            watches.install("aa", token: ObjectIdentifier(old))
            // A disconnect is queued; the device reconnects, which installs a new watch; then the old disconnect arrives.
            watches.install("aa", token: ObjectIdentifier(new))
            let stale = watches.disconnect("aa", token: ObjectIdentifier(old), stillConnected: false)
            #expect(!stale)
            #expect(watches.tokens["aa"] == ObjectIdentifier(new), "The new watch stays")
            let stillConnected = watches.disconnect("aa", token: ObjectIdentifier(new), stillConnected: true)
            #expect(!stillConnected, "Reconciled with the device's own state")
            let real = watches.disconnect("aa", token: ObjectIdentifier(new), stillConnected: false)
            #expect(real)
            #expect(watches.tokens["aa"] == nil, "A used-up watch isn't kept")
            let again = watches.disconnect("aa", token: ObjectIdentifier(new), stillConnected: false)
            #expect(!again, "Its notice can't count twice")
        }
    }

    @Test("A wake re-registers every connected device's watch rather than trusting the record")
    func resyncPlan() {
        var watches = DeviceWatches()
        let first = NSObject(), second = NSObject()
        withExtendedLifetime((first, second)) {
            watches.install("aa", token: ObjectIdentifier(first))
            watches.install("bb", token: ObjectIdentifier(second))
            let plan = watches.resyncPlan(connected: ["aa", "cc"])
            #expect(plan == DeviceWatches.Plan(unregister: ["aa", "bb"], register: ["aa", "cc"]))
            watches.remove("bb")
            #expect(watches.resyncPlan(connected: []) == DeviceWatches.Plan(unregister: ["aa"], register: []))
            watches.removeAll()
            #expect(watches.resyncPlan(connected: ["aa"]) == DeviceWatches.Plan(unregister: [], register: ["aa"]))
        }
    }

    // MARK: Extraction

    @Test("Only records whose class list names PnP Information count, read by attribute ID")
    func extraction() {
        let pnp: [Int: Any] = [0x0001: [0x1200], 0x0201: 0x004C, 0x0202: 0x2014, 0x0205: 1]
        #expect(DeviceIDExtraction.records(from: [pnp]) == [DeviceIDRecord(vendorIDSource: 1, vendorID: 0x004C, productID: 0x2014)])
        let swapped: [Int: Any] = [0x0001: [0x1200], 0x0201: 0x2014, 0x0202: 0x004C, 0x0205: 1]
        #expect(DeviceClassifier.kind(of: DeviceIDExtraction.records(from: [swapped])) == .generic, "Vendor and product read from their own IDs")
        let conflicting: [Int: Any] = [0x0001: [0x1200], 0x0201: 0x004C, 0x0202: 0x200B, 0x0205: 1]
        #expect(DeviceClassifier.kind(of: DeviceIDExtraction.records(from: [pnp, conflicting])) == .generic)
        // An audio sink record whose profile list (0x0009) mentions 0x1200 isn't a PnP record.
        let notPnP: [Int: Any] = [0x0001: [0x110B], 0x0009: [0x1200], 0x0201: 0x0001]
        #expect(DeviceIDExtraction.records(from: [notPnP, pnp]).count == 1)
    }

    @Test("Devices connected at start are seeded silently; their first callback is suppressed by identity, not by time")
    func startSuppression() {
        var connections = DeviceConnections()
        let generation = connections.start(connectedNow: [airPods])
        let r1 = connections.didConnect(airPods, generation: generation)
        #expect(r1 == nil, "Registration's callback")
        let r2 = connections.didConnect(mouse, generation: generation)
        #expect(r2 == .connected(mouse), "A real connection during registration")
        let r3 = connections.didConnect(mouse, generation: generation)
        #expect(r3 == nil, "A duplicate")
    }

    @Test("A seeded device that disconnects and reconnects banners; a callback after stop or from an older generation does nothing")
    func lifecycle() {
        var connections = DeviceConnections()
        let first = connections.start(connectedNow: [airPods])
        let r4 = connections.didDisconnect(airPods, generation: first)
        #expect(r4 == .disconnected(airPods))
        let r5 = connections.didConnect(airPods, generation: first)
        #expect(r5 == .connected(airPods))
        connections.stop()
        let r6 = connections.didConnect(mouse, generation: first)
        #expect(r6 == nil, "A late callback after stop or revocation")
        let second = connections.start(connectedNow: [])
        let r7 = connections.didConnect(mouse, generation: first)
        #expect(r7 == nil, "An older generation")
        let r8 = connections.didConnect(mouse, generation: second)
        #expect(r8 == .connected(mouse))
        let r9 = connections.didDisconnect(airPods, generation: second)
        #expect(r9 == nil, "Never known connected")
    }

    @Test("At wake the set is retaken silently: a device that connected during sleep gets no banner")
    func wake() {
        var connections = DeviceConnections()
        let generation = connections.start(connectedNow: [])
        connections.retake(connectedNow: [mouse])
        let r10 = connections.didConnect(mouse, generation: generation)
        #expect(r10 == nil)
        let r11 = connections.didDisconnect(mouse, generation: generation)
        #expect(r11 == .disconnected(mouse))
    }

    @Test("The watcher's snapshot confirms the seed: only devices in both stay seeded, and one only it shows is a connect, or seeded at wake")
    func confirm() {
        var connections = DeviceConnections()
        let generation = connections.start(connectedNow: [airPods])
        let arrived = connections.confirm(connectedNow: [mouse], silently: false)
        #expect(arrived == [mouse])
        let r1 = connections.didConnect(airPods, generation: generation)
        #expect(r1 == .connected(airPods), "Gone between the snapshots: its connect banners")
        var waking = DeviceConnections()
        let woken = waking.start(connectedNow: [airPods])
        let none = waking.confirm(connectedNow: [airPods, mouse], silently: true)
        #expect(none.isEmpty)
        let r2 = waking.didConnect(mouse, generation: woken)
        #expect(r2 == nil, "Seeded at wake, its replayed callback suppressed")
        let r3 = waking.didDisconnect(mouse, generation: woken)
        #expect(r3 == .disconnected(mouse))
    }

    // MARK: Low battery

    @Test("It fires below the threshold, on a first reading below too, and once; a recovery under 5 points doesn't re-arm")
    func hysteresis() {
        var alarm = BatteryAlarm()
        let r12 = alarm.reading(8, threshold: 10)
        #expect(r12, "A first valid reading below")
        let r13 = alarm.reading(7, threshold: 10)
        #expect(!r13)
        let r14 = alarm.reading(14, threshold: 10)
        #expect(!r14, "Not past the hysteresis")
        let r15 = alarm.reading(9, threshold: 10)
        #expect(!r15)
        let r16 = alarm.reading(15, threshold: 10)
        #expect(!r16, "At the boundary, not above it")
        let r16b = alarm.reading(9, threshold: 10)
        #expect(!r16b, "Not re-armed at the boundary")
        let r16c = alarm.reading(16, threshold: 10)
        #expect(!r16c, "Above the boundary: re-armed")
        let r17 = alarm.reading(9, threshold: 10)
        #expect(r17)
    }

    @Test("A missing reading after a low one doesn't re-arm; a completed charge cycle does")
    func missingAndCharge() {
        var alarm = BatteryAlarm()
        let r18 = alarm.reading(5, threshold: 10)
        #expect(r18)
        let r19 = alarm.reading(nil, threshold: 10)
        #expect(!r19)
        let r20 = alarm.reading(6, threshold: 10)
        #expect(!r20, "Still fired")
        alarm.chargeCycleCompleted()
        let r21 = alarm.reading(6, threshold: 10)
        #expect(r21)
    }

    @Test("A threshold edit while low re-arms at the new value; a reconnect keeps a component's state; components are apart")
    func editAndComponents() {
        var alarms = BatteryAlarms()
        let r22 = alarms.reading(8, of: .left(airPods), threshold: 10)
        #expect(r22)
        let r23 = alarms.reading(8, of: .left(airPods), threshold: 15)
        #expect(r23, "Still below the new threshold: once more")
        let r24 = alarms.reading(8, of: .left(airPods), threshold: 15)
        #expect(!r24)
        let r25 = alarms.reading(8, of: .right(airPods), threshold: 15)
        #expect(r25, "The right bud is its own")
        // A reconnect is the same identity: its state is kept.
        #expect(!alarms.isArmed(.left(airPods)))
        #expect(alarms.isArmed(.batteryCase(airPods)))
    }

    // MARK: The Mac's battery

    private func source(_ fields: [String: Any]) -> [String: Any] {
        var base: [String: Any] = ["Type": "InternalBattery", "Is Present": true, "Current Capacity": 80, "Max Capacity": 100, "Power Source State": "Battery Power", "Is Charging": false]
        for (key, value) in fields { base[key] = value }
        return base
    }

    @Test("The internal battery is found among the sources; a UPS or an absent battery isn't it")
    func findsTheInternalBattery() {
        let ups: [String: Any] = ["Type": "UPS", "Current Capacity": 50, "Max Capacity": 100]
        #expect(MacPowerParser.internalBattery(in: [ups, source([:])])?.level == 80)
        #expect(MacPowerParser.internalBattery(in: [source(["Is Present": false])]) == nil)
        #expect(MacPowerParser.internalBattery(in: [ups]) == nil)
    }

    @Test("Charged only on the affirmative flag: not a capacity that reads 100%, not the undocumented Optimized Charging key")
    func chargedStates() {
        let full = MacPowerParser.parse(source(["Power Source State": "AC Power", "Is Charged": true, "Current Capacity": 100]))
        #expect(full?.charged == .full)
        let roundsToFull = MacPowerParser.parse(source(["Power Source State": "AC Power", "Current Capacity": 100]))
        #expect(roundsToFull?.charged == nil)
        let held = MacPowerParser.parse(source(["Power Source State": "AC Power", "Optimized Battery Charging Engaged": 1]))
        #expect(held?.charged == nil, "Plugged in, not charged to a limit")
        let paused = MacPowerParser.parse(source(["Power Source State": "AC Power"]))
        #expect(paused?.charged == nil)
        #expect(paused?.isPluggedIn == true)
        let charging = MacPowerParser.parse(source(["Power Source State": "AC Power", "Is Charging": true]))
        #expect(charging?.charged == nil)
        #expect(MacPowerParser.parse(source([:]))?.isPluggedIn == false)
    }
}
