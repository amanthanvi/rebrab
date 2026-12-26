//
//  RegistryBatteryReader.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import IOKit

/// A battery is attributable only to a connected device the Bluetooth watcher already knows.
/// IORegistry properties vary by device and OS. Only explicit percentages with a matching
/// address qualify, and conflicting reports for a component leave that component unknown.
@MainActor
struct RegistryBatteryReader: DeviceBatteryReader {
    var records: @MainActor () -> [[String: Any]] = RegistryBatteryReader.readServices

    /// A scan covers every device. Share it only within this refresh, even when it found no entries.
    func withSnapshot(_ body: (DeviceBatteryLookup) -> Void) {
        var snapshot: [[String: Any]]?
        let reader = RegistryBatteryReader {
            if let snapshot { return snapshot }
            let current = records()
            snapshot = current
            return current
        }
        body(reader.levels(of:))
    }

    func levels(of device: DeviceIdentity) -> DeviceBatteryLevels? {
        guard let address = Self.address(device.address) else { return nil }
        let matching = records().filter { Self.matches($0, address: address) }
        func percent(_ key: String) -> Int? {
            let values = Set(matching.compactMap { record -> Int? in
                guard let number = record[key] as? NSNumber,
                      CFGetTypeID(number) != CFBooleanGetTypeID(),
                      let level = Int(exactly: number.doubleValue), (0 ... 100).contains(level)
                else { return nil }
                return level
            })
            return values.count == 1 ? values.first : nil
        }
        var levels = DeviceBatteryLevels(
            left: percent("BatteryPercentLeft"), right: percent("BatteryPercentRight"), batteryCase: percent("BatteryPercentCase")
        )
        // A pair can have both an aggregate and individual batteries. Warn only once per component.
        if levels.isEmpty { levels.single = percent("BatteryPercent") }
        return levels.isEmpty ? nil : levels
    }

    private static func matches(_ record: [String: Any], address: String) -> Bool {
        guard record["Connected"] as? Bool != false else { return false }
        let identities = ["DeviceAddress", "BD_ADDR", "BluetoothAddress"].compactMap { record[$0] }
        if !identities.isEmpty {
            return identities.allSatisfy { Self.address($0) == address }
        }
        // Some Bluetooth HID services use the address as their serial number.
        guard let transport = record["Transport"] as? String,
              ["Bluetooth", "Bluetooth Low Energy"].contains(transport),
              let serial = record["SerialNumber"] as? String
        else { return false }
        return Self.address(serial) == address
    }

    private static func address(_ value: Any) -> String? {
        if let data = value as? Data, data.count == 6 {
            return data.map { String(format: "%02x", $0) }.joined()
        }
        guard let string = value as? String else { return nil }
        let groups = string.split(omittingEmptySubsequences: false) { $0 == ":" || $0 == "-" }
        guard groups.count == 1 || (groups.count == 6 && groups.allSatisfy { $0.count == 2 }) else { return nil }
        let compact = groups.joined()
        guard compact.utf8.count == 12, compact.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return compact.lowercased()
    }

    /// Ask only Bluetooth and accessory HID services for the fields above. No broad property
    /// dumps, selectors, device queries or identifier persistence.
    private static func readServices() -> [[String: Any]] {
        let classes = ["IOBluetoothDevice", "AppleDeviceManagementHIDEventService", "AppleHSBluetoothDevice", "IOBluetoothHIDDriver"]
        return classes.flatMap { name -> [[String: Any]] in
            var iterator: io_iterator_t = 0
            guard let matching = IOServiceMatching(name),
                  IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS
            else { return [] }
            defer { IOObjectRelease(iterator) }
            var result: [[String: Any]] = []
            while case let service = IOIteratorNext(iterator), service != 0 {
                defer { IOObjectRelease(service) }
                let keys = [
                    "DeviceAddress", "BD_ADDR", "BluetoothAddress", "Connected", "Transport", "SerialNumber",
                    "BatteryPercentLeft", "BatteryPercentRight", "BatteryPercentCase", "BatteryPercent",
                ]
                var entry: [String: Any] = [:]
                for key in keys {
                    entry[key] = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                }
                result.append(entry)
            }
            return result
        }
    }
}
