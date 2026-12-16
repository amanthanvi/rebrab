//
//  Bartender7Values.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Reads loosely typed values out of Bartender's preferences.
///
/// Bartender 7 stores some values as plain property-list objects and others as
/// JSON, either as Data or as a String. Every reader here accepts all three and
/// returns nil for anything of the wrong shape, so a damaged key is reported
/// instead of stopping the import.
nonisolated enum Bartender7Values {
    /// The largest JSON value read from one key. Bartender's own documents are
    /// far smaller; anything bigger is refused rather than parsed.
    static let maxJSONBytes = 4 * 1024 * 1024

    static func bool(_ value: Any?) -> Bool? {
        switch value {
        case let bool as Bool: bool
        case let number as NSNumber: number.boolValue
        case let string as String: Bool(string.lowercased())
        default: nil
        }
    }

    static func double(_ value: Any?) -> Double? {
        switch value {
        case let number as NSNumber: number.doubleValue.isFinite ? number.doubleValue : nil
        case let string as String: Double(string).flatMap { $0.isFinite ? $0 : nil }
        default: nil
        }
    }

    static func int(_ value: Any?) -> Int? {
        guard let double = double(value), double.rounded() == double, abs(double) < 1e15 else { return nil }
        return Int(double)
    }

    /// Enum parameters and positions must be numbers. A property-list Boolean also bridges to NSNumber.
    static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return int(number)
    }

    static func string(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The most elements read from any one list. A property list can point
    /// many entries at one shared object, so a small file can describe a huge
    /// list; reading stops here instead.
    static let maxListCount = 1000

    /// Whether text has the reverse-DNS shape of a bundle identifier, such as com.example.app.
    static func isBundleID(_ text: String) -> Bool {
        text.count <= 255 && text.wholeMatch(of: /[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+/) != nil
    }

    static func strings(_ value: Any?) -> [String] {
        (array(value) ?? []).compactMap(string)
    }

    static func dictionary(_ value: Any?) -> [String: Any]? {
        json(value) as? [String: Any]
    }

    /// At most maxListCount elements, plus one so callers can tell a list was cut.
    static func array(_ value: Any?) -> [Any]? {
        (json(value) as? [Any]).map { Array($0.prefix(maxListCount + 1)) }
    }

    /// The value itself when it is already a dictionary or an array, otherwise
    /// the JSON it holds as Data or as a String.
    static func json(_ value: Any?) -> Any? {
        switch value {
        case let dictionary as [String: Any]:
            return dictionary
        case let array as [Any]:
            return array
        case let data as Data:
            return parseJSON(data)
        case let string as String:
            let trimmed = string.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("{") || trimmed.hasPrefix("[") else { return nil }
            return parseJSON(Data(trimmed.utf8))
        default:
            return nil
        }
    }

    private static func parseJSON(_ data: Data) -> Any? {
        guard !data.isEmpty, data.count <= maxJSONBytes else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    /// A date stored the way Swift's default JSON coding writes one (seconds
    /// since 2001), as seconds since 1970, as ISO 8601 text, or as a plist date.
    static func date(_ value: Any?) -> Date? {
        if let date = value as? Date {
            return date
        }
        if let string = value as? String {
            return ISO8601DateFormatter().date(from: string)
        }
        guard let seconds = double(value) else { return nil }
        // Seconds since 2001 stay below this until 2040; seconds since 1970 passed it in 2008.
        return seconds > 1_230_000_000
            ? Date(timeIntervalSince1970: seconds)
            : Date(timeIntervalSinceReferenceDate: seconds)
    }
}
