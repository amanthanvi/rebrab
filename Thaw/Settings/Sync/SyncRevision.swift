//
//  SyncRevision.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CryptoKit
import Foundation

nonisolated enum SyncFailure: Error, Equatable {
    case offline, invalid, duplicate, changed, backup, partial, busy
}

nonisolated extension ProfileSyncSetup {
    func fingerprint() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try Data(SHA256.hash(data: encoder.encode(self)))
    }
}

/// One immutable file for each change. The random writer ID belongs only to this folder enrollment.
/// The counters say which edits the author saw, so wall-clock skew cannot discard an offline edit.
nonisolated struct SyncRevision: Codable, Equatable, Sendable {
    static let peerLimit = 32
    static let prefix = "Rebrab Sync "
    let version: Int
    let author: UUID
    let counters: [String: Int]
    let date: Date
    let setup: ProfileSyncSetup

    var sequence: Int { counters[author.uuidString] ?? 0 }
    var filename: String { Self.filename(author: author, sequence: sequence) }

    static func filename(author: UUID, sequence: Int) -> String {
        "\(prefix)\(author.uuidString) \(sequence).json"
    }

    static func next(author: UUID, setup: ProfileSyncSetup, after peers: [Self]) throws -> Self {
        var counters = [String: Int]()
        for peer in peers { counters.merge(peer.counters, uniquingKeysWith: max) }
        guard counters[author.uuidString, default: 0] < Int32.max else { throw SyncFailure.invalid }
        counters[author.uuidString, default: 0] += 1
        let revision = Self(version: 1, author: author, counters: counters, date: Date(), setup: setup)
        try revision.validate()
        return revision
    }

    func validate() throws {
        guard version == 1, sequence > 0, counters.count <= Self.peerLimit,
              counters.allSatisfy({ UUID(uuidString: $0.key)?.uuidString == $0.key && (1 ... Int(Int32.max)).contains($0.value) })
        else { throw SyncFailure.invalid }
        try setup.validate()
    }

    /// A concurrent edit stays current until someone publishes a reviewed choice that includes both histories.
    static func current(in peers: [Self]) -> [Self] {
        peers.filter { candidate in
            !peers.contains { other in
                other.counters != candidate.counters && other.includes(candidate.counters)
            }
        }
    }

    func includes(_ baseline: [String: Int]) -> Bool {
        baseline.allSatisfy { counters[$0.key, default: 0] >= $0.value }
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= ProfileImportPolicy.maxBytes else { throw SyncFailure.invalid }
        return data
    }

    func fingerprint() throws -> Data {
        try Data(SHA256.hash(data: encoded()))
    }

    static func read(_ data: Data) throws -> Self {
        guard data.count <= ProfileImportPolicy.maxBytes, let value = try? JSONDecoder().decode(Self.self, from: data)
        else { throw SyncFailure.invalid }
        try value.validate()
        // Reject unknown fields as well as lossy decodes. Only our versioned writer produces these documents.
        guard try value.encoded() == data else { throw SyncFailure.invalid }
        return value
    }
}
