//
//  HoverRevealArea.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Where resting the pointer shows hidden items, while hover is on.
nonisolated enum HoverRevealArea: String, CaseIterable, Codable, Identifiable {
    /// Rebrab's icon alone.
    case icon
    /// The icon, or any empty part of the menu bar.
    case menuBar

    var id: String {
        rawValue
    }

    var localized: LocalizedStringResource {
        switch self {
        case .icon: "Rebrab icon"
        case .menuBar: "Icon or empty menu bar space"
        }
    }

    /// Without the icon there is nothing to rest on, so the empty menu bar stands in for it.
    func includesEmptySpace(showsIcon: Bool) -> Bool {
        self == .menuBar || !showsIcon
    }

    /// The area a saved profile or backup carries, or nil to leave the current one alone. A file from before the choice
    /// has none; if hover was on in it, hover answered to the whole menu bar. A value this build doesn't know is no
    /// choice, so it never costs the file its other settings.
    static func saved(_ raw: String?, hoverIsOn: Bool) -> HoverRevealArea? {
        guard let raw else { return hoverIsOn ? .menuBar : nil }
        return HoverRevealArea(rawValue: raw)
    }
}
