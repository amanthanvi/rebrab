//
//  SpaceBluetoothSourceTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreBluetooth
import Foundation
import SwiftUI
import Testing
import ThawModuleKit
@testable import ThawTriggers
@testable import TriggersCore

/// Waits, a turn of the main run loop at a time, until something a notification queued has happened.
@MainActor
private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0 ..< 200 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

@MainActor
@Suite("The Space report, routed from Rebrab to the Triggers module")
struct ActiveSpaceWatcherTests {
    /// Any running app with a bundle ID stands in for Rebrab, so its launching and quitting count.
    private static let hostApp = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier != nil }
    private static let host = hostApp?.bundleIdentifier ?? "com.example.rebrab.test"
    private let center = NotificationCenter()
    private let workspace = NotificationCenter()

    private final class Sent {
        var urls: [String] = []
    }

    private func make(
        _ sent: Sent,
        running: @escaping (String) -> Set<pid_t> = { _ in [] },
        parentOf: @escaping (pid_t) -> pid_t? = { _ in nil }
    ) -> ActiveSpaceWatcher {
        ActiveSpaceWatcher(center: center, workspaceCenter: workspace, hostBundleIdentifier: Self.host, runningProcesses: running, parentOf: parentOf) {
            sent.urls.append($0.absoluteString)
        }
    }

    private func report(desktops: Int, current: Int?, version: Int = ActiveSpaceReport.currentVersion) -> ActiveSpaceReport {
        ActiveSpaceReport(version: version, displays: [
            .init(id: "DISPLAY-A", name: "Studio Display", desktops: Array(1 ... desktops), currentDesktop: current),
        ])
    }

    private func post(_ report: ActiveSpaceReport, host: String = host) {
        center.post(name: ActiveSpaceReport.reportNotificationName(hostBundleIdentifier: host), object: nil, userInfo: report.userInfo)
    }

    private func hostEvent(_ name: Notification.Name) {
        workspace.post(name: name, object: nil, userInfo: Self.hostApp.map { [NSWorkspace.applicationUserInfoKey: $0] })
    }

    @Test("Starting asks Rebrab for the report once, over the checked route, and stopping tells it to stop")
    func requestAndRelease() {
        let sent = Sent()
        let watcher = make(sent)
        watcher.start { _ in }
        watcher.start { _ in }
        #expect(sent.urls == ["rebrab://watch-spaces"])
        watcher.stop()
        watcher.stop()
        #expect(sent.urls == ["rebrab://watch-spaces", "rebrab://unwatch-spaces"])
    }

    @Test("A report reaches the condition as desktop numbers; a change replaces it")
    func connectAndChange() async {
        let watcher = make(Sent())
        var readings: [SpacesReading?] = []
        watcher.start { readings.append($0) }
        post(report(desktops: 3, current: 1))
        #expect(await eventually { readings.count == 1 })
        post(report(desktops: 3, current: 3))
        #expect(await eventually { readings.count == 2 })
        #expect(readings.compactMap { $0?.displays.first?.currentDesktop } == [1, 3])
        #expect(readings[1]?.displays.first?.desktops == [1, 2, 3])
        #expect(readings[1]?.displays.first?.id == "DISPLAY-A")
        watcher.stop()
    }

    @Test("A report the module can't read, or none at all, leaves the condition unknown")
    func missingIsUnknown() async {
        let watcher = make(Sent())
        var readings: [SpacesReading?] = []
        watcher.start { readings.append($0) }
        let condition = Condition.activeSpace(.init(displayID: "DISPLAY-A", desktop: 1))
        var env = TriggerEnvironment()
        #expect(condition.evaluate(in: env) == .unknown, "Before any report")
        post(report(desktops: 2, current: 1))
        #expect(await eventually { readings.count == 1 })
        env.spaces = readings[0]
        #expect(condition.evaluate(in: env) == .yes)
        // A newer Rebrab's report is not guessed at: the reading goes missing.
        post(report(desktops: 2, current: 1, version: ActiveSpaceReport.currentVersion + 1))
        #expect(await eventually { readings.count == 2 })
        #expect(readings[1] == nil)
        env.spaces = readings[1]
        #expect(condition.evaluate(in: env) == .unknown)
        center.post(name: ActiveSpaceReport.reportNotificationName(hostBundleIdentifier: Self.host), object: nil, userInfo: ["report": "x"])
        #expect(await eventually { readings.count == 3 })
        #expect(readings[2] == nil)
        watcher.stop()
    }

    @Test("A report for another Rebrab, or after stopping, is ignored")
    func scopedToHost() async {
        let watcher = make(Sent())
        var count = 0
        watcher.start { _ in count += 1 }
        post(report(desktops: 1, current: 1), host: "com.example.rebrab.other")
        watcher.stop()
        post(report(desktops: 1, current: 1))
        try? await Task.sleep(for: .milliseconds(60))
        #expect(count == 0)
    }

    @Test("When Rebrab quits the report is dropped, and when it launches again the module asks again")
    func hostRestart() async throws {
        _ = try #require(Self.hostApp, "A session with a running app")
        let sent = Sent()
        let watcher = make(sent)
        var readings: [SpacesReading?] = []
        watcher.start { readings.append($0) }
        post(report(desktops: 2, current: 2))
        #expect(await eventually { readings.count == 1 })
        #expect(readings[0] != nil)
        hostEvent(NSWorkspace.didTerminateApplicationNotification)
        #expect(await eventually { readings.count == 2 })
        #expect(readings[1] == nil, "A crash or forced restart leaves no stale report")
        #expect(sent.urls == ["rebrab://watch-spaces"])
        hostEvent(NSWorkspace.didLaunchApplicationNotification)
        #expect(await eventually { sent.urls.count == 2 })
        #expect(sent.urls == ["rebrab://watch-spaces", "rebrab://watch-spaces"])
        post(report(desktops: 2, current: 1))
        #expect(await eventually { readings.count == 3 })
        #expect(readings[2]?.displays.first?.currentDesktop == 1)
        watcher.stop()
    }

    @Test("A second process of Rebrab, such as its Settings window, quitting while the first runs keeps the report and asks again")
    func settingsProcessQuits() async throws {
        let app = try #require(Self.hostApp, "A session with a running app")
        let terminating = app.processIdentifier
        let survivor = terminating &+ 1
        var running: Set<pid_t> = [terminating, survivor]
        let sent = Sent()
        let watcher = make(sent) { _ in running }
        var readings: [SpacesReading?] = []
        watcher.start { readings.append($0) }
        post(report(desktops: 2, current: 2))
        #expect(await eventually { readings.count == 1 })
        // The terminating process is still listed as it quits; the other one is the real Rebrab.
        hostEvent(NSWorkspace.didTerminateApplicationNotification)
        #expect(await eventually { sent.urls.count == 2 })
        #expect(sent.urls == ["rebrab://watch-spaces", "rebrab://watch-spaces"], "Asks for a fresh report")
        #expect(readings.count == 1, "The report is not dropped, so conditions don't read unknown")
        // Now the real one quits too.
        running = [terminating]
        hostEvent(NSWorkspace.didTerminateApplicationNotification)
        #expect(await eventually { readings.count == 2 })
        #expect(readings[1] == nil)
        watcher.stop()
    }

    @Test("A main Rebrab launching is asked, even beside an older one still running; its Settings child is not")
    func launchesByParentage() async throws {
        let app = try #require(Self.hostApp, "A session with a running app")
        let launching = app.processIdentifier
        let oldMain = launching &+ 1
        let newMain = launching &+ 2
        // The process that launches is always `launching`; what differs is who its parent is and who runs.
        var parent: pid_t? = 1
        var running: Set<pid_t> = [launching, oldMain]
        let sent = Sent()
        let watcher = make(sent, running: { _ in running }, parentOf: { _ in parent })
        watcher.start { _ in }
        #expect(sent.urls == ["rebrab://watch-spaces"])
        // A new main Rebrab launches while an old one is still running: its parent is launchd, not a Rebrab process.
        hostEvent(NSWorkspace.didLaunchApplicationNotification)
        #expect(await eventually { sent.urls.count == 2 })
        // Then its Settings window launches as a child of the new main: nothing is asked.
        running = [launching, newMain]
        parent = newMain
        hostEvent(NSWorkspace.didLaunchApplicationNotification)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(sent.urls.count == 2, "Settings launching quickly after a relaunch doesn't hide the new main, and isn't asked itself")
        watcher.stop()
    }

    @Test("A launch whose parent can't be looked up is taken for a main Rebrab, so the module asks")
    func launchWithoutParentAsks() async throws {
        let app = try #require(Self.hostApp, "A session with a running app")
        let sent = Sent()
        let watcher = make(sent, running: { _ in [app.processIdentifier, app.processIdentifier &+ 1] }, parentOf: { _ in nil })
        watcher.start { _ in }
        hostEvent(NSWorkspace.didLaunchApplicationNotification)
        #expect(await eventually { sent.urls.count == 2 })
        watcher.stop()
    }

    @Test("Waking the Mac asks Rebrab for the report again, so a forged or stale one is replaced by the real one")
    func wakeAsksAgain() async {
        let sent = Sent()
        let watcher = make(sent)
        watcher.start { _ in }
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(await eventually { sent.urls.count == 2 })
        #expect(sent.urls == ["rebrab://watch-spaces", "rebrab://watch-spaces"])
        watcher.stop()
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(sent.urls.count == 3 && sent.urls.last == "rebrab://unwatch-spaces", "Once stopped it asks nothing")
    }

    @Test("Rebrab starting and quitting is heard from the running list, which posts no notice for it (#210)")
    func hostHeardFromTheRunningList() async {
        let sent = Sent()
        typealias Process = RunningApplicationsWatcher.Process
        @MainActor final class Applications {
            var list: Set<Process> = [Process(pid: 900, bundleIdentifier: "com.example.other")]
        }
        let applications = Applications()
        var running: Set<pid_t> = []
        let watcher = ActiveSpaceWatcher(
            center: center, workspaceCenter: workspace, hostBundleIdentifier: Self.host,
            runningProcesses: { _ in running }, parentOf: { _ in 1 }, runningApplications: { applications.list }
        ) { sent.urls.append($0.absoluteString) }
        var readings: [SpacesReading?] = []
        watcher.start { readings.append($0) }
        #expect(sent.urls == ["rebrab://watch-spaces"])
        // Rebrab relaunched: a main process (launchd its parent) appears in the list, with no notice posted.
        applications.list.insert(Process(pid: 901, bundleIdentifier: Self.host))
        running = [901]
        watcher.refreshRunningApplications()
        #expect(sent.urls == ["rebrab://watch-spaces", "rebrab://watch-spaces"], "asked again")
        // It quit: the last Rebrab process is gone, so the reading is dropped.
        applications.list.remove(Process(pid: 901, bundleIdentifier: Self.host))
        running = []
        watcher.refreshRunningApplications()
        #expect(readings.count == 1 && readings.first == .some(nil))
        // Another app changes nothing.
        applications.list.insert(Process(pid: 902, bundleIdentifier: "com.example.other2"))
        watcher.refreshRunningApplications()
        #expect(sent.urls.count == 2 && readings.count == 1)
        watcher.stop()
    }

    @Test("Another app launching or quitting changes nothing")
    func otherAppsAreIgnored() async {
        let sent = Sent()
        let watcher = ActiveSpaceWatcher(center: center, workspaceCenter: workspace, hostBundleIdentifier: "com.example.not.this.app") { sent.urls.append($0.absoluteString) }
        var count = 0
        watcher.start { _ in count += 1 }
        hostEvent(NSWorkspace.didTerminateApplicationNotification)
        hostEvent(NSWorkspace.didLaunchApplicationNotification)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(count == 0)
        #expect(sent.urls == ["rebrab://watch-spaces"])
        watcher.stop()
    }

    @Test("The same desktop matches after a new login, though every Space ID has changed")
    func reloginKeepsTheDesktop() async {
        // The report holds no ID at all, so a new login can only change what the host reads, not what is sent.
        let condition = Condition.activeSpace(.init(displayID: "DISPLAY-A", displayName: "Studio Display", desktop: 2))
        let watcher = make(Sent())
        var readings: [SpacesReading?] = []
        watcher.start { readings.append($0) }
        post(report(desktops: 3, current: 2))
        #expect(await eventually { readings.count == 1 })
        post(report(desktops: 3, current: 2))
        #expect(await eventually { readings.count == 2 })
        for reading in readings {
            var env = TriggerEnvironment()
            env.spaces = reading
            #expect(condition.evaluate(in: env) == .yes)
        }
        #expect(readings[0] == readings[1])
        watcher.stop()
    }
}

@MainActor
final class FakeAuthorizer: BluetoothAuthorizing {
    var state: PermissionState = .notDetermined
    var requests = 0
    var settles = 0
    private var completions: [@MainActor () -> Void] = []

    func request(then done: @escaping @MainActor () -> Void) {
        requests += 1
        completions.append(done)
    }

    /// The person answers the prompt.
    func answer(_ state: PermissionState) {
        self.state = state
        let waiting = completions
        completions = []
        waiting.forEach { $0() }
    }

    /// macOS decides without telling the manager, as when Bluetooth is off.
    func decideSilently(_ state: PermissionState) {
        self.state = state
    }

    func settleIfDecided() {
        settles += 1
        guard !completions.isEmpty, state != .notDetermined else { return }
        answer(state)
    }
}

/// Stands in for IOBluetooth, including its rule that a disconnect is told only for a device with a disconnect notice.
@MainActor
final class FakeBackend: BluetoothBackend {
    var connected: Set<String> = []
    var devices: [BluetoothDeviceChoice] = []
    private(set) var watched: Set<String> = []
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var reads = 0
    private var onEvent: (@MainActor (String, Bool) -> Void)?

    func pairedDevices() -> [BluetoothDeviceChoice] {
        reads += 1
        return devices
    }

    func start(onEvent: @escaping @MainActor (String, Bool) -> Void) {
        startCount += 1
        self.onEvent = onEvent
    }

    func resync() -> Set<String> {
        reads += 1
        watched.formUnion(connected)
        watched.formIntersection(connected)
        return connected
    }

    func stop() {
        stopCount += 1
        watched = []
        onEvent = nil
    }

    /// A device connects: the connect notice always comes, and the disconnect notice is registered.
    func connect(_ address: String) {
        connected.insert(address)
        watched.insert(address)
        onEvent?(address, true)
    }

    /// A device disconnects: it is told only if it has a disconnect notice.
    func disconnect(_ address: String) {
        connected.remove(address)
        guard watched.remove(address) != nil else { return }
        onEvent?(address, false)
    }

    /// A device that connects with no notice at all, as some Low Energy ones do.
    func connectSilently(_ address: String) {
        connected.insert(address)
    }
}

@MainActor
@Suite("The Bluetooth reading and its permission-gated request")
struct BluetoothSourceTests {
    private static let hasher = BluetoothAddressHasher { Data(repeating: 7, count: 32) }
    private let keyboard = "aabbccddeeff"
    private let mouse = "112233445566"
    /// What the source reports for each: a hash, never the address.
    private var keyboardHash: String { Self.hasher.hash(keyboard) ?? "" }
    private var mouseHash: String { Self.hasher.hash(mouse) ?? "" }
    private var keyID: String { Self.hasher.keyID ?? "" }

    private func make() -> (BluetoothSource, FakeAuthorizer, FakeBackend, Box) {
        let authorizer = FakeAuthorizer()
        let backend = FakeBackend()
        return (BluetoothSource(authorizer: authorizer, backend: backend, hasher: Self.hasher), authorizer, backend, Box())
    }

    private final class Box {
        var reports: [(PermissionState, BluetoothReading?)] = []
    }

    private func start(_ source: BluetoothSource, _ box: Box) {
        source.start { permission, connected in box.reports.append((permission, connected)) }
    }

    @Test("Without access nothing is read: the backend is never touched, and the reading is missing")
    func noAccessNoRead() {
        let (source, authorizer, backend, box) = make()
        start(source, box)
        #expect(box.reports.count == 1 && box.reports[0].0 == .notDetermined && box.reports[0].1 == nil)
        #expect(backend.startCount == 0 && backend.reads == 0)
        #expect(authorizer.requests == 0, "Reading the reading never asks")
        #expect(source.pairedDevices().isEmpty)
        #expect(backend.reads == 0, "Not even to list devices")
        authorizer.state = .denied
        source.refresh()
        #expect(backend.startCount == 0 && backend.reads == 0)
        #expect(box.reports.last?.0 == .denied)
    }

    @Test("Access is asked for through requestAccess alone, once, and the answer starts the reading")
    func requestThenRead() {
        let (source, authorizer, backend, box) = make()
        backend.connected = [keyboard]
        start(source, box)
        var answered = 0
        source.requestAccess { answered += 1 }
        #expect(authorizer.requests == 1)
        #expect(backend.startCount == 0, "Nothing is read while the prompt is up")
        authorizer.answer(.granted)
        #expect(answered == 1)
        #expect(backend.startCount == 1)
        #expect(box.reports.last?.0 == .granted && box.reports.last?.1?.hashes == [keyboardHash])
    }

    @Test("A request left waiting because macOS never reported is ended when the permission is read again")
    func pendingRequestSettles() {
        let (source, authorizer, backend, box) = make()
        backend.connected = [keyboard]
        start(source, box)
        var answered = 0
        source.requestAccess { answered += 1 }
        authorizer.decideSilently(.granted)
        #expect(answered == 0 && backend.startCount == 0)
        source.refresh()
        #expect(answered == 1, "The pending request is completed, not left to block later ones")
        #expect(backend.startCount == 1)
        #expect(box.reports.last?.1?.hashes == [keyboardHash])
        source.refresh()
        #expect(answered == 1, "Only once")
    }

    @Test("A decision, either way, is never asked again")
    func decidedIsNotAskedAgain() {
        let (source, authorizer, _, box) = make()
        start(source, box)
        authorizer.state = .denied
        source.requestAccess()
        authorizer.state = .granted
        source.requestAccess()
        authorizer.state = .unavailable
        source.requestAccess()
        #expect(authorizer.requests == 0)
    }

    @Test("A refusal leaves the reading missing, and no devices are listed")
    func refusal() {
        let (source, authorizer, backend, box) = make()
        backend.devices = [.init(address: keyboard, name: "Keyboard")]
        start(source, box)
        source.requestAccess()
        authorizer.answer(.denied)
        #expect(backend.startCount == 0)
        #expect(box.reports.last?.0 == .denied && box.reports.last?.1 == nil)
        #expect(source.pairedDevices().isEmpty)
    }

    @Test("Once allowed, each connection and disconnection moves the reading")
    func connectDisconnect() {
        let (source, authorizer, backend, box) = make()
        authorizer.state = .granted
        backend.connected = [keyboard]
        start(source, box)
        #expect(backend.startCount == 1)
        #expect(box.reports.last?.1?.hashes == [keyboardHash])
        backend.connect(mouse)
        #expect(box.reports.last?.1?.hashes == [keyboardHash, mouseHash])
        backend.disconnect(keyboard)
        #expect(box.reports.last?.1?.hashes == [mouseHash])
    }

    @Test("A device found as the Mac wakes is watched, so it leaves the reading when it disconnects")
    func deviceFoundOnWakeIsWatched() {
        let (source, authorizer, backend, box) = make()
        authorizer.state = .granted
        start(source, box)
        // It connected without a notice while the Mac slept, so it has no disconnect watcher yet.
        backend.connectSilently(mouse)
        #expect(!backend.watched.contains(mouse))
        source.wake()
        #expect(box.reports.last?.1?.hashes == [mouseHash])
        #expect(backend.watched.contains(mouse))
        backend.disconnect(mouse)
        #expect(box.reports.last?.1?.hashes == [], "Its disconnect was heard, so it doesn't stay connected for good")
    }

    @Test("Without a watcher a device's disconnect would never be heard, which is what the wake read prevents")
    func theFakeHearsOnlyWatchedDevices() {
        let (source, authorizer, backend, box) = make()
        authorizer.state = .granted
        start(source, box)
        backend.connectSilently(mouse)
        backend.disconnect(mouse)
        #expect(box.reports.last?.1?.hashes == [], "Nothing was reported, so the reading is still the initial one")
        #expect(box.reports.count == 1)
    }

    @Test("An app coming to the front reads only the permission, and acts only if it changed")
    func activationIsCheap() {
        let (source, authorizer, backend, box) = make()
        authorizer.state = .granted
        backend.connected = [keyboard]
        start(source, box)
        let reads = backend.reads
        let reports = box.reports.count
        for _ in 0 ..< 20 {
            source.refresh()
        }
        #expect(backend.reads == reads, "No device was read")
        #expect(backend.startCount == 1 && backend.stopCount == 0)
        #expect(box.reports.count == reports)
        authorizer.state = .denied
        source.refresh()
        #expect(backend.stopCount == 1)
        #expect(box.reports.last?.0 == .denied && box.reports.last?.1 == nil)
        authorizer.state = .granted
        source.refresh()
        #expect(backend.startCount == 2, "Newly allowed, it starts and reads the devices")
        #expect(box.reports.last?.1?.hashes == [keyboardHash])
    }

    @Test("The devices are read again when the Mac wakes, not otherwise")
    func wakeRereads() {
        let (source, authorizer, backend, box) = make()
        authorizer.state = .granted
        start(source, box)
        backend.connectSilently(keyboard)
        source.refresh()
        #expect(box.reports.last?.1?.hashes == [], "An activation doesn't notice it")
        source.wake()
        #expect(box.reports.last?.1?.hashes == [keyboardHash])
    }

    @Test("Access taken away is noticed at the next connect or disconnect, which stops the reading and clears it")
    func revokeNoticedOnEvent() {
        let (source, authorizer, backend, box) = make()
        authorizer.state = .granted
        start(source, box)
        backend.connect(mouse)
        #expect(box.reports.last?.1?.hashes == [mouseHash])
        authorizer.state = .denied
        backend.connect(keyboard)
        #expect(box.reports.last?.0 == .denied && box.reports.last?.1 == nil, "No reading from a device the module may no longer see")
        #expect(backend.stopCount == 1)
        backend.disconnect(mouse)
        #expect(box.reports.last?.1 == nil)
        authorizer.state = .granted
        source.refresh()
        #expect(backend.startCount == 2 && box.reports.last?.0 == .granted, "Allowed again, it starts again")
    }

    @Test("A request when access is already decided is answered at once, and asks nothing")
    func decidedRequestCompletesAtOnce() {
        let (source, authorizer, _, box) = make()
        start(source, box)
        for state: PermissionState in [.granted, .denied, .unavailable] {
            authorizer.state = state
            var answered = 0
            source.requestAccess { answered += 1 }
            #expect(answered == 1)
        }
        #expect(authorizer.requests == 0)
    }

    @Test("Requests made while one waits are all answered when it is")
    func requestsQueue() {
        let (source, authorizer, backend, box) = make()
        backend.connected = [keyboard]
        start(source, box)
        var answered: [Int] = []
        source.requestAccess { answered.append(1) }
        source.requestAccess { answered.append(2) }
        #expect(answered.isEmpty)
        authorizer.answer(.granted)
        #expect(answered == [1, 2], "The second request's callback isn't lost")
        #expect(box.reports.last?.1?.hashes == [keyboardHash])
    }

    @Test("Without a key to hash with, the reading is unknown and no device is listed")
    func noKey() {
        let authorizer = FakeAuthorizer()
        authorizer.state = .granted
        let backend = FakeBackend()
        backend.connected = [keyboard]
        backend.devices = [.init(address: keyboard, name: "Keyboard")]
        let source = BluetoothSource(authorizer: authorizer, backend: backend, hasher: BluetoothAddressHasher { nil })
        let box = Box()
        start(source, box)
        #expect(box.reports.last?.0 == .granted && box.reports.last?.1 == nil, "An address with no key never reaches the environment")
        #expect(source.pairedDevices().isEmpty)
    }

    @Test("A report names the key its hashes were made with, and the editor's list does too")
    func reportsNameTheKey() {
        let (source, authorizer, backend, box) = make()
        authorizer.state = .granted
        backend.connected = [keyboard]
        backend.devices = [.init(address: keyboard, name: "Keyboard")]
        start(source, box)
        #expect(box.reports.last?.1?.keyID == keyID)
        #expect(source.keyID == keyID)
        #expect(source.pairedDevices().map(\.keyID) == [keyID])
    }

    @Test("A key lost and made again changes every hash and the ID, so a saved device reads unknown until chosen again")
    func replacedKey() {
        let authorizer = FakeAuthorizer()
        authorizer.state = .granted
        let backend = FakeBackend()
        backend.connected = [keyboard]
        backend.devices = [.init(address: keyboard, name: "Keyboard")]
        let saved = Condition.bluetooth(.init(addressHash: keyboardHash, keyID: keyID, name: "Keyboard"))
        // The keychain item is gone, and a new key was made.
        let newKey = BluetoothAddressHasher { Data(repeating: 9, count: 32) }
        let source = BluetoothSource(authorizer: authorizer, backend: backend, hasher: newKey)
        var environment = TriggerEnvironment()
        source.start { permission, connected in
            environment.permissions[.bluetooth] = permission
            environment.connectedBluetooth = connected
        }
        #expect(environment.connectedBluetooth?.keyID != keyID)
        #expect(saved.evaluate(in: environment) == .unknown, "Not 'not connected', which would be a definite wrong answer")
        // Choosing it again from the list makes a hash the new key matches.
        let again = source.pairedDevices()
        #expect(again.count == 1 && again[0].addressHash != keyboardHash && again[0].keyID == newKey.keyID)
        let chosen = Condition.bluetooth(.init(addressHash: again[0].addressHash, keyID: again[0].keyID, name: again[0].name))
        #expect(chosen.evaluate(in: environment) == .yes)
    }

    @Test("No key means no key ID, so the editor can say so")
    func noKeyNoID() {
        let authorizer = FakeAuthorizer()
        authorizer.state = .granted
        let source = BluetoothSource(authorizer: authorizer, backend: FakeBackend(), hasher: BluetoothAddressHasher { nil })
        #expect(source.keyID == nil)
    }

    @Test("No address reaches a report or the editor's list, only hashes")
    func addressesStayInside() {
        let (source, authorizer, backend, box) = make()
        authorizer.state = .granted
        backend.connected = [keyboard]
        backend.devices = [.init(address: keyboard, name: "Keyboard")]
        start(source, box)
        backend.connect(mouse)
        let reported = box.reports.compactMap(\.1).flatMap(\.hashes)
        #expect(!reported.contains(keyboard) && !reported.contains(mouse))
        #expect(source.pairedDevices().allSatisfy { $0.addressHash != keyboard && BluetoothCondition.normalized(address: $0.addressHash) == nil })
    }

    @Test("Stopping lets the backend go and later events change nothing")
    func stopping() {
        let (source, authorizer, backend, box) = make()
        authorizer.state = .granted
        start(source, box)
        let count = box.reports.count
        source.stop()
        #expect(backend.stopCount == 1)
        backend.connect(keyboard)
        source.refresh()
        #expect(box.reports.count == count)
    }

    @Test("A view drawn without the module's window sees no devices and asks for nothing")
    func environmentDefaultIsInert() {
        #expect(EnvironmentValues().bluetoothSource == nil, "Only the module's window supplies the live source")
        let inert = BluetoothSource.inert
        #expect(inert.pairedDevices().isEmpty)
        #expect(inert.permission == .notDetermined)
        inert.requestAccess()
        #expect(inert.permission == .notDetermined, "Nothing could be asked")
    }

    @Test("Devices are listed only with access")
    func listsOnlyWithAccess() {
        let (source, authorizer, backend, _) = make()
        backend.devices = [.init(address: keyboard, name: "Keyboard")]
        #expect(source.pairedDevices().isEmpty)
        authorizer.state = .granted
        #expect(source.pairedDevices() == [HashedBluetoothDevice(addressHash: keyboardHash, keyID: keyID, name: "Keyboard")])
    }

    @Test("The device sources report permission and readings into the environment, and clear them when no trigger needs them")
    func throughDeviceSources() {
        let (source, authorizer, backend, _) = make()
        authorizer.state = .granted
        backend.connected = [keyboard]
        var environment = TriggerEnvironment()
        let spaces = ActiveSpaceWatcher(center: NotificationCenter(), workspaceCenter: NotificationCenter(), hostBundleIdentifier: "x") { _ in }
        let sources = DeviceSources(report: { change in change(&environment) }, spaces: spaces, bluetooth: source)
        sources.configure([.bluetooth])
        #expect(environment.permission(.bluetooth).isGranted)
        #expect(environment.connectedBluetooth?.hashes == [keyboardHash])
        let condition = Condition.bluetooth(.init(addressHash: keyboardHash, keyID: keyID, name: "Keyboard"))
        #expect(condition.evaluate(in: environment) == .yes)
        sources.configure([])
        #expect(environment.connectedBluetooth == nil)
        #expect(backend.stopCount == 1)
        #expect(condition.evaluate(in: environment) == .unknown)
    }
}

@MainActor
@Suite("The CoreBluetooth authorizer")
struct CoreBluetoothAuthorizerTests {
    private final class Token {}

    private final class Macos {
        var authorization: CBManagerAuthorization = .notDetermined
        var managersMade = 0
    }

    private func make(_ macos: Macos) -> CoreBluetoothAuthorizer {
        CoreBluetoothAuthorizer(authorization: { macos.authorization }, makeManager: { _ in
            macos.managersMade += 1
            return Token()
        })
    }

    @Test("Reading the state makes no manager, so it never prompts")
    func readingNeverAsks() {
        let macos = Macos()
        let authorizer = make(macos)
        for state: CBManagerAuthorization in [.notDetermined, .allowedAlways, .denied, .restricted] {
            macos.authorization = state
            _ = authorizer.state
        }
        #expect(macos.managersMade == 0)
        macos.authorization = .allowedAlways
        #expect(authorizer.state == .granted)
        macos.authorization = .denied
        #expect(authorizer.state == .denied)
        macos.authorization = .restricted
        #expect(authorizer.state == .unavailable)
        macos.authorization = .notDetermined
        #expect(authorizer.state == .notDetermined)
    }

    @Test("A request makes one manager, and a second while it waits makes none but isn't dropped")
    func oneManager() {
        let macos = Macos()
        let authorizer = make(macos)
        var answered: [Int] = []
        authorizer.request { answered.append(1) }
        authorizer.request { answered.append(2) }
        #expect(macos.managersMade == 1)
        macos.authorization = .denied
        authorizer.settleIfDecided()
        #expect(answered == [1, 2])
    }

    @Test("A request still waiting when macOS has decided is ended by the next read, and later requests work again")
    func staleRequestIsReleased() {
        let macos = Macos()
        let authorizer = make(macos)
        var answered = 0
        authorizer.request { answered += 1 }
        authorizer.settleIfDecided()
        #expect(answered == 0, "Still undecided, so it keeps waiting")
        macos.authorization = .allowedAlways
        authorizer.settleIfDecided()
        #expect(answered == 1)
        authorizer.settleIfDecided()
        #expect(answered == 1)
        // A new request can be made once the old one is gone.
        macos.authorization = .notDetermined
        authorizer.request { answered += 10 }
        #expect(macos.managersMade == 2)
    }
}


/// A key store the tests control, standing in for the keychain.
final class FakeKeyStore: BluetoothKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Data?
    private var blocked: Bool
    private var next: UInt8 = 20
    private let resetOutcome: BluetoothKeyReset
    private(set) var resets = 0
    private(set) var keyReads = 0
    private(set) var invalidations = 0

    init(key: Data? = Data(repeating: 7, count: 32), blocked: Bool = false, resetOutcome: BluetoothKeyReset = .done) {
        current = key
        self.blocked = blocked
        self.resetOutcome = resetOutcome
    }

    func key() -> Data? {
        lock.lock()
        defer { lock.unlock() }
        keyReads += 1
        return blocked ? nil : current
    }

    var needsAuthentication: Bool {
        lock.lock()
        defer { lock.unlock() }
        return blocked
    }

    func invalidate() {
        lock.lock()
        defer { lock.unlock() }
        invalidations += 1
    }

    func reset() -> BluetoothKeyReset {
        lock.lock()
        defer { lock.unlock() }
        resets += 1
        guard resetOutcome != .couldNotRemove else { return .couldNotRemove }
        blocked = false
        if resetOutcome == .couldNotCreate {
            current = nil
            return .couldNotCreate
        }
        next += 1
        current = Data(repeating: next, count: 32)
        return .done
    }

    /// The keychain is unlocked.
    func unlock() {
        lock.lock()
        defer { lock.unlock() }
        blocked = false
    }
}

/// A keychain item the tests control, counting every call that reaches it.
final class FakeKeychainItem: KeychainItemAccess, @unchecked Sendable {
    private let lock = NSLock()
    var stored: Data?
    var locked = false
    var addFails = false
    var deleteFails = false
    private(set) var reads = 0
    private(set) var adds = 0
    private(set) var deletes = 0

    func read() -> KeychainRead {
        lock.lock()
        defer { lock.unlock() }
        reads += 1
        if locked { return .needsAuthentication }
        return stored.map(KeychainRead.found) ?? .notFound
    }

    func add(_ data: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        adds += 1
        guard !addFails, stored == nil else { return false }
        stored = data
        return true
    }

    func delete() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        deletes += 1
        guard !deleteFails else { return false }
        stored = nil
        return true
    }
}

@MainActor
@Suite("A key the keychain won't give without asking")
struct BluetoothKeyResetTests {
    private final class Reports {
        var all: [(PermissionState, BluetoothReading?)] = []
    }

    private let keyboard = "aabbccddeeff"

    private func make(_ keys: FakeKeyStore) -> (BluetoothSource, Reports) {
        let authorizer = FakeAuthorizer()
        authorizer.state = .granted
        let backend = FakeBackend()
        backend.connected = [keyboard]
        backend.devices = [.init(address: keyboard, name: "Keyboard")]
        let source = BluetoothSource(authorizer: authorizer, backend: backend, keys: keys)
        let reports = Reports()
        source.start { permission, connected in reports.all.append((permission, connected)) }
        return (source, reports)
    }

    @Test("A key that needs authentication is told from a missing one, and nothing is hashed or listed")
    func blockedIsTold() {
        let (source, reports) = make(FakeKeyStore(blocked: true))
        #expect(source.keyNeedsAuthentication)
        #expect(source.keyID == nil)
        #expect(source.pairedDevices().isEmpty)
        #expect(reports.all.last?.1 == nil, "The reading stays unknown")
        let (missing, _) = make(FakeKeyStore(key: nil))
        #expect(!missing.keyNeedsAuthentication && missing.keyID == nil)
    }

    @Test("Resetting makes a new key: the reading comes back, and a device saved under the old key reads unknown until chosen again")
    func resetMakesANewKey() throws {
        let old = FakeKeyStore(blocked: true)
        let oldHasher = BluetoothAddressHasher { Data(repeating: 7, count: 32) }
        let saved = try Condition.bluetooth(.init(
            addressHash: #require(oldHasher.hash(keyboard)), keyID: #require(oldHasher.keyID), name: "Keyboard"
        ))
        let (source, reports) = make(old)
        #expect(source.resetKey() == .done)
        #expect(old.resets == 1)
        #expect(!source.keyNeedsAuthentication)
        let reading = try #require(reports.all.last?.1, "The connected devices are read again with the new key")
        #expect(reading.keyID == source.keyID && reading.keyID != oldHasher.keyID)
        var environment = TriggerEnvironment()
        environment.permissions[.bluetooth] = .granted
        environment.connectedBluetooth = reading
        #expect(saved.evaluate(in: environment) == .unknown, "The editor says to choose the device again")
        let again = source.pairedDevices()
        #expect(again.count == 1 && again[0].keyID == reading.keyID)
        let chosen = Condition.bluetooth(.init(addressHash: again[0].addressHash, keyID: again[0].keyID, name: "Keyboard"))
        #expect(chosen.evaluate(in: environment) == .yes)
    }

    @Test("A reset that can't be done changes nothing and says so")
    func resetFails() {
        let keys = FakeKeyStore(blocked: true, resetOutcome: .couldNotRemove)
        let (source, reports) = make(keys)
        let count = reports.all.count
        #expect(source.resetKey() == .couldNotRemove)
        #expect(source.keyNeedsAuthentication)
        #expect(reports.all.count == count)
    }

    @Test("A reset that removed the old key but couldn't make a new one says so, and Refresh finds it later")
    func resetCreateFails() {
        let keys = FakeKeyStore(blocked: true, resetOutcome: .couldNotCreate)
        let (source, _) = make(keys)
        #expect(source.resetKey() == .couldNotCreate)
        #expect(!source.keyNeedsAuthentication, "Nothing is blocking it now; there is just no key yet")
        let before = keys.invalidations
        source.refreshKey()
        #expect(keys.invalidations == before + 1, "Refresh asks the keychain afresh")
    }

    @Test("The keychain isn't touched before access is granted, however the editor reads the source")
    func noKeyReadBeforeGrant() {
        let keys = FakeKeyStore()
        let authorizer = FakeAuthorizer()
        let backend = FakeBackend()
        backend.devices = [.init(address: keyboard, name: "Keyboard")]
        let source = BluetoothSource(authorizer: authorizer, backend: backend, keys: keys)
        source.start { _, _ in }
        #expect(source.keyID == nil && source.pairedDevices().isEmpty && !source.keyNeedsAuthentication)
        authorizer.state = .denied
        source.refresh()
        #expect(source.keyID == nil)
        #expect(keys.keyReads == 0, "Opening an editor can't make the key early")
        authorizer.state = .granted
        source.refresh()
        #expect(keys.keyReads > 0 && source.keyID != nil)
    }

    @Test("A wake and Refresh Devices ask the keychain again; nothing else does")
    func invalidationPoints() {
        let keys = FakeKeyStore()
        let authorizer = FakeAuthorizer()
        authorizer.state = .granted
        let source = BluetoothSource(authorizer: authorizer, backend: FakeBackend(), keys: keys)
        source.start { _, _ in }
        source.refresh()
        source.refresh()
        #expect(keys.invalidations == 0, "An app coming to the front doesn't")
        source.wake()
        #expect(keys.invalidations == 1)
        source.refreshKey()
        #expect(keys.invalidations == 2)
    }

    @Test("A source with no key store has nothing to reset")
    func nothingToReset() {
        #expect(BluetoothSource.inert.resetKey() == .couldNotRemove)
        #expect(!BluetoothSource.inert.keyNeedsAuthentication)
    }
}

@Suite("Telling Rebrab from its Settings window by parentage")
struct HostProcessTests {
    @Test("A table of launches and who is running")
    func table() {
        // (parent, other running host processes, expected main)
        let cases: [(pid_t?, Set<pid_t>, Bool, String)] = [
            (1, [], true, "An empty list: nothing it could be a child of"),
            (1, [50], true, "A new main beside an older one: its parent is launchd"),
            (50, [50], false, "Settings, the child of a running main"),
            (99, [50], true, "An orphaned Settings process whose parent is dead"),
            (nil, [50], true, "A failed lookup counts as main, so the module asks"),
            (nil, [], true, "A failed lookup with nothing else running"),
            (50, [50, 60], false, "Two copies with the same ID, and the process is the child of one"),
            (1, [50, 60], true, "Two copies with the same ID, and the process is neither's child"),
        ]
        for (parent, running, expected, why) in cases {
            #expect(HostProcess.isMain(parent: parent, runningHostProcesses: running) == expected, "\(why)")
        }
    }

    @Test("The live lookup finds this process's parent, and nothing for a process that doesn't exist")
    func liveLookup() {
        #expect(HostProcess.parent(of: ProcessInfo.processInfo.processIdentifier) == getppid())
        #expect(HostProcess.parent(of: 2_000_000_000) == nil)
    }
}


@Suite("The keychain key, as the module keeps it")
struct BluetoothKeychainTests {
    private func make(_ item: FakeKeychainItem, bytes: UInt8 = 5) -> BluetoothKeychain {
        BluetoothKeychain(access: item, randomBytes: { Data(repeating: bytes, count: 32) })
    }

    @Test("First use makes the key once, and it is remembered")
    func firstUse() {
        let item = FakeKeychainItem()
        let keychain = make(item)
        #expect(keychain.key() == Data(repeating: 5, count: 32))
        for _ in 0 ..< 10 {
            _ = keychain.key()
        }
        #expect(item.reads == 1 && item.adds == 1, "Ten more reads reach the keychain no more")
        #expect(!keychain.needsAuthentication)
    }

    @Test("A locked keychain is asked once, not at every event, and again only after invalidate")
    func lockedIsRemembered() {
        let item = FakeKeychainItem()
        item.stored = Data(repeating: 9, count: 32)
        item.locked = true
        let keychain = make(item)
        for _ in 0 ..< 20 {
            #expect(keychain.key() == nil)
            #expect(keychain.needsAuthentication)
        }
        #expect(item.reads == 1 && item.adds == 0, "No new key is made over one that can't be read")
        // The user unlocks the keychain. Nothing changes until Refresh Devices, a reset or a wake.
        item.locked = false
        #expect(keychain.key() == nil)
        keychain.invalidate()
        #expect(keychain.key() == Data(repeating: 9, count: 32))
        #expect(!keychain.needsAuthentication)
        #expect(item.reads == 2)
    }

    @Test("A key that couldn't be made is remembered too, and tried again only after invalidate")
    func missingIsRemembered() {
        let item = FakeKeychainItem()
        item.addFails = true
        let keychain = make(item)
        for _ in 0 ..< 10 {
            #expect(keychain.key() == nil)
        }
        #expect(item.adds == 1)
        item.addFails = false
        #expect(keychain.key() == nil)
        keychain.invalidate()
        #expect(keychain.key() == Data(repeating: 5, count: 32))
        #expect(item.adds == 2)
    }

    @Test("A key made by another copy in the meantime is the one used")
    func duplicate() {
        // The first read finds nothing; before the add lands another copy stores its key.
        let racing = RacingItem(winner: Data(repeating: 8, count: 32))
        let raced = BluetoothKeychain(access: racing, randomBytes: { Data(repeating: 5, count: 32) })
        #expect(raced.key() == Data(repeating: 8, count: 32))
    }

    @Test("A reset says whether the old key couldn't be removed, couldn't be replaced, or was replaced")
    func resets() {
        let item = FakeKeychainItem()
        item.stored = Data(repeating: 9, count: 32)
        item.deleteFails = true
        let keychain = make(item)
        #expect(keychain.reset() == .couldNotRemove)
        #expect(item.stored == Data(repeating: 9, count: 32), "Nothing changed")
        item.deleteFails = false
        item.addFails = true
        #expect(keychain.reset() == .couldNotCreate)
        #expect(item.stored == nil, "The old key is gone")
        item.addFails = false
        keychain.invalidate()
        #expect(keychain.key() == Data(repeating: 5, count: 32))
        #expect(make(item, bytes: 6).reset() == .done)
        #expect(item.stored == Data(repeating: 6, count: 32))
    }
}

/// An item that another copy of the module fills in between the first read and the add.
final class RacingItem: KeychainItemAccess, @unchecked Sendable {
    private let winner: Data
    private var firstRead = true

    init(winner: Data) {
        self.winner = winner
    }

    func read() -> KeychainRead {
        if firstRead {
            firstRead = false
            return .notFound
        }
        return .found(winner)
    }

    func add(_: Data) -> Bool {
        false
    }

    func delete() -> Bool {
        true
    }
}
