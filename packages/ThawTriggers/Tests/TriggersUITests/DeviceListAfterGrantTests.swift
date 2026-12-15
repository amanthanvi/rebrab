//
//  DeviceListAfterGrantTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import SwiftUI
import Testing
import ThawModuleTestSupport
@testable import ThawTriggers
@testable import TriggersCore

/// The device editors read their lists again after access is granted, with the editor still open. The editor used to
/// re-read only when the engine's copy of the permission changed, which a grant in System Settings never reaches, nor
/// one made while the engine isn't reporting Bluetooth. A fake authorizer stands in for macOS's answer, since a test
/// can't press the real prompt.
@MainActor
@Suite("Device editors list devices after a grant, without reopening", .serialized)
struct DeviceListAfterGrantTests {
    private static let hasher = BluetoothAddressHasher { Data(repeating: 7, count: 32) }
    private let suites = ScratchSuites(prefix: "DeviceListAfterGrantTests")

    private func make() -> (BluetoothSource, FakeAuthorizer, FakeBackend) {
        let authorizer = FakeAuthorizer()
        let backend = FakeBackend()
        backend.devices = [.init(address: "aabbccddeeff", name: "Magic Keyboard"), .init(address: "112233445566", name: "Magic Trackpad")]
        return (BluetoothSource(authorizer: authorizer, backend: backend, hasher: Self.hasher), authorizer, backend)
    }

    /// Draws a view in a window that is never shown, over a few turns of the run loop, and keeps it alive.
    @MainActor
    private final class Drawn {
        let window: NSWindow
        let host: NSView

        init(_ view: some View) {
            host = NSHostingView(rootView: view)
            window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: 420), styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.frame = window.contentLayoutRect
        }

        func settle() async {
            for _ in 0 ..< 10 {
                host.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0 ..< 100 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    // MARK: The list

    @Test("A grant answered in the prompt lists the devices, with no engine to report it")
    func promptAnswerLists() {
        let (source, authorizer, _) = make()
        let list = BluetoothDeviceList()
        list.reload(from: source)
        #expect(list.devices.isEmpty)
        #expect(list.readUnder == .notDetermined)

        // What the editor's button does: the request's answer reads the list again.
        source.requestAccess { [list, source] in list.reloadIfAccessChanged(from: source) }
        authorizer.answer(.granted)

        #expect(list.readUnder == .granted)
        #expect(list.devices.map(\.name) == ["Magic Keyboard", "Magic Trackpad"])
        #expect(list.keyID == Self.hasher.keyID)
    }

    @Test("A grant made in System Settings is found on the next look, and an unchanged one reads nothing again")
    func silentGrantLists() {
        let (source, authorizer, backend) = make()
        let list = BluetoothDeviceList()
        list.reload(from: source)
        #expect(!list.reloadIfAccessChanged(from: source), "nothing changed, so nothing is read")

        authorizer.decideSilently(.granted)
        #expect(list.reloadIfAccessChanged(from: source))
        #expect(list.devices.count == 2)
        let reads = backend.reads
        #expect(!list.reloadIfAccessChanged(from: source))
        #expect(backend.reads == reads, "the devices aren't read again while access stays the same")
    }

    @Test("Access taken away empties the list")
    func revocationEmpties() {
        let (source, authorizer, _) = make()
        authorizer.state = .granted
        let list = BluetoothDeviceList()
        list.reload(from: source)
        #expect(list.devices.count == 2)

        authorizer.decideSilently(.denied)
        #expect(list.reloadIfAccessChanged(from: source))
        #expect(list.devices.isEmpty)
        #expect(list.keyID == nil)
        #expect(list.readUnder == .denied)
    }

    // MARK: The editors

    @Test("The open Bluetooth editor lists the devices once the module comes back after a grant, with no engine running")
    func openEditorListsAfterGrant() async throws {
        let (source, authorizer, backend) = make()
        let manager = try TriggersManager(store: #require(suites.make()))
        let drawn = Drawn(
            Form { BluetoothEditor(value: .constant(BluetoothCondition()), manager: manager) }
                .formStyle(.grouped)
                .environment(\.bluetoothSource, source)
        )
        await drawn.settle()
        #expect(backend.reads == 0, "nothing is read before access")

        authorizer.decideSilently(.granted)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        #expect(await eventually { backend.reads > 0 }, "the editor read the devices without being reopened")
        let reads = backend.reads

        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        await drawn.settle()
        #expect(backend.reads == reads, "coming back with access unchanged reads nothing again")
    }

    @Test("The open sound output editor lists the devices again when the module comes back")
    func openAudioEditorReReads() async {
        @MainActor
        final class Counter {
            var reads = 0
        }
        let counter = Counter()
        let drawn = Drawn(
            Form {
                AudioOutputEditor(value: .constant(AudioOutputCondition())) {
                    counter.reads += 1
                    return [AudioOutputReading(uid: "studio", name: "Studio Display Speakers")]
                }
            }
            .formStyle(.grouped)
        )
        await drawn.settle()
        let opened = counter.reads
        #expect(opened >= 1)

        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        #expect(await eventually { counter.reads > opened })
    }
}
