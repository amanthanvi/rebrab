//
//  FlowValue.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What a unit of a number means, which decides how it is written.
enum FlowUnit: String, Codable, Equatable, Sendable {
    case plain
    /// 0 to 1, written as a percentage.
    case fraction
    case bytesPerSecond
    case seconds
    case celsius, fahrenheit, uvIndex, millimeters
}

/// A value passing between the nodes of a widget.
enum FlowValue: Equatable, Sendable {
    /// Nothing to report: a reading that isn't available, or a node that isn't wired.
    case none
    case flag(Bool)
    case number(Double, FlowUnit = .plain)
    case text(String)
    /// PNG data.
    case image(Data)
    /// Converted to the selected readings before it is passed to other steps.
    case weather(WeatherReading)

    /// The value as a number, reading a flag as 0 or 1 and a text that is a number as that number.
    var asNumber: Double? {
        switch self {
        case let .number(value, _): value.isFinite ? value : nil
        case let .flag(value): value ? 1 : 0
        case let .text(text): Double(text.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isFinite ? $0 : nil }
        case .none, .image, .weather: nil
        }
    }

    /// Whether the value counts as "on".
    var isTruthy: Bool {
        switch self {
        case .none: false
        case let .flag(value): value
        case let .number(value, _): value != 0 && value.isFinite
        case let .text(text):
            !["", "0", "false", "off", "no"].contains(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        case .image, .weather: true
        }
    }

    var unit: FlowUnit {
        if case let .number(_, unit) = self { unit } else { .plain }
    }

    /// The value as the text a person reads.
    var displayText: String {
        switch self {
        case .none: "–"
        case let .flag(value): Self.onOffText(value)
        case let .number(value, unit): Self.format(value, unit: unit)
        case let .text(text): text
        case .image, .weather: ""
        }
    }

    private static func onOffText(_ value: Bool) -> String {
        if value { return String(localized: "On") }
        return String(localized: "Off")
    }

    static func format(_ value: Double, unit: FlowUnit) -> String {
        guard value.isFinite else { return "–" }
        switch unit {
        case .plain: return plain(value)
        case .fraction: return "\(Int((value * 100).rounded()))%"
        case .seconds: return "\(plain(value)) s"
        case .celsius: return "\(plain(value.rounded()))°C"
        case .fahrenheit: return "\(plain(value.rounded()))°F"
        case .uvIndex: return String(localized: "UV \(plain(value))")
        case .millimeters: return "\(plain(value)) mm"
        case .bytesPerSecond:
            let steps = ["B/s", "KB/s", "MB/s", "GB/s"]
            var scaled = max(0, value)
            var step = 0
            while scaled >= 1000, step < steps.count - 1 {
                scaled /= 1000
                step += 1
            }
            return step == 0 ? "\(Int(scaled.rounded())) \(steps[0])" : "\(oneDecimal(scaled)) \(steps[step])"
        }
    }

    private static func plain(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : oneDecimal(value)
    }

    private static func oneDecimal(_ value: Double) -> String {
        String(format: "%.1f", value)
    }
}
