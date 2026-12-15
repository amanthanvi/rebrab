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
    static var notice: String { String(localized: "Spacers were kept in Visible.") }

    enum Origin: Sendable {
        case layout
        case profile(sectionMap: [String: String], input: Input)
    }

    enum Input: Sendable {
        case local
        case imported
        case backup(knownIDs: Set<UUID>)

        var resolver: SpacerAssignmentResolver {
            switch self {
            case .local: .init(knownIDs: MenuBarSpacerIdentity.storedIDs(), permitsSavedAliases: false)
            case .imported: .init(knownIDs: MenuBarSpacerIdentity.storedIDs(), permitsSavedAliases: true)
            case let .backup(knownIDs): .init(knownIDs: knownIDs, permitsSavedAliases: true)
            }
        }
    }

    var knownIDs: Set<UUID>
    var permitsSavedAliases: Bool

    struct Result: Sendable {
        var record: SectionLayoutRecord
        var corrected: Set<UUID> = []
        var removed: Set<String> = []
        var correctedInLiveRecord: Set<UUID> = []
        var onlyCorrectedSpacers = false

        func changesArrangement(from before: SectionLayoutRecord) -> Bool {
            record.assignment != before.assignment || (record.departed ?? [:]) != (before.departed ?? [:])
                || MenuBarSectionName.allCases.contains { record.members(of: $0) != before.members(of: $0) }
        }

        func allowedMoves(_ moved: Set<String>) -> Set<String> {
            moved.subtracting(removed).filter { MenuBarSpacerIdentity.currentID(for: $0, knownIDs: corrected) == nil }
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
            let concealed = Set(keys.filter { key in
                proposed.assignment[key].map { $0 != .visible } == true
                    || proposed.members(of: .hidden).contains(key) || proposed.members(of: .alwaysHidden).contains(key)
                    || (proposed.assignment[key] == nil && hasConcealedReturnSlot(for: key, in: proposed))
            })
            guard !concealed.isEmpty || keys.count > 1 else { continue }
            let visible = visibleAlias(keys, explicit: explicit, proposed: proposed)
            result.record.stripSpacerAliases(Set(keys), keepingVisible: visible)
            result.removed.formUnion(keys.filter { $0 != visible })
            if !concealed.isEmpty { result.corrected.insert(id) }
        }
        return result
    }

    private func hasConcealedReturnSlot(for key: String, in record: SectionLayoutRecord) -> Bool {
        record.departed?[key]?[.hidden] != nil || record.departed?[key]?[.alwaysHidden] != nil
    }

    private func id(for key: String) -> UUID? {
        permitsSavedAliases ? MenuBarSpacerIdentity.savedID(for: key, knownIDs: knownIDs) : MenuBarSpacerIdentity.currentID(for: key, knownIDs: knownIDs)
    }

    private func visibleAlias(_ keys: [String], explicit: [String: MenuBarSectionName], proposed: SectionLayoutRecord) -> String? {
        let current = keys.first { MenuBarSpacerIdentity.currentID(for: $0, knownIDs: knownIDs) != nil }
        let ordered = current.map { current in [current] + keys.filter { $0 != current } } ?? keys
        if let key = ordered.first(where: { explicit[$0] != nil }) {
            return explicit[key] == .visible && proposed.assignment[key] == .visible ? key : nil
        }
        return proposed.members(of: .visible).first { keys.contains($0) && proposed.assignment[$0] == .visible }
    }
}
