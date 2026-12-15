//
//  IceSource.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Where Ice keeps what the importer reads. Every read is read-only.
nonisolated enum IceSource {
    static let bundleIdentifier = "com.jordanbaird.Ice"

    /// The installed Ice's preferences, read through CFPreferences so changes Ice has
    /// not flushed to disk are included. Nil when Ice has saved nothing.
    static func installedDomain() -> [String: Any]? {
        guard let values = MenuBarAppImportFiles.preferences(domain: bundleIdentifier), IceImporter.isIceDomain(values) else {
            return nil
        }
        return values
    }
}
