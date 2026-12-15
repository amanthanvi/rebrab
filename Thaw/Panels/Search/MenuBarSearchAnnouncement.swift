//
//  MenuBarSearchAnnouncement.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// What VoiceOver hears in search. The highlight moves without focus, so
/// nothing would be read otherwise.
enum MenuBarSearchAnnouncement {
    /// The row's name, and its section when it has one.
    @MainActor
    static func row(_ result: MenuBarSearchResult) -> String {
        // Only apps that share a title have a folder subtitle. Read it instead of the generic group.
        let folder = result.command?.group == .apps ? result.command?.subtitle : nil
        guard let context = folder ?? result.location ?? result.section else { return result.title }
        return String(localized: "\(result.title), \(context)", comment: "VoiceOver names the result and its section, command group or app folder.")
    }

    /// The match count and the first match, in one message so they don't interrupt each other.
    @MainActor
    static func results(_ results: [MenuBarSearchResult]) -> String {
        let count = String(AttributedString(localized: "^[\(results.count) result](inflect: true)").characters)
        guard let first = results.first else {
            return count
        }
        return "\(count). \(row(first))"
    }
}
