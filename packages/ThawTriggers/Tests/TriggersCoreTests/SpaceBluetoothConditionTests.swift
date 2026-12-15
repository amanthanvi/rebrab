//
//  SpaceBluetoothConditionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleTestSupport
@testable import TriggersCore

@Suite("The active Space and Bluetooth conditions")
struct SpaceBluetoothConditionTests {
    private func environment() -> TriggerEnvironment {
        TriggerEnvironment(now: Date(timeIntervalSince1970: 1_800_000_000))
    }

    private func reading(current: Int?, desktops: [Int] = [1, 2, 3], display: String = "DISPLAY-A") -> SpacesReading {
        SpacesReading(displays: [.init(id: display, name: "Studio Display", desktops: desktops, currentDesktop: current)])
    }

    // MARK: Spaces

    @Test("A desktop is active when its display shows it: unknown before Rebrab reports, then yes or no either way round")
    func space() {
        var env = environment()
        let isThree = Condition.activeSpace(.init(displayID: "DISPLAY-A", displayName: "Studio Display", desktop: 3))
        let isNotThree = Condition.activeSpace(.init(displayID: "DISPLAY-A", displayName: "Studio Display", desktop: 3, isActive: false))
        #expect(isThree.evaluate(in: env) == .unknown, "No report yet")
        env.spaces = reading(current: 3)
        #expect(isThree.evaluate(in: env) == .yes)
        #expect(isNotThree.evaluate(in: env) == .no)
        env.spaces = reading(current: 1)
        #expect(isThree.evaluate(in: env) == .no)
        #expect(isNotThree.evaluate(in: env) == .yes)
        env.spaces = nil
        #expect(isNotThree.evaluate(in: env) == .unknown, "A report that goes missing reads unknown, never no")
        #expect(isThree.sources == [.space])
        #expect(isThree.requiredPermissions.isEmpty, "Spaces need no permission of the module")
    }

    @Test("A full screen Space matches no desktop, and an empty report says nothing")
    func spaceFullScreenAndEmpty() {
        var env = environment()
        let isOne = Condition.activeSpace(.init(displayID: "DISPLAY-A", desktop: 1))
        env.spaces = reading(current: nil)
        #expect(isOne.evaluate(in: env) == .no)
        env.spaces = SpacesReading(displays: [])
        #expect(isOne.evaluate(in: env) == .unknown)
    }

    @Test("A display that isn't in the report isn't showing the desktop")
    func spaceDisplayMissing() {
        var env = environment()
        env.spaces = reading(current: 3, display: "OTHER")
        #expect(Condition.activeSpace(.init(displayID: "DISPLAY-A", desktop: 3)).evaluate(in: env) == .no)
        #expect(Condition.activeSpace(.init(displayID: "DISPLAY-A", desktop: 3, isActive: false)).evaluate(in: env) == .yes)
    }

    @Test("A saved desktop holds a display and a number, never a Space ID")
    func spaceStoresNoID() throws {
        let saved = Condition.activeSpace(.init(displayID: "DISPLAY-A", displayName: "Studio Display", desktop: 2))
        let json = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
        #expect(json.contains("\"displayID\"") && json.contains("\"desktop\""))
        #expect(!json.lowercased().contains("spaceid"))
        var env = environment()
        env.spaces = reading(current: 2)
        #expect(try JSONDecoder().decode(Condition.self, from: Data(json.utf8)).evaluate(in: env) == .yes)
    }

    @Test("The editor's choices are every desktop of every display, and a choice is valid only once made")
    func spaceChoices() {
        let spaces = SpacesReading(displays: [
            .init(id: "A", name: "Built-in", desktops: [1, 2], currentDesktop: 1),
            .init(id: "B", name: "Studio Display", desktops: [1], currentDesktop: 1),
        ])
        #expect(spaces.choices.map { "\($0.displayID)\($0.desktop)" } == ["A1", "A2", "B1"])
        #expect(!Condition.activeSpace(.init()).isValid)
        #expect(Condition.activeSpace(.init(displayID: "A", desktop: 2)).isValid)
        #expect(!Condition.activeSpace(.init(displayID: "A", desktop: 0)).isValid)
        #expect(Condition.activeSpace(.init(displayID: "A", displayName: "Built-in", desktop: 2)).summary() == "Desktop 2 on Built-in is showing")
        #expect(Condition.activeSpace(.init(displayID: "A", desktop: 2, isActive: false)).summary() == "Desktop 2 is not showing")
        #expect(SpaceCondition(displayID: "A", displayName: "Built-in", desktop: 2).title(showingDisplay: false) == "Desktop 2")
    }

    // MARK: Bluetooth

    private let address = "aabbccddeeff"
    private let hasher = BluetoothAddressHasher { Data(repeating: 7, count: 32) }
    /// What a trigger keeps for the address.
    private var hash: String { hasher.hash(address) ?? "" }
    private var otherHash: String { hasher.hash("112233445566") ?? "" }
    private var keyID: String { hasher.keyID ?? "" }
    private func reading(_ hashes: Set<String>) -> BluetoothReading {
        BluetoothReading(keyID: keyID, hashes: hashes)
    }

    private func granted() -> TriggerEnvironment {
        var env = environment()
        env.permissions[.bluetooth] = .granted
        return env
    }

    @Test("A device is connected: unknown without access or before the devices are read, then yes or no")
    func bluetooth() {
        let isConnected = Condition.bluetooth(.init(addressHash: hash, keyID: keyID, name: "Keyboard"))
        let isNotConnected = Condition.bluetooth(.init(addressHash: hash, keyID: keyID, name: "Keyboard", isConnected: false))
        var env = environment()
        #expect(isConnected.evaluate(in: env) == .unknown, "Not asked yet")
        env.connectedBluetooth = reading([hash])
        #expect(isConnected.evaluate(in: env) == .unknown, "A reading without access isn't trusted")
        env.permissions[.bluetooth] = .denied
        #expect(isConnected.evaluate(in: env) == .unknown)
        env = granted()
        #expect(isConnected.evaluate(in: env) == .unknown, "Allowed, but nothing read yet")
        env.connectedBluetooth = reading([hash, otherHash])
        #expect(isConnected.evaluate(in: env) == .yes)
        #expect(isNotConnected.evaluate(in: env) == .no)
        env.connectedBluetooth = reading([otherHash])
        #expect(isConnected.evaluate(in: env) == .no)
        #expect(isNotConnected.evaluate(in: env) == .yes)
        env.connectedBluetooth = reading([])
        #expect(isConnected.evaluate(in: env) == .no)
        #expect(isConnected.sources == [.bluetooth])
        #expect(isConnected.requiredPermissions == [.bluetooth])
    }

    @Test("An address is matched in its usual spellings and kept as twelve lowercase digits")
    func bluetoothAddress() {
        #expect(BluetoothCondition.normalized(address: "AA-BB-CC-DD-EE-FF") == address)
        #expect(BluetoothCondition.normalized(address: "aa:bb:cc:dd:ee:ff") == address)
        #expect(BluetoothCondition.normalized(address: address) == address)
        #expect(BluetoothCondition.normalized(address: "AA-BB-CC-DD-EE") == nil)
        #expect(BluetoothCondition.normalized(address: "AA-BB-CC-DD-EE-GG") == nil)
        #expect(BluetoothCondition.normalized(address: "AA/BB/CC/DD/EE/FF") == nil)
        #expect(BluetoothCondition.normalized(address: "") == nil)
    }

    @Test("A Bluetooth condition needs a device with a hash and a name")
    func bluetoothValidity() {
        #expect(!Condition.bluetooth(.init()).isValid)
        #expect(!Condition.bluetooth(.init(addressHash: hash, keyID: keyID, name: "")).isValid)
        #expect(!Condition.bluetooth(.init(addressHash: hash, keyID: "", name: "Keyboard")).isValid, "A hash without its key's ID can't be trusted")
        #expect(!Condition.bluetooth(.init(addressHash: "AA-BB", keyID: keyID, name: "Keyboard")).isValid, "Only a hash is stored")
        #expect(Condition.bluetooth(.init(addressHash: hash, keyID: keyID, name: "Keyboard")).isValid)
    }

    @Test("Everything the user sees names the device, never its address")
    func bluetoothNeverShowsTheAddress() {
        let condition = Condition.bluetooth(.init(addressHash: hash, keyID: keyID, name: "Studio Keyboard"))
        let trigger = Trigger(condition: condition, actions: [.showHiddenSection])
        #expect(condition.summary() == "Studio Keyboard is connected")
        #expect(trigger.title() == "Studio Keyboard is connected")
        #expect(!trigger.title().contains(address) && !trigger.title().contains(hash))
        #expect(Condition.bluetooth(.init(addressHash: hash, keyID: keyID, name: "Studio Keyboard", isConnected: false)).summary() == "Studio Keyboard is not connected")
        #expect(trigger.activityTitle == "A trigger", "Recent Activity shows the trigger's name or A trigger, never its condition")
        var named = trigger
        named.name = "Desk"
        #expect(named.activityTitle == "Desk")
        let run = trigger.testRun(in: granted())
        #expect(run.outcome == "Rebrab can't tell yet, so the trigger would do nothing until it can.")
    }

    @Test("A test run without access says the permission is missing")
    func bluetoothTestRunWithoutAccess() {
        let trigger = Trigger(condition: .bluetooth(.init(addressHash: hash, keyID: keyID, name: "Keyboard")), actions: [.showHiddenSection])
        let run = trigger.testRun(in: environment())
        #expect(run.parts.map(\.truth) == [.unknown])
        #expect(run.missingPermissions == [.bluetooth])
        var env = granted()
        env.connectedBluetooth = reading([hash])
        let allowed = trigger.testRun(in: env)
        #expect(allowed.missingPermissions.isEmpty)
        #expect(allowed.overall == .yes)
    }

    @Test("The two new kinds round trip through storage and the editor's kinds")
    func storage() throws {
        let conditions: [Condition] = [
            .activeSpace(.init(displayID: "A", displayName: "Built-in", desktop: 4, isActive: false)),
            .bluetooth(.init(addressHash: hash, keyID: keyID, name: "Keyboard", isConnected: false)),
        ]
        for condition in conditions {
            let decoded = try JSONDecoder().decode(Condition.self, from: JSONEncoder().encode(condition))
            #expect(decoded == condition)
            #expect(ConditionKind(condition)?.condition != nil)
        }
        #expect(ConditionKind(.activeSpace(.init())) == .activeSpace)
        #expect(ConditionKind(.bluetooth(.init())) == .bluetooth)
        #expect(TriggerPermission.bluetooth.title == "Bluetooth")
        #expect(!TriggerPermission.bluetooth.reason.isEmpty)
    }
}

@MainActor
@Suite("Triggers manager: Space and Bluetooth sources and permission")
struct SpaceBluetoothManagerTests {
    private func withManager(_ body: (TriggersManager, FakeSources, RecordedOutputs, ManualClock) throws -> Void) throws {
        let suite = ScratchSuites.name("SpaceBluetoothManagerTests")
        let store = try #require(UserDefaults(suiteName: suite))
        defer { ScratchSuites.remove(suite) }
        let manager = TriggersManager(store: store, now: { Date(timeIntervalSince1970: 1_800_000_000) })
        let sources = FakeSources()
        let outputs = RecordedOutputs()
        let clock = ManualClock()
        defer { manager.stop() }
        manager.start(sources: sources, outputs: outputs.outputs, clock: clock.triggerClock)
        try body(manager, sources, outputs, clock)
    }

    private static let keyID = "0123456789abcdef"
    private static let deviceHash = "abababababababababababababababababababababababababababababababab"

    private let keyboard = Trigger(
        name: "Desk", condition: .bluetooth(.init(addressHash: Self.deviceHash, keyID: Self.keyID, name: "Keyboard")), actions: [.showHiddenSection]
    )

    @Test("Bluetooth is asked for when a trigger that uses it is saved, and not before")
    func askedOnSave() throws {
        try withManager { manager, sources, _, _ in
            manager.previewSources(for: keyboard.condition)
            _ = manager.liveRun(keyboard)
            _ = manager.testRun(keyboard)
            #expect(sources.requested.isEmpty, "Right Now and Test Run never ask")
            #expect(sources.configured.last?.kinds == [.bluetooth], "The source starts for the preview and reads nothing until allowed")
            manager.save(keyboard)
            #expect(sources.requested == [.bluetooth])
            manager.save(keyboard)
            #expect(sources.requested == [.bluetooth, .bluetooth], "Still undecided, so saving again asks again")
            sources.change { $0.permissions[.bluetooth] = .granted }
            manager.save(keyboard)
            #expect(sources.requested.count == 2, "Once decided it is never asked for again")
        }
    }

    @Test("A switched-off trigger asks for nothing when saved")
    func disabledAsksForNothing() throws {
        try withManager { manager, sources, _, _ in
            var off = keyboard
            off.isEnabled = false
            manager.save(off)
            #expect(sources.requested.isEmpty)
        }
    }

    @Test("A Bluetooth trigger waits for access, then acts when the device connects and lets go when it leaves")
    func acts() throws {
        try withManager { manager, sources, outputs, clock in
            manager.save(keyboard)
            #expect(manager.statuses[keyboard.id] == .needsPermission(.bluetooth, .notDetermined))
            sources.change { $0.connectedBluetooth = BluetoothReading(keyID: Self.keyID, hashes: [Self.deviceHash]) }
            clock.advance(by: 5)
            #expect(outputs.events.isEmpty, "A reading without access acts on nothing")
            sources.change { $0.permissions[.bluetooth] = .granted }
            clock.advance(by: 5)
            #expect(outputs.events == ["+section"])
            sources.change { $0.connectedBluetooth = BluetoothReading(keyID: Self.keyID, hashes: []) }
            clock.advance(by: 5)
            #expect(outputs.events == ["+section", "-section"])
            #expect(manager.events.map(\.kind) == [.stopped, .started])
            #expect(manager.events.allSatisfy { $0.triggerID == keyboard.id })
        }
    }

    @Test("With every trigger switched off nothing is asked on save; switching them on asks, once for each permission")
    func askedWhenSwitchedOn() throws {
        try withManager { manager, sources, _, _ in
            manager.setTriggersOn(false)
            manager.save(keyboard)
            var second = keyboard
            second.id = UUID()
            second.condition = .all([keyboard.condition, .focus(.init())])
            manager.save(second)
            var disabled = keyboard
            disabled.id = UUID()
            disabled.isEnabled = false
            disabled.condition = .place(.init(latitude: 1, longitude: 1))
            manager.save(disabled)
            #expect(sources.requested.isEmpty, "A prompt now would come with nothing watching")
            manager.setTriggersOn(true)
            #expect(sources.requested == [.bluetooth, .focus], "Each needed permission once, none for a switched-off trigger")
            sources.change { $0.permissions[.bluetooth] = .granted }
            manager.setTriggersOn(false)
            manager.setTriggersOn(true)
            #expect(sources.requested == [.bluetooth, .focus, .focus], "What is decided isn't asked again")
        }
    }

    @Test("A Space trigger starts the Space source and no permission is asked")
    func spaceSource() throws {
        try withManager { manager, sources, _, _ in
            let trigger = Trigger(condition: .activeSpace(.init(displayID: "A", desktop: 2)), actions: [.showHiddenSection])
            manager.save(trigger)
            #expect(sources.configured.last?.kinds == [.space])
            #expect(sources.requested.isEmpty)
            manager.remove(id: trigger.id)
            #expect(sources.configured.last?.kinds == [], "The source stops when no trigger needs it")
        }
    }
}


@MainActor
@Suite("The keyed hash a Bluetooth trigger keeps in place of an address")
struct BluetoothAddressHashTests {
    private let address = "aabbccddeeff"
    private let key = Data(repeating: 7, count: 32)

    @Test("The hash is 64 hex digits, the same for every spelling of an address, and shows nothing of it")
    func hash() throws {
        let hasher = BluetoothAddressHasher { key }
        let hash = try #require(hasher.hash(address))
        #expect(BluetoothCondition.isHex(hash, count: 64))
        #expect(!hash.contains(address))
        #expect(hasher.hash("AA-BB-CC-DD-EE-FF") == hash)
        #expect(hasher.hash("aa:bb:cc:dd:ee:ff") == hash)
        #expect(hasher.hash("112233445566") != hash)
    }

    @Test("Another install's key gives another hash, so a hash can't be matched without the key")
    func keyed() {
        let mine = BluetoothAddressHasher { key }
        let theirs = BluetoothAddressHasher { Data(repeating: 9, count: 32) }
        #expect(mine.hash(address) != theirs.hash(address))
    }

    @Test("Without a key, or for something that isn't an address, there is no hash")
    func nothingToHash() {
        #expect(BluetoothAddressHasher { nil }.hash(address) == nil)
        #expect(BluetoothAddressHasher { Data([1, 2, 3]) }.hash(address) == nil, "A short key is no key")
        #expect(BluetoothAddressHasher { key }.hash("not an address") == nil)
    }

    @Test("A saved trigger holds the hash, the key's ID and the name, never the address, and loads back the same")
    func savedForm() throws {
        let hasher = BluetoothAddressHasher { key }
        let hash = try #require(hasher.hash(address))
        let keyID = try #require(hasher.keyID)
        let trigger = Trigger(
            name: "Desk",
            condition: .any([.bluetooth(.init(addressHash: hash, keyID: keyID, name: "Keyboard")), .vpn(.init())]),
            actions: [.showHiddenSection]
        )
        let suite = ScratchSuites.name("BluetoothAddressHashTests")
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { ScratchSuites.remove(suite) }
        let store = TriggerStore(store: defaults)
        try store.save([trigger])
        let json = String(decoding: defaults.data(forKey: TriggerStore.storageKey) ?? Data(), as: UTF8.self)
        #expect(json.contains(hash) && json.contains(keyID))
        #expect(!json.contains(address))
        guard case let .triggers(first) = store.load() else {
            Issue.record("The saved trigger is readable")
            return
        }
        #expect(first == [trigger])
        // Saving what was loaded and loading it again changes nothing, so the store never becomes unreadable.
        try store.save(first)
        #expect(store.load() == .triggers([trigger]))
        #expect(TriggersManager(store: defaults).triggers == [trigger])
    }

    @Test("A key ID names the key without being it, and differs between keys")
    func keyIDs() throws {
        let mine = try #require(BluetoothAddressHasher { key }.keyID)
        let theirs = try #require(BluetoothAddressHasher { Data(repeating: 9, count: 32) }.keyID)
        #expect(BluetoothCondition.isHex(mine, count: 16))
        #expect(mine != theirs)
        #expect(BluetoothAddressHasher { nil }.keyID == nil)
        #expect(BluetoothAddressHasher { key }.keyID == mine, "The same key always gives the same ID")
    }

    @Test("A hash made by a key that was lost and made again reads unknown, not a definite wrong answer")
    func replacedKey() throws {
        let before = BluetoothAddressHasher { key }
        let after = BluetoothAddressHasher { Data(repeating: 9, count: 32) }
        let condition = try Condition.bluetooth(.init(
            addressHash: #require(before.hash(address)), keyID: #require(before.keyID), name: "Keyboard"
        ))
        var env = TriggerEnvironment()
        env.permissions[.bluetooth] = .granted
        // The device is connected, but the readings are now hashed with the new key.
        env.connectedBluetooth = try BluetoothReading(keyID: #require(after.keyID), hashes: [#require(after.hash(address))])
        #expect(condition.evaluate(in: env) == .unknown, "Without the key ID this would read not connected")
        env.connectedBluetooth = try BluetoothReading(keyID: #require(before.keyID), hashes: [#require(before.hash(address))])
        #expect(condition.evaluate(in: env) == .yes)
        #expect(Condition.bluetooth(.init(addressHash: String(repeating: "a", count: 64), keyID: "", name: "Keyboard")).isValid == false)
    }
}
