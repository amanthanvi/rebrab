//
//  DeviceWatches.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The disconnect watches, apart from IOBluetooth, so their rules can be tested (S10 plan §9). Each
/// device has at most one watch, named by its notice; a disconnect callback acts only if its watch is
/// still the device's current one and the device really isn't connected. IOBluetooth's disconnect
/// notices fire once, and one can be lost across sleep, so a wake re-registers every connected
/// device's watch rather than trusting what's recorded.
struct DeviceWatches: Sendable {
    /// What a resync does: watches to remove, then devices to watch afresh.
    struct Plan: Equatable, Sendable {
        var unregister: Set<String>
        var register: Set<String>
    }

    /// Each device's current watch, named by the identity of the notice it was registered as.
    private(set) var tokens: [String: ObjectIdentifier] = [:]

    /// A device's new watch, replacing any it had.
    mutating func install(_ address: String, token: ObjectIdentifier) {
        tokens[address] = token
    }

    mutating func remove(_ address: String) {
        tokens[address] = nil
    }

    mutating func removeAll() {
        tokens = [:]
    }

    /// A disconnect callback from the watch `token`: whether to act on it. It also retires the watch
    /// when it does.
    mutating func disconnect(_ address: String, token: ObjectIdentifier, stillConnected: Bool) -> Bool {
        guard tokens[address] == token, !stillConnected else { return false }
        tokens[address] = nil
        return true
    }

    /// At wake: every recorded watch goes, and every connected device is watched again.
    func resyncPlan(connected: Set<String>) -> Plan {
        Plan(unregister: Set(tokens.keys), register: connected)
    }
}

/// Reads a device's PnP Information records from its service records' attributes, as plain maps of
/// attribute ID to value: the ServiceClassIDList (0x0001) as an array of 16-bit UUIDs, and numbers
/// for the rest. Only a record whose class list names PnP Information (0x1200) counts; a record that
/// merely mentions 0x1200 elsewhere doesn't.
enum DeviceIDExtraction {
    static let serviceClassIDList = 0x0001
    static let pnpInformation = 0x1200
    static let vendorID = 0x0201
    static let productID = 0x0202
    static let vendorIDSource = 0x0205

    static func records(from services: [[Int: Any]]) -> [DeviceIDRecord] {
        services.filter { ($0[serviceClassIDList] as? [Int])?.contains(pnpInformation) == true }.map { attributes in
            DeviceIDRecord(
                vendorIDSource: attributes[vendorIDSource] as? Int,
                vendorID: attributes[vendorID] as? Int,
                productID: attributes[productID] as? Int
            )
        }
    }
}
