//
//  MoonPhase.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The moon's phase and how much of it is lit (NS-WX-014), worked out on this Mac from the mean synodic month, so it needs no
/// request. The mean month drifts from the true one by under a day, which is far finer than a notch needs.
public struct MoonPhase: Equatable, Sendable {
    public enum Name: String, Sendable {
        case newMoon = "New moon"
        case waxingCrescent = "Waxing crescent"
        case firstQuarter = "First quarter"
        case waxingGibbous = "Waxing gibbous"
        case fullMoon = "Full moon"
        case waningGibbous = "Waning gibbous"
        case lastQuarter = "Last quarter"
        case waningCrescent = "Waning crescent"

        public var title: String {
            switch self {
            case .newMoon: String(localized: "New moon")
            case .waxingCrescent: String(localized: "Waxing crescent")
            case .firstQuarter: String(localized: "First quarter")
            case .waxingGibbous: String(localized: "Waxing gibbous")
            case .fullMoon: String(localized: "Full moon")
            case .waningGibbous: String(localized: "Waning gibbous")
            case .lastQuarter: String(localized: "Last quarter")
            case .waningCrescent: String(localized: "Waning crescent")
            }
        }

        public var symbol: String {
            switch self {
            case .newMoon: "moonphase.new.moon"
            case .waxingCrescent: "moonphase.waxing.crescent"
            case .firstQuarter: "moonphase.first.quarter"
            case .waxingGibbous: "moonphase.waxing.gibbous"
            case .fullMoon: "moonphase.full.moon"
            case .waningGibbous: "moonphase.waning.gibbous"
            case .lastQuarter: "moonphase.last.quarter"
            case .waningCrescent: "moonphase.waning.crescent"
            }
        }
    }

    /// The mean length of a lunation, in days.
    static let synodicMonth = 29.530588853
    /// A new moon: 2000-01-06 18:14 UTC.
    static let referenceNewMoon = Date(timeIntervalSince1970: 947_182_440)

    /// Days since the new moon, from 0 up to the synodic month.
    public let age: Double
    /// The lit fraction of the disc, from 0 (new) to 1 (full).
    public let illumination: Double
    public let name: Name

    public init(at date: Date) {
        let days = date.timeIntervalSince(Self.referenceNewMoon) / 86400
        var age = days.truncatingRemainder(dividingBy: Self.synodicMonth)
        if age < 0 { age += Self.synodicMonth }
        self.age = age
        illumination = (1 - cos(2 * .pi * age / Self.synodicMonth)) / 2
        // Eight equal phases, centred on new, first quarter, full and last quarter.
        let index = Int(((age / Self.synodicMonth) * 8 + 0.5).rounded(.down)) % 8
        name = [Name.newMoon, .waxingCrescent, .firstQuarter, .waxingGibbous, .fullMoon, .waningGibbous, .lastQuarter, .waningCrescent][index]
    }
}
