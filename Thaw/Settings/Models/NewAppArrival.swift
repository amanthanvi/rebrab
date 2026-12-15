//
//  NewAppArrival.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What Rebrab does when an app adds its first icon (MB-SEC-041, MB-SEC-042).
nonisolated enum NewAppArrival: String, CaseIterable, Identifiable {
    /// The icon goes where the New Items marker is (MB-SEC-041).
    case marker
    /// The icon goes there too, and Rebrab asks which section the app's icons belong in (MB-SEC-042).
    case ask

    var id: String {
        rawValue
    }

    var localized: LocalizedStringResource {
        switch self {
        case .marker: "Put it where the New Items marker is"
        case .ask: "Ask me"
        }
    }

    var explanation: LocalizedStringResource {
        switch self {
        case .marker:
            "A new app's first icon goes to the New Items marker's section, and to the marker itself if you placed it in Layout."
        case .ask:
            "A new app's first icon goes to the New Items marker's section, and a dot on Rebrab's icon says it waits. Your next click on Rebrab's icon asks where the app's icons belong, and New icons waiting… in its menu asks again. A question no one answers lapses after a day. While Show Rebrab icon is off, nothing is asked."
        }
    }
}
