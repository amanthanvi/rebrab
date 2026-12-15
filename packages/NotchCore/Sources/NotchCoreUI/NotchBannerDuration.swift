//
//  NotchBannerDuration.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// How long a module's banner shows (NS-SURF-026). Each module keeps its own choice, for
/// each banner it shows, from this one list, so every banner's setting reads the same.
public enum NotchBannerDuration {
    /// The lengths a banner's setting offers, in seconds. A banner shorter than 3 s is too
    /// short to read.
    public static let choices: [TimeInterval] = [3, 5, 10, 20, 30, 60]

    /// The longest a HUD may show (S10 plan §5).
    public static let longestHUD: TimeInterval = 5

    /// The lengths the volume and brightness HUDs' settings offer (S10): 1 s, as Bartender's
    /// are, up to `longestHUD`.
    public static let hudChoices: [TimeInterval] = [1, 3, 5]

    /// The lengths the Agents module's banners offer (S9 plan §7.3; NS-SURF-026): an agent
    /// finishing or waiting for you can be worth longer than other banners, up to 10 minutes.
    public static let agentChoices: [TimeInterval] = [15, 30, 60, 120, 300, 600]

    /// A stored length if it is one of `among`, else `fallback`: a hand-edited or malformed
    /// value never makes a banner stay for an hour or vanish at once, nor a HUD stay longer
    /// than `longestHUD`. A banner passes `choices` (the default), a HUD `hudChoices`, and an
    /// agent banner `agentChoices`.
    public static func valid(_ stored: Any?, fallback: TimeInterval, among allowed: [TimeInterval] = choices) -> TimeInterval {
        guard let seconds = (stored as? NSNumber)?.doubleValue, allowed.contains(seconds) else { return fallback }
        return seconds
    }

    /// A choice in words: whole minutes from a minute up ("1 minute", "10 minutes"), seconds
    /// otherwise ("1 second", "30 seconds").
    public static func label(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds)
        if whole >= 60, whole % 60 == 0 {
            let minutes = whole / 60
            return minutes == 1 ? String(localized: "1 minute") : String(localized: "\(minutes) minutes")
        }
        return whole == 1 ? String(localized: "1 second") : String(localized: "\(whole) seconds")
    }
}
