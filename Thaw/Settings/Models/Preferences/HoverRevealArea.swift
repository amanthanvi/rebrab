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

    /// A stored value this build doesn't know reads as no choice, so it never costs a profile its other settings.
    static func reading(_ raw: String?) -> HoverRevealArea? {
        raw.flatMap(HoverRevealArea.init(rawValue:))
    }
}
