//
//  DisplayProfileResolution.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// Focus and Space profiles take precedence. A display rule switches once on arrival,
/// so a manual choice survives a new resolution, arrangement or display name.
nonisolated enum DisplayProfileResolution {
    struct Situation: Equatable {
        var displayUUID: String?
        var previousDisplayUUID: String?
        var connectedUUIDs: Set<String>?
        var previousConnectedUUIDs: Set<String>?
        var activeSpaceKey: String?
        var focusFilterActive = false
        var activeProfileID: UUID?
    }

    enum Binding: Equatable {
        case owner(String)
        case exact(Set<String>)

        /// In-memory episode identity only. The display names and identifiers stay out of log messages.
        var condition: String {
            switch self {
            case let .owner(id): id
            case let .exact(ids): "set:" + ids.sorted().map { "\($0.utf8.count):\($0)" }.joined()
            }
        }
    }

    struct Match: Equatable {
        let id: UUID
        let binding: Binding
    }

    /// Used at launch and again before applying. A partial reading cannot rule out a match
    /// for a combination, so it cannot safely choose a lower-priority display rule either.
    static func match(displayUUID: String?, connectedUUIDs: Set<String>?, profiles: [ProfileMetadata]) -> Match? {
        guard let displayUUID, connectedUUIDs?.contains(displayUUID) != false else { return nil }
        if profiles.contains(where: { $0.associatedDisplaySet != nil }) {
            guard let connectedUUIDs else { return nil }
            let exact = profiles.filter { $0.associatedDisplaySet?.identifiers == connectedUUIDs }
            if !exact.isEmpty {
                return unique(exact, in: profiles, binding: .exact(connectedUUIDs))
            }
        }
        return unique(profiles.filter { $0.associatedDisplayUUID == displayUUID }, in: profiles, binding: .owner(displayUUID))
    }

    private static func unique(_ matches: [ProfileMetadata], in profiles: [ProfileMetadata], binding: Binding) -> Match? {
        guard matches.count == 1, let id = matches.first?.id, profiles.filter({ $0.id == id }).count == 1 else { return nil }
        return Match(id: id, binding: binding)
    }

    /// Moving the active menu bar between members of the same combination is not a new arrival.
    /// Leaving a bound combination can bring back the owning display's rule even if the bar stayed put.
    static func resolve(_ situation: Situation, profiles: [ProfileMetadata]) -> Match? {
        guard !situation.focusFilterActive,
              let match = match(displayUUID: situation.displayUUID, connectedUUIDs: situation.connectedUUIDs, profiles: profiles),
              match.id != situation.activeProfileID else { return nil }
        if let spaceKey = situation.activeSpaceKey, profiles.contains(where: { $0.associatedSpaceKey == spaceKey }) {
            return nil
        }
        switch match.binding {
        case let .exact(ids):
            return ids != situation.previousConnectedUUIDs ? match : nil
        case .owner:
            if situation.displayUUID != situation.previousDisplayUUID { return match }
            guard let previous = situation.previousConnectedUUIDs, previous != situation.connectedUUIDs,
                  profiles.contains(where: { $0.associatedDisplaySet?.identifiers == previous }) else { return nil }
            return match
        }
    }
}
