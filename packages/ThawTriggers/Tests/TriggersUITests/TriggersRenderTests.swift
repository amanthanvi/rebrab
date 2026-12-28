//
//  TriggersRenderTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import Testing
import ThawModuleTestSupport
@testable import ThawTriggers
@testable import TriggersCore

/// Stands in for the system: the windows below are built against readings set by hand.
@MainActor
final class StubSources: TriggerSources {
    var report: (@MainActor (_ change: (inout TriggerEnvironment) -> Void) -> Void)?

    func configure(_: SourceNeeds) {}
    func requestPermission(_: TriggerPermission) {}
    func refreshPermissions() {}
    func currentPlace() async -> (latitude: Double, longitude: Double)? {
        nil
    }
}

extension TriggerOutputs {
    /// Outputs that do nothing but pass on each profile request.
    static func applying(_ applyProfile: @escaping @MainActor (TriggerProfileRequest) -> Void) -> TriggerOutputs {
        TriggerOutputs(
            holdItem: { _ in }, releaseItem: { _ in }, holdHiddenSection: {}, releaseHiddenSection: {},
            applyProfile: applyProfile, itemIDs: { _ in [] }
        )
    }
}

/// Draws the editor for each new kind of condition, and the window, in a window that is never shown. With
/// `TRIGGERS_SCREENSHOT_DIR` set, the pictures are saved there as well, for looking at.
@MainActor
@Suite("Triggers windows, drawn offscreen")
struct TriggersRenderTests {
    private let suites = ScratchSuites(prefix: "TriggersRenderTests")
    private static let hasher = BluetoothAddressHasher { Data(repeating: 7, count: 32) }

    private func manager() throws -> (TriggersManager, StubSources) {
        let defaults = try #require(suites.make())
        let manager = TriggersManager(store: defaults)
        let sources = StubSources()
        manager.start(sources: sources, outputs: .applying { _ in })
        sources.report? {
            $0.isTimeMachineBackingUp = true
            $0.activeScreenWidth = 2560
            $0.isMirroring = false
            $0.runningApps = []
            $0.isCameraInUse = false
            $0.isMicrophoneInUse = true
            $0.isVPNConnected = true
            $0.audioOutput = AudioOutputReading(uid: "studio", name: "Studio Display Speakers")
            $0.isLowPowerMode = false
            $0.thermal = .fair
            $0.spaces = SpacesReading(displays: [
                .init(id: "BUILT-IN", name: "Built-in Retina Display", desktops: [1, 2, 3], currentDesktop: 2),
                .init(id: "STUDIO", name: "Studio Display", desktops: [1, 2], currentDesktop: 1),
            ])
        }
        return (manager, sources)
    }

    private func render(_ view: some View, name: String, size: CGSize = CGSize(width: 560, height: 1100)) async throws {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        // SwiftUI fills in a form over a few turns of the run loop.
        for _ in 0 ..< 20 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let bytes = try #require(bitmap.bitmapData)
        let pixels = Data(bytes: bytes, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        #expect(Set(pixels).count > 8, "\(name) drew something")
        if let directory = ProcessInfo.processInfo.environment["TRIGGERS_SCREENSHOT_DIR"],
           let png = bitmap.representation(using: .png, properties: [:]) {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try png.write(to: URL(filePath: directory).appending(path: "\(name).png"))
        }
    }

    private func editor(_ trigger: Trigger, _ manager: TriggersManager) -> some View {
        TriggerEditor(draft: TriggerDraft(trigger), manager: manager, itemSource: ThawItemSource(), profileSource: ThawProfileSource())
    }

    @Test("The editor draws for each new condition")
    func editors() async throws {
        let (manager, _) = try manager()
        let conditions: [(String, Condition)] = [
            ("time-machine", .timeMachine(.init())),
            ("screen-width", .screenWidth(.init(minimumWidth: 2560))),
            ("icon-change", .itemImage(.init(item: .init(id: "test:1", name: "Sample")))),
            ("icon-reference", .itemImage(.init(item: .init(id: "test:1", name: "Sample"), mode: .matches, reference: Data(repeating: 1, count: 32)))),
            ("screen-sharing", .screenSharing(.init())),
            ("camera-microphone", .recording(.init())),
            ("vpn", .vpn(.init())),
            ("sound-output", .audioOutput(.init(uid: "studio", name: "Studio Display Speakers"))),
            ("low-power-heat", .powerState(.init(kind: .thermalFair))),
            ("desktop-space", .activeSpace(.init(displayID: "BUILT-IN", displayName: "Built-in Retina Display", desktop: 3))),
            ("bluetooth-needs-access", .bluetooth(.init(addressHash: Self.hasher.hash("aabbccddeeff") ?? "", keyID: Self.hasher.keyID ?? "", name: "Magic Keyboard"))),
        ]
        for (name, condition) in conditions {
            let trigger = Trigger(condition: condition, actions: [.showHiddenSection])
            try await render(editor(trigger, manager), name: "editor-\(name)")
        }
    }

    @Test("The Bluetooth editor draws with access, with the paired devices to choose from")
    func bluetoothWithAccess() async throws {
        let (manager, sources) = try manager()
        sources.report? { $0.permissions[.bluetooth] = .granted }
        let authorizer = FakeAuthorizer()
        authorizer.state = .granted
        let backend = FakeBackend()
        backend.devices = [.init(address: "aabbccddeeff", name: "Magic Keyboard"), .init(address: "112233445566", name: "Magic Trackpad")]
        let source = BluetoothSource(authorizer: authorizer, backend: backend, hasher: Self.hasher)
        let view = Form {
            BluetoothEditor(value: .constant(.init(addressHash: Self.hasher.hash("aabbccddeeff") ?? "", keyID: Self.hasher.keyID ?? "", name: "Magic Keyboard")), manager: manager)
        }
        .formStyle(.grouped)
        .environment(\.bluetoothSource, source)
        try await render(view, name: "editor-bluetooth-with-access", size: CGSize(width: 560, height: 360))
    }

    @Test("The Bluetooth editor says to choose the device again after its key was made again, and when there is no key")
    func bluetoothKeyNotes() async throws {
        let (manager, sources) = try manager()
        sources.report? { $0.permissions[.bluetooth] = .granted }
        let authorizer = FakeAuthorizer()
        authorizer.state = .granted
        let backend = FakeBackend()
        backend.devices = [.init(address: "aabbccddeeff", name: "Magic Keyboard")]
        let saved = BluetoothCondition(addressHash: Self.hasher.hash("aabbccddeeff") ?? "", keyID: "ffffffffffffffff", name: "Magic Keyboard")
        let replaced = BluetoothSource(authorizer: authorizer, backend: backend, hasher: Self.hasher)
        let noKey = BluetoothSource(authorizer: authorizer, backend: backend, hasher: BluetoothAddressHasher { nil })
        let blocked = BluetoothSource(authorizer: authorizer, backend: backend, keys: FakeKeyStore(blocked: true))
        for (name, source) in [("choose-again", replaced), ("no-key", noKey), ("key-blocked", blocked)] {
            let view = Form {
                BluetoothEditor(value: .constant(saved), manager: manager)
            }
            .formStyle(.grouped)
            .environment(\.bluetoothSource, source)
            try await render(view, name: "editor-bluetooth-\(name)", size: CGSize(width: 560, height: 360))
        }
    }

    @Test("The editor draws the timing section with a reveal time and a cooldown")
    func timing() async throws {
        let (manager, _) = try manager()
        let trigger = Trigger(
            name: "Meeting", condition: .all([.recording(.init()), .vpn(.init())]), actions: [.showHiddenSection],
            delaySeconds: 10, revealDuration: .forTime(seconds: 30), cooldownSeconds: 45
        )
        try await render(editor(trigger, manager), name: "editor-timing-combined", size: CGSize(width: 560, height: 1500))
    }

    @Test("A test run's result draws in the Right Now section")
    func testRunResult() async throws {
        let (manager, _) = try manager()
        let trigger = Trigger(condition: .all([.recording(.init()), .vpn(.init())]), actions: [.showHiddenSection], delaySeconds: 10)
        let run = manager.liveRun(trigger)
        let view = Form {
            RightNowSection(draft: TriggerDraft(trigger), manager: manager, testRun: .constant(run))
        }
        .formStyle(.grouped)
        try await render(view, name: "right-now-test-run", size: CGSize(width: 560, height: 420))
    }

    @Test("The window draws with all triggers on, with them off and with activity")
    func window() async throws {
        let (manager, sources) = try manager()
        manager.save(Trigger(name: "On a call", condition: .recording(.init()), actions: [.showHiddenSection], revealDuration: .forTime(seconds: 30), cooldownSeconds: 45))
        manager.save(Trigger(condition: .vpn(.init()), actions: [.showHiddenSection], revealDuration: .forever))
        sources.report? { $0.isMicrophoneInUse = false }
        sources.report? { $0.isMicrophoneInUse = true }
        manager.testRun(manager.triggers[1])
        let view = TriggersView(manager: manager, itemSource: ThawItemSource(), profileSource: ThawProfileSource())
        try await render(view, name: "window-on", size: CGSize(width: 560, height: 1000))
        manager.setTriggersOn(false)
        try await render(view, name: "window-off", size: CGSize(width: 560, height: 1000))
    }
}
