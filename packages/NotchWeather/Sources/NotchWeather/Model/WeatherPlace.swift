//
//  WeatherPlace.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A point on Earth, always rounded to 2 decimal places (about a kilometre) when it is made, so a finer position can't be
/// stored, shown or sent in a request. Rounding happens in the initializer: there is no way to hold an unrounded one.
public struct WeatherCoordinate: Equatable, Hashable, Codable, Sendable {
    public let latitude: Double
    public let longitude: Double

    /// Nil for a position that isn't on Earth: not finite, or outside ±90 latitude and ±180 longitude.
    public init?(latitude: Double, longitude: Double) {
        guard latitude.isFinite, longitude.isFinite, abs(latitude) <= 90, abs(longitude) <= 180 else { return nil }
        self.latitude = Self.rounded(latitude)
        self.longitude = Self.rounded(longitude)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let latitude = try container.decode(Double.self, forKey: .latitude)
        let longitude = try container.decode(Double.self, forKey: .longitude)
        guard let coordinate = WeatherCoordinate(latitude: latitude, longitude: longitude) else {
            throw DecodingError.dataCorruptedError(forKey: .latitude, in: container, debugDescription: "Not a position on Earth")
        }
        self = coordinate
    }

    /// Two decimal places, with no negative zero.
    static func rounded(_ value: Double) -> Double {
        let rounded = (value * 100).rounded() / 100
        return rounded == 0 ? 0 : rounded
    }

    /// The value as it goes into a request: always two decimals.
    var latitudeQuery: String { String(format: "%.2f", latitude) }
    var longitudeQuery: String { String(format: "%.2f", longitude) }
}

/// A place the weather is read for: a name to show and a rounded position. Nothing finer is kept.
public struct WeatherPlace: Equatable, Hashable, Codable, Sendable, Identifiable {
    public var name: String
    /// The region and country, to tell two cities of one name apart.
    public var detail: String
    public var coordinate: WeatherCoordinate
    /// Whether this is the device's position (the optional "Use my location") rather than a searched city.
    public var isCurrentLocation: Bool
    /// When the device's position was read, for a current location: it is a snapshot, not followed.
    public var setAt: Date?

    /// Unique per place: two cities can share a rounded position (or a name), so the name and detail are part of it.
    public var id: String { "\(name)|\(detail)|\(coordinate.latitudeQuery),\(coordinate.longitudeQuery)|\(isCurrentLocation)" }

    public init(name: String, detail: String = "", coordinate: WeatherCoordinate, isCurrentLocation: Bool = false, setAt: Date? = nil) {
        self.name = name
        self.detail = detail
        self.coordinate = coordinate
        self.isCurrentLocation = isCurrentLocation
        self.setAt = setAt
    }

    /// The name with its region, or "My location, set <date>" for the device's position, which says it is a snapshot.
    public var displayName: String {
        if isCurrentLocation {
            guard let setAt else { return String(localized: "My location") }
            return String(localized: "My location, set \(setAt.formatted(date: .abbreviated, time: .omitted))")
        }
        return detail.isEmpty ? name : "\(name), \(detail)"
    }
}

/// Which of the two places is showing (NS-WX-003).
public enum WeatherSlot: String, CaseIterable, Codable, Sendable, Identifiable {
    case home
    case away

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .home: String(localized: "Home")
        case .away: String(localized: "Away")
        }
    }
}
