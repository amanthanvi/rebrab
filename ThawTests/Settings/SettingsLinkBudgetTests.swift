//
//  SettingsLinkBudgetTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// The table of limits by what a message carries: its entries, its one clamp rule, and that it names everything the link does (#428).
@Suite("Settings link budget", .serialized, .scratchDefaults)
@MainActor
struct SettingsLinkBudgetTests {
    private typealias Budget = SettingsLinkBudget

    // MARK: Entries and the clamp

    @Test("Every entry is at least 1 KiB, and none is more than the ceiling")
    func entriesStayBetweenTheFloorAndTheCeiling() {
        #expect(Budget.floor == 1024)
        #expect(Budget.ceiling == SettingsLinkMessage.maximumLineBytes)
        #expect(!Budget.entries.isEmpty)
        for entry in Budget.entries {
            #expect(entry.limit >= Budget.floor, "\(entry.key.name)")
            #expect(entry.limit <= Budget.ceiling, "\(entry.key.name)")
        }
    }

    @Test("Seven requests have lower limits. Replies, statuses, commands and events keep the ceiling")
    func onlySevenRequestsAreNarrowed() {
        let narrowed: [String: Int] = [
            "privacy.editApprovals": 32 * 1024, "privacy.approvalsSnapshot": 32 * 1024, "profiles.undo": 4 * 1024,
            "profiles.dismissApplyNotice": 4 * 1024, "profiles.importHandoff": 4 * 1024, "revealLock.confirm": 4 * 1024,
            "tools.settingsTransfer": 4 * 1024,
        ]
        for entry in Budget.entries {
            if entry.key.kind == .request, let limit = narrowed[entry.key.name] {
                #expect(entry.limit == limit, "\(entry.key.name)")
            } else {
                #expect(entry.limit == Budget.ceiling, "\(entry.key.kind) \(entry.key.name)")
            }
        }
        for name in narrowed.keys {
            #expect(Budget.limit(.reply, name, bound: Budget.ceiling) == Budget.ceiling, "the reply to \(name)")
        }
    }

    @Test("The limit is the entry or the ceiling, never more than the bound, whatever the bound is")
    func limitIsClampedToTheBound() {
        for bound in [512, 4096, 40_000, Budget.ceiling] {
            for entry in Budget.entries {
                let limit = Budget.limit(entry.key.kind, entry.key.name, bound: bound)
                #expect(limit == min(entry.limit, bound), "\(entry.key.name) at \(bound)")
                #expect(limit <= bound)
            }
            #expect(Budget.limit(.status, "no.such.topic", bound: bound) == min(Budget.ceiling, bound), "an unlisted name gets the ceiling")
        }
        #expect(Budget.limit(.request, "profiles.undo", bound: 512) == 512, "a small bound still means that bound")
    }

    @Test("An import's request, which names only the file, fits its 4 KiB with room to spare")
    func importHandoffFits() throws {
        struct Carrier: Codable { let file: UUID }  // ProfilesLink's file-private ImportHandoff, field for field
        let payload = try #require(SettingsLinkPayload.encode(Carrier(file: UUID())))
        let line = SettingsLinkMessage.request(id: UUID(), name: ProfilesLink.importHandoff, payload: payload).line
        #expect(line.count < 512, "a UUID's request is a few hundred bytes")
        #expect(Budget.limit(.request, ProfilesLink.importHandoff, bound: Budget.ceiling) == 4 * 1024)
    }

    @Test("A message takes its limit from its own kind and name, and a reply takes the bound")
    func limitForAMessage() {
        let id = UUID()
        #expect(Budget.limit(for: .request(id: id, name: "profiles.undo", payload: Data()), bound: Budget.ceiling) == 4 * 1024)
        #expect(Budget.limit(for: .command(name: "tools.refresh", payload: Data()), bound: Budget.ceiling) == Budget.ceiling)
        #expect(Budget.limit(for: .status(topic: "tools.moves", payload: Data()), bound: 700) == 700)
        #expect(Budget.limit(for: .reply(id: id, payload: nil, failure: nil), bound: 900) == 900)
    }

    // MARK: The cheap bound

    @Test("The cheap bound is the base64 length of the payload, which the line always contains")
    func exceedsIsTheBase64Length() {
        let limit = 32 * 1024
        #expect(!Budget.exceeds(payloadBytes: 24_576, limit: limit))
        #expect(Budget.exceeds(payloadBytes: 24_577, limit: limit))
        #expect(!Budget.exceeds(payloadBytes: 0, limit: limit))
        for count in [0, 1, 2, 3, 4, 5, 100, 1000, 24_575, 24_576, 24_577, 40_000] {
            let encoded = Data(count: count).base64EncodedString().utf8.count
            #expect(Budget.exceeds(payloadBytes: count, limit: limit) == (encoded > limit), "\(count) bytes")
            #expect(Budget.exceeds(payloadBytes: count, limit: 512) == (encoded > 512), "\(count) bytes at 512")
        }
    }

    @Test("A watcher is done with a status that went or can never go, and not with one a closed link refused")
    func settlesOnlySentAndTooLarge() {
        #expect(Budget.settles(.sent))
        #expect(Budget.settles(.tooLarge))
        #expect(!Budget.settles(.closed))
        #expect(!Budget.settles(.unencodable))
        #expect(!Budget.settles(nil), "no link to send on")
    }

    // MARK: Completeness

    @Test("Every case of a message has a key, each bare event is named by its case and goes the way it should")
    func everyMessageCaseHasAnEntry() {
        let id = UUID()
        let events: [(message: SettingsLinkMessage, name: String, directions: Set<Budget.Direction>)] = [
            (.show(pane: nil), "show", [.toChild]),
            (.shownInApp, "shownInApp", [.toChild]),
            (.openInApp(pane: "About"), "openInApp", [.toHost]),
            (.pageChanged(pane: "About"), "pageChanged", [.toHost]),
            (.quit, "quit", [.toHost]),
            (.settingsChanged, "settingsChanged", [.toHost, .toChild]),
            (.storeChanged(store: "profiles"), "storeChanged", [.toHost, .toChild]),
        ]
        for event in events {
            #expect(Budget.key(of: event.message) == .init(kind: .event, name: event.name), "\(event.name)")
            let directions = Budget.entries.filter { $0.key == .init(kind: .event, name: event.name) }.map(\.direction)
            #expect(Set(directions) == event.directions, "\(event.name)")
            #expect(directions.count == event.directions.count, "\(event.name) once for each way")
        }
        #expect(Budget.entries.count { $0.key.kind == .event } == 9, "seven events, two of them both ways")
        #expect(Budget.key(of: .status(topic: "tools.status", payload: Data())) == .init(kind: .status, name: "tools.status"))
        #expect(Budget.key(of: .command(name: "tools.refresh", payload: Data())) == .init(kind: .command, name: "tools.refresh"))
        #expect(Budget.key(of: .request(id: id, name: "profiles.undo", payload: Data())) == .init(kind: .request, name: "profiles.undo"))
        #expect(Budget.key(of: .reply(id: id, payload: nil, failure: nil)) == nil, "a reply is named by its request")
    }

    @Test("Every name a feature declares has an entry, and every entry names something a feature declares")
    func tableAndFeatureSourcesAgree() throws {
        let featureNames = try Self.declaredNames()
        #expect(featureNames.count > 40, "the scan found the features' names")
        let tableNames = Set(Budget.entries.filter { $0.key.kind != .event && $0.key.kind != .reply }.map(\.key.name))
        #expect(featureNames.subtracting(tableNames).isEmpty, "declared but not in the table: \(featureNames.subtracting(tableNames).sorted())")
        #expect(tableNames.subtracting(featureNames).isEmpty, "in the table but declared nowhere: \(tableNames.subtracting(featureNames).sorted())")
    }

    @Test("Every key a feature registers has an entry of the right kind and direction, and every request has its reply")
    func registrationsMatchTheTable() {
        let app = SettingsLinkFeatures.app(AppState())
        let child = SettingsLinkFeatures.child(AppState())
        func entry(_ kind: Budget.Kind, _ name: String) -> Budget.Entry? {
            Budget.entries.first { $0.key == .init(kind: kind, name: name) }
        }
        var registered = Set<Budget.Key>()
        func expect(_ kind: Budget.Kind, _ direction: Budget.Direction, _ names: some Sequence<String>) {
            for name in names {
                registered.insert(.init(kind: kind, name: name))
                #expect(entry(kind, name)?.direction == direction, "\(kind) \(name)")
            }
        }
        for feature in app {
            expect(.status, .toChild, feature.statuses.keys)
            expect(.command, .toHost, feature.commands.keys)
            expect(.command, .toHost, feature.originCommands.keys)
            expect(.request, .toHost, feature.requests.keys)
            expect(.request, .toHost, feature.immediateRequests.keys)
            expect(.reply, .toChild, feature.requests.keys)
            expect(.reply, .toChild, feature.immediateRequests.keys)
        }
        for feature in child {
            expect(.status, .toChild, feature.statuses.keys)
        }
        // What the app sends without registering it is a status the settings process registers: tools.answer, revealLock.revoked and .relocked.
        let unregistered = Budget.entries.filter { $0.key.kind != .event }.map(\.key).filter { !registered.contains($0) }
        #expect(unregistered.isEmpty, "in the table but registered nowhere: \(unregistered)")
    }

    // MARK: Helpers

    /// Every `static let x = "a.b"` under Features/, by the name it holds.
    private static func declaredNames() throws -> Set<String> {
        let folder = SettingsLinkSources.root.appendingPathComponent("Thaw/Settings/Process/Features")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        try #require(!files.isEmpty, "Features/ not found from \(#filePath)")
        let pattern = try Regex(#"static let [A-Za-z]+(?:: String)? = "([A-Za-z]+\.[A-Za-z.]+)""#)
        var names = Set<String>()
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for match in source.matches(of: pattern) {
                if let name = match.output[1].substring { names.insert(String(name)) }
            }
        }
        return names
    }
}

/// Where the link's sources are, for the tests here that read them.
enum SettingsLinkSources {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    static func read(_ relativePath: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
    }
}
