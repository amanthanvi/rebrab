//
//  NativeOverflowReading.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics

/// What one look at a display's menu bar strip found of the system's own
/// overflow chevron.
///
/// Three answers rather than a list of frames, because a strip that was swept
/// and holds no chevron must not be confused with one the sweep never
/// finished reading: only the first may retire a remembered chevron.
public enum NativeOverflowReading: Equatable, Sendable {
    /// The chevron frames found, in display coordinates.
    case present([CGRect])
    /// The strip was read in full and holds no chevron.
    case absent
    /// The strip could not be read in full, so nothing is known.
    case unavailable
}
