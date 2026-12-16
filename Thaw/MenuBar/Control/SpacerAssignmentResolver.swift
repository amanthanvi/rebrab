//
//  SpacerAssignmentResolver.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// Resolves the spacer assignments in one explicit commit. The authored section map wins over order entries.
nonisolated struct SpacerAssignmentResolver {
    static var notice: String { String(localized: "Rebrab matched earlier spacer names to their saved positions.") }

    enum Origin: Sendable {
        case layout
        case profile(sectionMap: [String: String], input: Input)
    }

    enum Input: Sendable {
        case local
        case imported
        case backup(knownIDs: Set<UUID>)
        case snapshot([MenuBarSpacer], imported: Bool)

        var descriptors: [MenuBarSpacer]? {
            if case let .snapshot(list, _) = self { return list }
            return nil
        }

        @MainActor
        func allowsCommit(to manager: MenuBarSpacerManager?) -> Bool {
            guard case let .snapshot(list, imported) = self else { return true }
            guard manager?.canEdit == true, Set(list.map(\.id)).count == list.count, (try? JSONEncoder().encode(list)) != nil else { return false }
            return !imported || MenuBarSpacer.validForImport(list)
        }

        var resolver: SpacerAssignmentResolver {
            switch self {
            case .local: .init(knownIDs: MenuBarSpacerIdentity.storedIDs(), permitsSavedAliases: false)
            case .imported: .init(knownIDs: MenuBarSpacerIdentity.storedIDs(), permitsSavedAliases: true)
            case let .snapshot(list, imported): .init(knownIDs: Set(list.map(\.id)), permitsSavedAliases: imported)
            case let .backup(knownIDs): .init(knownIDs: knownIDs, permitsSavedAliases: true)
            }
        }
    }

    var knownIDs: Set<UUID>
    var permitsSavedAliases: Bool

    struct Result: Sendable {
        var record: SectionLayoutRecord
        var corrected: Set<UUID> = []
        /// Withdrawn status items have no physical seat to write until they are revealed.
        var concealed: Set<UUID> = []
        var removed: Set<String> = []
        var correctedInLiveRecord: Set<UUID> = []
        var onlyCorrectedSpacers = false

        func changesArrangement(from before: SectionLayoutRecord) -> Bool {
            record.assignment != before.assignment || (record.departed ?? [:]) != (before.departed ?? [:])
                || MenuBarSectionName.allCases.contains { record.members(of: $0) != before.members(of: $0) }
        }

        func allowedMoves(_ moved: Set<String>) -> Set<String> {
            moved.subtracting(removed).filter { MenuBarSpacerIdentity.currentID(for: $0, knownIDs: concealed) == nil }
        }
    }

    func resolve(_ proposed: SectionLayoutRecord, sectionMap: [String: String] = [:]) -> Result {
        var result = Result(record: proposed)
        let keys = Set(proposed.assignment.keys).union(proposed.order.values.joined()).union((proposed.departed ?? [:]).keys)
        let matches = keys.sorted().compactMap { key in id(for: key).map { ($0, key) } }
        let aliases = Dictionary(grouping: matches, by: \.0).mapValues { $0.map(\.1) }
        let explicit = Dictionary(sectionMap.sorted(by: { $0.key < $1.key }).compactMap { key, section in
            MenuBarSectionName(rawValue: section).map { (SectionLayoutRecord.key(key), $0) }
        }, uniquingKeysWith: { first, _ in first })

        for (id, keys) in aliases {
            let current = MenuBarSpacer.identifier(for: id)
            let preferred = ([current] + keys).first { explicit[$0] != nil && proposed.assignment[$0] != nil }
                ?? ([current] + keys).first { proposed.assignment[$0] != nil }
            if let preferred, proposed.assignment[preferred] != .visible { result.concealed.insert(id) }
            let obsolete = Set(keys).subtracting([current])
            guard !obsolete.isEmpty else { continue }
            result.record.unifySpacerKeys(obsolete, preferred: preferred, current: current)
            result.removed.formUnion(obsolete)
            result.corrected.insert(id)
        }
        return result
    }

    private func id(for key: String) -> UUID? {
        permitsSavedAliases ? MenuBarSpacerIdentity.savedID(for: key, knownIDs: knownIDs) : MenuBarSpacerIdentity.currentID(for: key, knownIDs: knownIDs)
    }
}
