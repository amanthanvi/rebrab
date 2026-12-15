//
//  WiFiWatcher.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreWLAN
import Foundation
import TriggersCore

/// Reads the Wi-Fi connection and hears when it changes. macOS withholds the network's name from an app
/// without Location access, so the reading says connected with no name until it is allowed.
@MainActor
final class WiFiWatcher {
    private final class Events: NSObject, CWEventDelegate, @unchecked Sendable {
        let onEvent: @Sendable () -> Void

        init(onEvent: @escaping @Sendable () -> Void) {
            self.onEvent = onEvent
        }

        func ssidDidChangeForWiFiInterface(withName _: String) {
            onEvent()
        }

        func linkDidChangeForWiFiInterface(withName _: String) {
            onEvent()
        }

        func powerStateDidChangeForWiFiInterface(withName _: String) {
            onEvent()
        }
    }

    private var events: Events?

    func start(onChange: @escaping @MainActor () -> Void) {
        guard events == nil else { return }
        let events = Events { Task { @MainActor in onChange() } }
        self.events = events
        let client = CWWiFiClient.shared()
        client.delegate = events
        for event in [CWEventType.ssidDidChange, .linkDidChange, .powerDidChange] {
            try? client.startMonitoringEvent(with: event)
        }
    }

    func stop() {
        guard events != nil else { return }
        try? CWWiFiClient.shared().stopMonitoringAllEvents()
        CWWiFiClient.shared().delegate = nil
        events = nil
    }

    static func read() -> WiFiReading {
        guard let interface = CWWiFiClient.shared().interface(), interface.powerOn() else { return .off }
        if let ssid = interface.ssid() {
            return .connected(ssid: ssid)
        }
        return interface.serviceActive() ? .connected(ssid: nil) : .notConnected
    }
}
