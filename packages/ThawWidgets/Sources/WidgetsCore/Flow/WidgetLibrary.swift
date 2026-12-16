//
//  WidgetLibrary.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension WidgetDefinition {
    /// A connection names a step by ID and a launch request names an entry anywhere
    /// in its widget. Ambiguous IDs must never select one of two different actions.
    var hasDistinctIDs: Bool {
        var steps = Set<String>()
        var entries = Set<String>()
        for node in nodes {
            guard !node.id.isEmpty, steps.insert(node.id).inserted else { return false }
            if case let .menu(menu) = node.kind,
               !menu.entries.allSatisfy({ !$0.id.isEmpty && entries.insert($0.id).inserted }) { return false }
        }
        return true
    }
}

/// Every widget the user made, as saved.
struct WidgetLibrary: Equatable, Sendable {
    /// The format of the file itself.
    static let currentVersion = 1

    var widgets: [WidgetDefinition] = []
    /// Entries with conflicting IDs or a format this version can't read. They are written back as they were,
    /// so opening an older Rebrab never destroys a widget.
    var unreadable: [JSONValue] = []
    /// Set when the saved library is from a later format, or can't be read at all. It is then shown
    /// as far as it can be, and never saved over.
    var readOnlyReason: ReadOnlyReason?

    enum ReadOnlyReason: Equatable, Sendable {
        case newerFormat(Int)
        case unreadable

        var message: String {
            switch self {
            case .newerFormat: String(localized: "These widgets were saved by a newer version of Rebrab. They are shown as far as this version can read them and can’t be changed here, so nothing is lost.")
            case .unreadable: String(localized: "The saved widgets can’t be read. They are left as they are and can’t be changed here, so nothing is lost.")
            }
        }
    }

    var isReadOnly: Bool {
        readOnlyReason != nil
    }

    /// Reads the saved bytes. A file of a later format or one that can't be read gives a read-only
    /// library, so a save can never overwrite what this version doesn't understand.
    static func decode(_ data: Data) -> WidgetLibrary {
        guard let file = try? JSONDecoder().decode(File.self, from: data) else {
            return WidgetLibrary(readOnlyReason: .unreadable)
        }
        var library = WidgetLibrary()
        if file.version > currentVersion {
            library.readOnlyReason = .newerFormat(file.version)
        }
        let conflicts = duplicateIDs(in: file.widgets)
        for entry in file.widgets {
            if isFromNewerFormat(entry) {
                library.unreadable.append(entry)
            } else if let data = try? JSONEncoder().encode(entry),
                      let widget = try? JSONDecoder().decode(WidgetDefinition.self, from: data),
                      !conflicts.contains(widget.id), widget.hasDistinctIDs
            {
                library.widgets.append(widget)
            } else {
                library.unreadable.append(entry)
            }
        }
        return library
    }

    /// Check the raw records first, so even a newer format can't share a status item
    /// or action target with a widget that this version would otherwise load.
    private static func duplicateIDs(in entries: [JSONValue]) -> Set<UUID> {
        var seen = Set<UUID>()
        var duplicates = Set<UUID>()
        for entry in entries {
            guard case let .object(fields) = entry, case let .string(raw)? = fields["id"],
                  let id = UUID(uuidString: raw) else { continue }
            if !seen.insert(id).inserted { duplicates.insert(id) }
        }
        return duplicates
    }

    /// Whether the entry says it is of a later format. A version that isn't a plain whole number
    /// (a huge or fractional one) counts as later, never as something to convert.
    private static func isFromNewerFormat(_ entry: JSONValue) -> Bool {
        guard case let .object(fields) = entry, case let .number(version)? = fields["version"] else { return false }
        guard version.isFinite, version >= 0, version <= Double(Int32.max), version == version.rounded() else { return true }
        return Int(version) > WidgetDefinition.currentVersion
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let entries = try widgets.map { try JSONValue(encoding: $0) } + unreadable
        return try encoder.encode(File(version: Self.currentVersion, widgets: entries))
    }

    private struct File: Codable {
        var version: Int
        var widgets: [JSONValue]
    }
}
