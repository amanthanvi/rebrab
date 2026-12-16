//
//  ProfileDisplaySet.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A complete snapshot of the connected displays. The names are only for Settings.
/// One display alone is different from a rule that follows its menu bar when others are present.
nonisolated struct ProfileDisplaySet: Codable, Hashable {
    struct Display: Codable, Hashable {
        let id: String
        let name: String?
    }

    let displays: [Display]

    var identifiers: Set<String> {
        Set(displays.map(\.id))
    }

    /// Reject a partial read instead of mistaking it for a smaller combination.
    init?(_ displays: [Display]) {
        guard !displays.isEmpty, displays.count <= ProfileSettingsBounds.displayLimit else { return nil }
        var byID = [String: Display]()
        for display in displays {
            let raw = display.id
            guard !raw.isEmpty, raw.utf8.count <= ProfileSettingsBounds.displayKeyLimit,
                  raw == raw.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            let id = UUID(uuidString: raw)?.uuidString ?? raw
            guard byID[id] == nil else { return nil }
            let name = display.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            byID[id] = Display(id: id, name: name == "" ? nil : name)
        }
        self.displays = byID.values.sorted { $0.id < $1.id }
    }

    var label: String {
        let names = displays.compactMap(\.name)
        guard names.count == displays.count else {
            if displays.count == 1 { return String(localized: "one display") }
            return String(localized: "\(displays.count) displays")
        }
        return names.joined(separator: " + ")
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let displays = try container.decode([Display].self)
        guard let set = Self(displays) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid display combination")
        }
        self = set
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(displays)
    }
}
