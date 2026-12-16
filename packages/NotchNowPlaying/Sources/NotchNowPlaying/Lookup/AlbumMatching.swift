//
//  AlbumMatching.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

public extension AlbumQuery {
    /// Return the only exact release group, if eligible. A partial result cannot rule out
    /// ambiguity. MusicBrainz scores are relative to the best hit and give no such guarantee.
    func match(_ data: Data) -> UUID? {
        guard let page = try? JSONDecoder().decode(SearchPage.self, from: data),
              page.offset ?? 0 == 0, page.count <= 25, page.count == page.groups.count else { return nil }

        var found: UUID?
        for group in page.groups {
            let title = Self.title(group.title)
            guard Self.words(title.name) == album else { continue }
            guard !group.credits.isEmpty, group.credits.allSatisfy({ !$0.name.isEmpty }) else { return nil }
            let credit = group.credits.map { $0.name + ($0.joinphrase ?? "") }.joined()
            guard Self.words(Self.fold(credit)) == artist else { continue }

            // A second group is ambiguous even if its type would disqualify it on its own.
            guard found == nil || found == group.id,
                  group.primaryType == type, title.type == nil || title.type == type,
                  (group.secondaryTypes ?? []).isEmpty else { return nil }
            found = group.id
        }
        return found
    }
}

private nonisolated struct SearchPage: Decodable {
    let count: Int
    let offset: Int?
    let groups: [ReleaseGroup]

    enum CodingKeys: String, CodingKey {
        case count, offset
        case groups = "release-groups"
    }
}

private nonisolated struct ReleaseGroup: Decodable {
    let id: UUID
    let title: String
    let primaryType: String?
    let secondaryTypes: [String]?
    let credits: [ArtistCredit]

    enum CodingKeys: String, CodingKey {
        case id, title
        case primaryType = "primary-type"
        case secondaryTypes = "secondary-types"
        case credits = "artist-credit"
    }
}

private nonisolated struct ArtistCredit: Decodable {
    let name: String
    let joinphrase: String?
}
