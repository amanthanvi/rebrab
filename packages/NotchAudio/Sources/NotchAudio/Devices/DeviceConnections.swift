//
//  DeviceConnections.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A connected device's identity: IOBluetooth's normalized address, kept in memory only and never
/// logged or shown.
struct DeviceIdentity: Hashable, Sendable {
    var address: String
}

/// Which connections get a banner (S10 plan §9). Devices already connected at start or wake are
/// seeded silently, and the first connect callback for each is suppressed by identity, not by a
/// time window. Callbacks are deduplicated by state, and one carrying an older generation (from
/// before a stop or a revocation) does nothing.
struct DeviceConnections: Sendable {
    enum Change: Sendable, Equatable {
        case connected(DeviceIdentity)
        case disconnected(DeviceIdentity)
    }

    private(set) var generation = 0
    private(set) var connected: Set<DeviceIdentity> = []
    /// Seeded devices whose first connect callback hasn't come yet.
    private var awaitingFirstCallback: Set<DeviceIdentity> = []

    /// Starts watching: the devices connected now are seeded silently. Returns the generation the
    /// watcher's callbacks must carry.
    mutating func start(connectedNow: Set<DeviceIdentity>) -> Int {
        generation += 1
        connected = connectedNow
        awaitingFirstCallback = connectedNow
        return generation
    }

    /// The watcher's own snapshot, taken once its callbacks were registered. Only devices in both
    /// snapshots stay seeded: one missing from the second left in between, so its next connect
    /// banners. Devices only the second shows are returned, to show as connects, or seeded too when
    /// `silently` (a start at wake).
    mutating func confirm(connectedNow second: Set<DeviceIdentity>, silently: Bool) -> Set<DeviceIdentity> {
        connected.formIntersection(second)
        awaitingFirstCallback.formIntersection(second)
        let arrived = second.subtracting(connected)
        guard silently else { return arrived }
        connected.formUnion(arrived)
        awaitingFirstCallback.formUnion(arrived)
        return []
    }

    /// At wake, before the resync: the set is retaken silently.
    mutating func retake(connectedNow: Set<DeviceIdentity>) {
        connected = connectedNow
        awaitingFirstCallback = connectedNow
    }

    /// On stop or a Bluetooth revocation: every callback still on its way does nothing.
    mutating func stop() {
        generation += 1
        connected = []
        awaitingFirstCallback = []
    }

    /// A connect callback. Nil when it changes nothing worth showing.
    mutating func didConnect(_ device: DeviceIdentity, generation: Int) -> Change? {
        guard generation == self.generation else { return nil }
        if awaitingFirstCallback.remove(device) != nil { return nil }
        guard connected.insert(device).inserted else { return nil }
        return .connected(device)
    }

    /// A disconnect callback. A seeded device's later reconnect banners.
    mutating func didDisconnect(_ device: DeviceIdentity, generation: Int) -> Change? {
        guard generation == self.generation else { return nil }
        awaitingFirstCallback.remove(device)
        guard connected.remove(device) != nil else { return nil }
        return .disconnected(device)
    }
}
