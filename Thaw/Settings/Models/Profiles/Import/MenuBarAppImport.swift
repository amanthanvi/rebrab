//
//  MenuBarAppImport.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A menu bar app Rebrab can bring a setup in from.
nonisolated enum MenuBarAppImportSource: String, CaseIterable, Identifiable, Sendable {
    case bartender7
    case bartender6
    case ice
    case thaw
    case saneBar

    var id: String {
        rawValue
    }

    var displayName: String {
        switch self {
        case .bartender7: "Bartender 7"
        case .bartender6: "Bartender 6"
        case .ice: "Ice"
        case .thaw: "Thaw"
        case .saneBar: "SaneBar"
        }
    }
}

/// What reading another app's setup produces, before anything is written:
/// profiles in the profile export format and a report of what carried over and
/// what did not. Applying it is the profile import path's job.
nonisolated struct MenuBarAppImport {
    var source: MenuBarAppImportSource
    var bundle: ProfileExportBundle
    /// The position in bundle.entries of the profile the other app had in use, when it has presets.
    var selectedProfileIndex: Int?
    /// Whether the source set the menu bar layout. When it did not, the profiles carry Rebrab's own layout, and the preview says so.
    var setsLayout: Bool
    var report: Bartender7ImportReport
    /// The triggers the source had that Rebrab can make, switched off, for the Triggers module to take in once the profiles are added.
    var triggerDrafts: [Bartender7TriggerDraft]

    init(
        source: MenuBarAppImportSource,
        bundle: ProfileExportBundle,
        selectedProfileIndex: Int? = nil,
        setsLayout: Bool = true,
        report: Bartender7ImportReport,
        triggerDrafts: [Bartender7TriggerDraft] = []
    ) {
        self.source = source
        self.bundle = bundle
        self.selectedProfileIndex = selectedProfileIndex
        self.setsLayout = setsLayout
        self.report = report
        self.triggerDrafts = triggerDrafts
    }

    /// Onboarding can import before the first launch decision. A matching binding would
    /// apply the new layout as soon as access is granted and take over an existing binding.
    /// Remove it before building both the preview and the bytes handed to the app.
    mutating func leaveAutomaticSwitchingForReview() {
        for index in bundle.entries.indices {
            bundle.entries[index].applyShortcut = nil
            bundle.entries[index].associatedDisplayUUID = nil
            bundle.entries[index].associatedDisplayName = nil
            bundle.entries[index].associatedDisplaySet = nil
            bundle.entries[index].associatedSpaceKey = nil
            bundle.entries[index].associatedSpaceName = nil
        }
        report.markNotApplied(where: { $0.activation == .association }, reason: .setAfterSetup)
        report.markNotApplied(where: { $0.activation == .applyShortcut }, reason: .shortcutAfterSetup)
    }

    /// The bundle as the profile import path reads it.
    func exportData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try ProfileImportPolicy.encoded(bundle, using: encoder)
    }
}

/// Why a file or an app's preferences could not be read as a setup.
nonisolated enum MenuBarAppImportError: LocalizedError, Equatable {
    /// The file or preferences are not this app's.
    case notThisApp(MenuBarAppImportSource)
    /// They are another source's; the person picked the wrong one.
    case looksLike(MenuBarAppImportSource, picked: MenuBarAppImportSource)
    case tooLarge
    case unreadable
    /// The app has nothing saved to bring over.
    case nothingToImport(MenuBarAppImportSource)
    case unsupportedVersion(MenuBarAppImportSource, Int)

    var errorDescription: String? {
        switch self {
        case let .notThisApp(source):
            String(localized: "This isn’t a \(source.displayName) settings file Rebrab can read.")
        case let .looksLike(actual, picked):
            String(localized: "This looks like \(actual.displayName) settings, not \(picked.displayName). Choose \(actual.displayName) instead.")
        case .tooLarge:
            String(localized: "The file is too large to be a menu bar app’s settings.")
        case .unreadable:
            String(localized: "The file couldn’t be read.")
        case let .nothingToImport(source):
            String(localized: "\(source.displayName) has no saved settings to bring over.")
        case let .unsupportedVersion(source, version):
            String(localized: "This \(source.displayName) file uses format \(version), which Rebrab can’t read yet.")
        }
    }
}

/// Files and preferences another app wrote, read with bounds. Nothing here writes.
nonisolated enum MenuBarAppImportFiles {
    /// The largest settings file read.
    static let maxBytes = 16 * 1024 * 1024

    /// The contents of one regular file, which is not followed through a link.
    static func read(_ url: URL) throws -> Data {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true, values.isSymbolicLink != true else {
            throw MenuBarAppImportError.unreadable
        }
        guard (values.fileSize ?? 0) <= maxBytes else { throw MenuBarAppImportError.tooLarge }
        guard let data = try? Data(contentsOf: url) else { throw MenuBarAppImportError.unreadable }
        guard data.count <= maxBytes else { throw MenuBarAppImportError.tooLarge }
        return data
    }

    /// A property list's top-level dictionary, from XML or binary.
    static func propertyList(_ data: Data) throws -> [String: Any] {
        guard data.count <= maxBytes else { throw MenuBarAppImportError.tooLarge }
        guard let domain = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw MenuBarAppImportError.unreadable
        }
        return domain
    }

    /// A JSON document's top-level object.
    static func jsonObject(_ data: Data) throws -> [String: Any] {
        guard data.count <= maxBytes else { throw MenuBarAppImportError.tooLarge }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MenuBarAppImportError.unreadable
        }
        return object
    }

    /// One application's preferences, read through CFPreferences so changes the app has
    /// not flushed to disk are included. Nil when the domain holds nothing.
    static func preferences(domain: String) -> [String: Any]? {
        let values = CFPreferencesCopyMultiple(nil, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard let values = values as? [String: Any], !values.isEmpty else { return nil }
        return values
    }
}
