//
//  ThawSource.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Where Thaw keeps its saved profiles, and how to read them. Every read is read-only.
nonisolated enum ThawSource {
    /// The released app's bundle identifier and the debug build's.
    static let bundleIdentifiers = ["com.stonerl.Thaw", "com.stonerl.Thaw.debug"]

    /// Application Support/Thaw/Profiles: one file per profile, and profiles.json listing them.
    static func profilesDirectory(fileManager: FileManager = .default) -> URL? {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "Thaw/Profiles", directoryHint: .isDirectory)
    }

    /// How many saved profiles Thaw's folder lists, without reading them.
    static func savedProfileCount(in directory: URL) -> Int {
        (try? manifest(in: directory).count) ?? 0
    }

    private static func manifest(in directory: URL) throws -> [ProfileMetadata] {
        let data = try MenuBarAppImportFiles.read(directory.appending(path: "profiles.json"))
        return try ThawProfileImporter.decoder().decode([ProfileMetadata].self, from: data)
    }

    /// Thaw's saved profiles with their display and Space links, from its profiles folder.
    static func makeImport(directory: URL) throws -> MenuBarAppImport {
        let list: [ProfileMetadata]
        do {
            list = try manifest(in: directory)
        } catch {
            throw MenuBarAppImportError.nothingToImport(.thaw)
        }
        guard list.count <= ProfileImportPolicy.maxEntries else {
            throw ProfileImportPolicy.ImportError.tooManyProfiles(list.count)
        }
        var entries = [ProfileExportEntry]()
        var unreadable = [String]()
        for meta in list {
            guard let data = try? MenuBarAppImportFiles.read(directory.appending(path: "\(meta.id.uuidString).json")),
                  let profile = try? ThawProfileImporter.decoder().decode(Profile.self, from: data)
            else {
                unreadable.append(meta.name)
                continue
            }
            entries.append(ProfileExportEntry(
                profile: profile,
                associatedDisplayUUID: meta.associatedDisplayUUID,
                associatedDisplayName: meta.associatedDisplayName,
                associatedDisplaySet: meta.associatedDisplaySet,
                associatedSpaceKey: meta.associatedSpaceKey,
                associatedSpaceName: meta.associatedSpaceName,
                keepsLayoutChanges: meta.keepsLayoutChangesSetting,
                reappliesAtLaunch: meta.reappliesAtLaunchSetting
            ))
        }
        return try ThawProfileImporter.makeImport(entries: entries, unreadable: unreadable)
    }
}
