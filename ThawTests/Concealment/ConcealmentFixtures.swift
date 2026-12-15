//
//  ConcealmentFixtures.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleKit
@testable import Thaw

/// Scratch registrations for the concealment suites (#416): real item holds, a real section hold and a real Spaces
/// reporter, each recording what it shows, hides and posts. Nothing reaches the app's own.
@MainActor
final class ScratchRegistrations {
    static let host = "com.example.rebrab.test"

    var itemsShown: [String] = []
    var itemsHidden: [String] = []
    var sectionRevealed = false
    var sectionShows = 0
    var sectionConceals = 0
    var posted = 0
    /// Senders Rebrab treats as its own here.
    var builtIns: Set<String> = []

    lazy var items = HeldItemReveals(reveal: { self.itemsShown.append($0) }, conceal: { self.itemsHidden.append($0) })
    lazy var section = HeldSectionReveals(
        isRevealed: { self.sectionRevealed },
        reveal: { self.sectionRevealed = true; self.sectionShows += 1 },
        conceal: { self.sectionRevealed = false; self.sectionConceals += 1 }
    )
    lazy var spaces = SpaceReporter(
        hostBundleIdentifier: Self.host,
        snapshot: { ActiveSpaceReport(displays: []) },
        deliver: { _, _ in self.posted += 1 }
    )

    var registrations: PrivacyRegistrations {
        PrivacyRegistrations(
            items: { [unowned self] in items },
            section: { [unowned self] in section },
            spaces: { [unowned self] in spaces },
            isBuiltIn: { [unowned self] in builtIns.contains($0) }
        )
    }

    /// sender holds an item, the hidden section and a Spaces watch, as its three registering routes leave them.
    func registerAll(_ sender: String, item: String) {
        items.hold(item, for: sender)
        section.hold(for: sender)
        spaces.watch(sender: sender)
    }

    func holdsAnything(_ sender: String) -> Bool {
        items.senders.contains(sender) || section.senders.contains(sender) || spaces.watchers.contains(sender)
    }
}

extension PrivacyStores {
    /// An approvals context on these stores that withdraws from registrations.
    func context(
        registrations: PrivacyRegistrations,
        write: @escaping @MainActor (Any, Defaults.Key) throws -> Void = { Defaults.set($0, forKey: $1) },
        read: @escaping @MainActor () -> Link.StoredApprovals = { Link.StoredApprovals.read() }
    ) -> Link.Context {
        var context = context(write: write, read: read)
        context.registrations = registrations
        return context
    }

    /// Seeds the approvals list with rows, each team-pinned, and the switch on.
    static func seed(_ rows: [String], team: String = "TEAMA00001") throws {
        Defaults.set(rows, forKey: .settingsURIWhitelist)
        var teams: [String: String] = [:]
        for row in rows { teams[row] = team }
        try Defaults.set(JSONEncoder().encode(teams), forKey: .settingsURISigningIdentities)
        try Defaults.set(JSONEncoder().encode([String: String]()), forKey: .settingsURICodeHashes)
        Defaults.set(true, forKey: .settingsURIEnabled)
    }
}
