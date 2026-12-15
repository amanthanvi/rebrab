//
//  Truth.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What a condition says about the Mac right now. Unknown is not no: a Wi-Fi name that can't be
/// read without Location access doesn't say the Mac is elsewhere, so a trigger waiting on it
/// neither starts nor stops.
public enum Truth: Equatable, Sendable {
    case yes
    case no
    case unknown

    public init(_ value: Bool) {
        self = value ? .yes : .no
    }

    public var negated: Truth {
        switch self {
        case .yes: .no
        case .no: .yes
        case .unknown: .unknown
        }
    }

    /// No wins over unknown, which wins over yes: one false part settles an all-of.
    public static func all(_ parts: [Truth]) -> Truth {
        if parts.contains(.no) { return .no }
        return parts.contains(.unknown) ? .unknown : .yes
    }

    /// Yes wins over unknown, which wins over no: one true part settles an any-of.
    public static func any(_ parts: [Truth]) -> Truth {
        if parts.contains(.yes) { return .yes }
        return parts.contains(.unknown) ? .unknown : .no
    }
}
