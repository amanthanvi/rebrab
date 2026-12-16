//
//  UpdateRelease.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

nonisolated enum UpdateChannel: String, Sendable {
    case stableOnly = "stable"
    case includingPreviews = "preview"
}

nonisolated enum UpdateFailure: Error, Equatable {
    case metadata
    case download
    case verification
    case detach
    case save
}

/// Accept only the version forms Rebrab can publish in a tag, file name and signed bundle.
nonisolated struct UpdateVersion: Comparable, Sendable {
    let text: String
    private let parts: [Int]

    init?(_ text: String) {
        guard text.utf8.count <= 64,
              let match = text.wholeMatch(of: /(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-(alpha|beta|rc)\.(0|[1-9][0-9]*))?/),
              let major = Int(match.1), let minor = Int(match.2), let patch = Int(match.3),
              let number = Int(match.5 ?? "0")
        else { return nil }
        let rank = ["alpha", "beta", "rc"].firstIndex(of: String(match.4 ?? "")) ?? 3
        self.text = text
        parts = [major, minor, patch, rank, number]
    }

    var isPreview: Bool { text.contains("-") }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.parts.lexicographicallyPrecedes(rhs.parts)
    }
}

/// Only the selected release can produce a download address. Metadata must corroborate the
/// address we construct locally and name exactly one uploaded image with a SHA-256 digest.
nonisolated struct UpdateRelease: Equatable, Sendable {
    let version: String
    let notes: String
    let page: URL
    let fileName: String
    let download: URL
    let size: Int
    let digest: String

    private struct Asset: Decodable {
        let name: String
        let browser_download_url: String
        let state: String
        let size: Int
        let digest: String?
    }

    private struct Record: Decodable {
        let draft: Bool
        let prerelease: Bool
        let tag_name: String
        let body: String?
        let assets: [Asset]

        func candidate(for channel: UpdateChannel) -> UpdateVersion? {
            guard !draft, tag_name.hasPrefix("v"),
                  let version = UpdateVersion(String(tag_name.dropFirst())),
                  channel == .includingPreviews || (!prerelease && !version.isPreview)
            else { return nil }
            return version
        }
    }

    static func latest(in data: Data, installed: String, channel: UpdateChannel) throws -> Self? {
        guard let current = UpdateVersion(installed),
              let records = try? JSONDecoder().decode([Record].self, from: data)
        else { throw UpdateFailure.metadata }
        let candidates = records.compactMap { record in
            record.candidate(for: channel).map { ($0, record) }
        }
        guard let (version, record) = candidates.max(by: { $0.0 < $1.0 }), version > current else { return nil }
        guard candidates.count(where: { $0.0 == version }) == 1 else { throw UpdateFailure.metadata }
        return try Self(version: version.text, record: record)
    }

    private init(version: String, record: Record) throws {
        let base = "https://github.com/amanthanvi/rebrab/releases"
        let name = "Rebrab-\(version).dmg"
        let images = record.assets.filter { $0.name == name }
        guard let page = URL(string: "\(base)/tag/v\(version)"),
              let download = URL(string: "\(base)/download/v\(version)/\(name)"),
              images.count == 1, let image = images.first,
              image.state == "uploaded", image.browser_download_url == download.absoluteString,
              (1 ... 128 * 1024 * 1024).contains(image.size),
              let digest = image.digest?.wholeMatch(of: /sha256:([a-f0-9]{64})/)
        else { throw UpdateFailure.metadata }
        self.version = version
        notes = String((record.body ?? "").prefix(32768))
        self.page = page
        fileName = name
        self.download = download
        size = image.size
        self.digest = String(digest.1)
    }
}
