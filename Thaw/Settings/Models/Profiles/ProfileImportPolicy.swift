//
//  ProfileImportPolicy.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// What an imported profile may bring with it. A file can come from anyone, so it can't switch on
/// anything that runs code or restarts apps unasked, and it can't be big enough to stall Thaw.
enum ProfileImportPolicy {
    /// The most profiles one file may hold.
    static nonisolated let maxEntries = 100

    /// The most item identifiers kept for one section of a saved order.
    static nonisolated let maxIdentifiersPerSection = 1000

    /// The largest file read, the same bound the other-app readers use (`MenuBarAppImportFiles.maxBytes`).
    static nonisolated let maxBytes = 16 * 1024 * 1024

    nonisolated enum ImportError: LocalizedError, Equatable {
        case tooManyProfiles(Int)
        case tooLarge
        case invalidSpacers
        case invalidSettings
        case newerFormat(Int)

        var errorDescription: String? {
            switch self {
            case let .tooManyProfiles(count):
                String(localized: "The file holds \(count) profiles; at most \(ProfileImportPolicy.maxEntries) can be imported at once.")
            case .invalidSettings:
                String(localized: "This profile contains settings outside the supported range.")
            case .invalidSpacers:
                String(localized: "A profile contains invalid spacers or more than \(MenuBarSpacer.importLimit) spacers.")
            case .tooLarge:
                String(localized: "The file is too large to be a profiles file.")
            case let .newerFormat(version):
                String(localized: "This profiles file uses format \(version), which Rebrab can’t read yet.")
            }
        }
    }

    /// A file's contents, read no further than the limit, so a huge file or a device never fills memory.
    static func read(_ url: URL, limit: Int = maxBytes) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw ImportError.tooLarge }
        return data
    }

    /// Refuses contents that a newer Rebrab wrote. The version is read on its own, since a newer file may hold
    /// what this one can't decode.
    static func checkFormat(_ data: Data) throws {
        struct Header: Decodable { var version: Int }
        if let header = try? JSONDecoder().decode(Header.self, from: data), header.version > ProfileExportBundle.supportedVersion {
            throw ImportError.newerFormat(header.version)
        }
    }

    /// Refuses a file before any of it is written.
    static nonisolated func validate(_ bundle: ProfileExportBundle) throws {
        guard bundle.version <= ProfileExportBundle.supportedVersion else { throw ImportError.newerFormat(bundle.version) }
        guard bundle.entries.count <= maxEntries else {
            throw ImportError.tooManyProfiles(bundle.entries.count)
        }
        guard bundle.entries.allSatisfy({ $0.profile.menuBarLayout.spacers.map(MenuBarSpacer.validForImport) ?? true }) else {
            throw ImportError.invalidSpacers
        }
        guard bundle.entries.allSatisfy({ $0.profile.hasValidSettings }) else { throw ImportError.invalidSettings }
    }

    /// Every file Rebrab produces must fit its own importer. Count bytes after encoding, including
    /// any embedded data, before an existing destination can be overwritten.
    static nonisolated func encoded(_ bundle: ProfileExportBundle, using encoder: JSONEncoder) throws -> Data {
        try validate(bundle)
        let data = try encoder.encode(bundle)
        guard data.count <= maxBytes else { throw ImportError.tooLarge }
        return data
    }

    /// The content with its hooks off, relaunch confirmation on, and its saved orders cut to a sane length.
    static func sanitized(_ content: ProfileContent) -> ProfileContent {
        var content = content
        content.automation = content.automation?.disabledUntilApproved
        content.confirmSpacingRelaunch = true
        content.menuBarLayout.imported = true
        content.menuBarLayout.savedSectionOrder = capped(content.menuBarLayout.savedSectionOrder)
        content.menuBarLayout.itemOrder = content.menuBarLayout.itemOrder.map(capped)
        return content
    }

    private static func capped(_ order: [String: [String]]) -> [String: [String]] {
        order.mapValues { identifiers in
            identifiers.count > maxIdentifiersPerSection
                ? Array(identifiers.prefix(maxIdentifiersPerSection))
                : identifiers
        }
    }
}
