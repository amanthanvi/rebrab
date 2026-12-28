//
//  ThawBarContents.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What the Rebrab Bar lists on a display (MB-SB-011): Hidden's items, or Hidden's and then the Visible items a click on
/// the bar reaches now. It applies to the Hidden bar of a display whose Bar is on; Always Hidden's bar and a folder's list
/// what they always did. "Always Hidden only" stays `useThawBarForAlwaysHidden`.
nonisolated enum ThawBarContents: String, CaseIterable, Codable, Identifiable {
    case hidden
    case hiddenAndVisible

    var id: String {
        rawValue
    }

    var localized: LocalizedStringResource {
        switch self {
        case .hidden: "Hidden"
        case .hiddenAndVisible: "Hidden and Visible"
        }
    }

    /// The contents a display's Bar lists: its choice while the Bar is on there, and Hidden only when the Bar opens for
    /// another reason (the pointer shortcut, Layout's automatic hiding), which the choice doesn't speak for.
    static func effective(_ chosen: ThawBarContents, useThawBar: Bool) -> ThawBarContents {
        useThawBar ? chosen : .hidden
    }

    /// Whether the contents picker is enabled: only while the Bar is on, where it takes effect. It is drawn either way, so its
    /// Search result lands on it.
    static func offersPicker(useThawBar: Bool) -> Bool {
        useThawBar
    }

    /// The contents a stored value names; one this build doesn't know reads as Hidden, so it never costs a display its other
    /// settings.
    static func reading(_ raw: String?) -> ThawBarContents {
        raw.flatMap(ThawBarContents.init(rawValue:)) ?? .hidden
    }
}
