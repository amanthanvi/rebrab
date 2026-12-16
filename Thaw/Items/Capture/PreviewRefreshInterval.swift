//
//  PreviewRefreshInterval.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Existing profiles and links store seconds, including 0 for off and 0.25 for the adaptive default.
nonisolated enum PreviewRefreshInterval {
    static let minimumMilliseconds = 2500

    /// Reject invalid stored numbers before converting to Int. Links accept up to five seconds.
    static func milliseconds(for seconds: TimeInterval) -> Int? {
        guard seconds > 0, seconds <= 5 else { return nil }
        return max(minimumMilliseconds, Int(seconds * 1000))
    }

    /// Values below the capture floor all use adaptive timing. Opening the picker never rewrites a profile's value.
    static func selection(for seconds: TimeInterval) -> TimeInterval {
        guard let milliseconds = milliseconds(for: seconds) else { return 0 }
        return milliseconds == minimumMilliseconds ? Defaults.DefaultValue.iconRefreshInterval : seconds
    }

    static func options(including selection: TimeInterval) -> [TimeInterval] {
        let choices = [0, Defaults.DefaultValue.iconRefreshInterval, 3, 4, 5]
        return choices.contains(selection) ? choices : (choices + [selection]).sorted()
    }
}
