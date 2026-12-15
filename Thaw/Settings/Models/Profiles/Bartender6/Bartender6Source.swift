//
//  Bartender6Source.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Where Bartender 6 keeps what the importer reads. Every read is read-only.
nonisolated enum Bartender6Source {
    /// Bartender 6 writes its preferences under the direct download's bundle identifier,
    /// the same domain Bartender 7 uses, so the keys tell the two apart.
    static let domains = Bartender7Source.domains

    /// The installed Bartender 6's preferences, or nil when none of its domains holds a Bartender 6 setup.
    static func installedDomain() -> [String: Any]? {
        for domain in domains {
            if let values = MenuBarAppImportFiles.preferences(domain: domain), Bartender6Importer.isBartender6Domain(values) {
                return values
            }
        }
        return nil
    }
}
