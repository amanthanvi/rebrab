//
//  Bartender7ImportReport.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What a Bartender 7 import carried over and what it left behind, and why.
///
/// Subjects name Bartender's setting keys, presets and items. They never hold
/// a setting's value, so the report can be shown or logged without exposing
/// locations, calendars, networks or clipboard contents.
nonisolated struct Bartender7ImportReport: Equatable {
    nonisolated enum Area: String, CaseIterable {
        case layout
        case presets
        case groups
        case spacers
        case triggers
        case hotkeys
        case behavior
        case bartenderBar
        case styling
        case topShelf
        case widgets
        case compatibility
        case other
    }

    nonisolated enum Outcome: Equatable {
        case imported(note: LocalizedStringResource?)
        case notImported(reason: Bartender7ImportReason)

        /// The sheet uses the same resource for the visible detail and its VoiceOver value.
        var detail: LocalizedStringResource? {
            switch self {
            case let .imported(note): note
            case let .notImported(reason): reason.localized
            }
        }

        var isImported: Bool {
            if case .imported = self { true } else { false }
        }
    }

    /// Source keys and names are verbatim. Generated descriptions have a
    /// separate caption so lookup and conflict resolution never use a translation.
    nonisolated struct Subject: Equatable {
        let id: String
        let caption: LocalizedStringResource?

        var displayName: String {
            caption.map { String(localized: $0) } ?? id
        }

        /// Only for fixed captions. An interpolated caption needs its own ID
        /// because its catalog key contains placeholders instead of values.
        static func literal(_ caption: LocalizedStringResource) -> Self {
            Self(id: caption.key, caption: caption)
        }

        static func moreSettings(_ count: Int) -> Self {
            Self(id: "\(count) more settings", caption: "\(count) more settings")
        }

        static func automaticDisplay(_ name: String) -> Self {
            Self(id: "\(name): automatic display", caption: "\(name): automatic display")
        }

        static func applyShortcut(_ name: String) -> Self {
            Self(id: "\(name): apply shortcut", caption: "\(name): apply shortcut")
        }
    }

    nonisolated struct Entry: Equatable {
        let area: Area
        let title: Subject
        var subject: String { title.id }
        let outcome: Outcome
        /// A binding outside the profile content takes effect at import time.
        var activation: Activation?
    }

    nonisolated enum Activation {
        case association
        case applyShortcut
    }

    private(set) var entries: [Entry] = []

    mutating func importedDisplaySet(for name: String) {
        imported(
            .presets,
            .init(id: "\(name): automatic displays", caption: "\(name): automatic displays"),
            note: "Switches when exactly these displays are connected. Any profile using the same combination loses that assignment.",
            activation: .association
        )
    }

    mutating func imported(_ area: Area, _ subject: String, note: LocalizedStringResource? = nil, activation: Activation? = nil) {
        imported(area, Subject(id: subject, caption: nil), note: note, activation: activation)
    }

    mutating func imported(_ area: Area, _ title: Subject, note: LocalizedStringResource? = nil, activation: Activation? = nil) {
        entries.append(Entry(area: area, title: title, outcome: .imported(note: note), activation: activation))
    }

    mutating func notImported(_ area: Area, _ subject: String, reason: Bartender7ImportReason) {
        notImported(area, Subject(id: subject, caption: nil), reason: reason)
    }

    mutating func notImported(_ area: Area, _ title: Subject, reason: Bartender7ImportReason) {
        entries.append(Entry(area: area, title: title, outcome: .notImported(reason: reason)))
    }

    mutating func append(contentsOf other: Self) {
        entries.append(contentsOf: other.entries)
    }

    /// Turns the imported entries that match into not-imported ones, for what an
    /// importer read but the import does not write.
    mutating func markNotApplied(where matches: (Entry) -> Bool, reason: Bartender7ImportReason) {
        entries = entries.map { entry in
            guard entry.outcome.isImported, matches(entry) else { return entry }
            return Entry(area: entry.area, title: entry.title, outcome: .notImported(reason: reason))
        }
    }

    func entries(in area: Area) -> [Entry] {
        entries.filter { $0.area == area }
    }

    /// The first entry for a subject, which is how tests and the preview look one up.
    func outcome(for subject: String) -> Outcome? {
        entries.first { $0.subject == subject }?.outcome
    }

    var importedCount: Int {
        entries.count(where: \.outcome.isImported)
    }

    var notImportedCount: Int {
        entries.count - importedCount
    }
}

extension ProfileApplyShortcuts.Refusal {
    nonisolated var reason: Bartender7ImportReason {
        self == .unreadable ? .shortcutUnreadable : .shortcutTaken
    }
}
