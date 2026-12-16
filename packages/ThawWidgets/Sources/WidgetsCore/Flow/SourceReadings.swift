//
//  SourceReadings.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What the system reports right now. A reading that isn't available is nil.
struct SourceReadings: Equatable, Sendable {
    var cpu: Double?
    var gpu: Double?
    var memory: Double?
    /// Bytes per second.
    var networkDownload: Double?
    var networkUpload: Double?
    var batteryLevel: Double?
    var isCharging: Bool?
    var wifiIsOn: Bool?
    var wifiStrength: Double?
    var audioOutputName: String?
    var audioIsBluetooth: Bool?
}

/// The readings a set of widgets needs, so the engine reads only those.
struct SourceNeeds: OptionSet, Sendable {
    let rawValue: Int
    static let cpu = SourceNeeds(rawValue: 1)
    static let memory = SourceNeeds(rawValue: 2)
    static let network = SourceNeeds(rawValue: 4)
    static let battery = SourceNeeds(rawValue: 8)
    static let wifi = SourceNeeds(rawValue: 16)
    static let audio = SourceNeeds(rawValue: 32)
    static let gpu = SourceNeeds(rawValue: 64)
}

// What each reading source gives for the readings.

extension NetworkSettings {
    func value(from readings: SourceReadings) -> FlowValue {
        let down = readings.networkDownload
        let up = readings.networkUpload
        let rate: Double? = switch direction {
        case .download: down
        case .upload: up
        case .total: down.flatMap { down in up.map { down + $0 } }
        }
        return rate.map { .number($0, .bytesPerSecond) } ?? .none
    }
}

extension BatterySettings {
    func value(from readings: SourceReadings) -> FlowValue {
        switch field {
        case .level: readings.batteryLevel.map { .number($0, .fraction) } ?? .none
        case .isCharging: readings.isCharging.map { .flag($0) } ?? .none
        }
    }
}

extension WiFiSettings {
    func value(from readings: SourceReadings) -> FlowValue {
        switch field {
        case .isOn: readings.wifiIsOn.map { .flag($0) } ?? .none
        case .strength: readings.wifiStrength.map { .number($0, .fraction) } ?? .none
        }
    }
}

extension AudioSettings {
    func value(from readings: SourceReadings) -> FlowValue {
        switch field {
        case .outputName: readings.audioOutputName.map { .text($0) } ?? .none
        case .isBluetooth: readings.audioIsBluetooth.map { .flag($0) } ?? .none
        }
    }
}
