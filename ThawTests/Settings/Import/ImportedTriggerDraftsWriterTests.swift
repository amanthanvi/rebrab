//
//  ImportedTriggerDraftsWriterTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawModuleKit

/// The write step for trigger drafts: a key in Rebrab's defaults, the shape the Triggers module reads, and a ping with no content.
@MainActor
@Suite("Imported trigger drafts writer", .serialized, .scratchDefaults)
struct ImportedTriggerDraftsWriterTests {
    private func draft(_ app: String, _ items: [String], enabled: Bool = false, id: UUID = UUID()) -> Bartender7TriggerDraft {
        var draft = Bartender7TriggerDraft(
            appBundleID: app, appName: app, targets: items.map { .init(id: $0, name: $0) }
        )
        draft.id = id
        draft.isEnabled = enabled
        return draft
    }

    private final class Pings {
        var names: [Notification.Name] = []
    }

    private func write(_ drafts: [Bartender7TriggerDraft], pings: Pings = Pings()) -> ImportedTriggerDraftsWriter.WriteResult {
        ImportedTriggerDraftsWriter.write(drafts, ping: { pings.names.append($0) }, bundleIdentifier: "x.y")
    }

    private func waiting() throws -> [[String: Any]] {
        let data = try #require(Defaults.data(forKey: .importedTriggerDrafts))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["version"] as? Int == 2)
        return try #require(object["rules"] as? [[String: Any]])
    }

    private func appID(_ rule: [String: Any]) -> String? {
        let conditions = rule["conditions"] as? [[String: [String: Any]]]
        return conditions?.first?["appRunning"]?["bundleID"] as? String
    }

    private func plant(_ rules: [Bartender7TriggerDraft], version: Int = 2) throws {
        let object: [String: Any] = ["version": version, "rules": try rules.map {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode($0))
        }]
        Defaults.set(try JSONSerialization.data(withJSONObject: object), forKey: .importedTriggerDrafts)
    }

    @Test("The key's name is the one the module reads, from the one contract")
    func keyIsPinned() {
        #expect(Defaults.Key.importedTriggerDrafts.rawValue == "ImportedTriggerDraftsV1")
        #expect(Defaults.Key.importedTriggerDrafts.rawValue == ImportedTriggerDraftLimits.key)
    }

    @Test("Drafts are written in the module's shape, switched off, and the module is pinged once, with a name scoped to this Rebrab")
    func writesAndPings() throws {
        let pings = Pings()
        let result = ImportedTriggerDraftsWriter.write(
            [draft("com.example.a", ["com.example.h:One"], enabled: true), draft("com.example.b", ["com.example.h:Two"])],
            ping: { pings.names.append($0) },
            bundleIdentifier: "com.example.rebrab.test"
        )
        #expect(result == .init(kept: 2, alreadyWaiting: 0, droppedForLimit: 0, keyIsFull: false))
        let rules = try waiting()
        #expect(rules.count == 2)
        #expect(rules.allSatisfy { $0["isEnabled"] as? Bool == false })
        #expect(rules.map(appID) == ["com.example.a", "com.example.b"])
        let action = try #require(rules.first?["action"] as? [String: [String: Any]])
        let targets = try #require(action["showItems"]?["targets"] as? [[String: String]])
        #expect(targets == [["id": "com.example.h:One", "name": "com.example.h:One"]])
        #expect(pings.names.map(\.rawValue) == ["com.example.rebrab.test.module.triggers.drafts"])
    }

    @Test("A rule's keys are exactly the ones the module reads, and its ID is a UUID")
    func wireShape() throws {
        let id = UUID()
        _ = write([draft("com.example.a", ["com.example.h:One"], id: id)])
        let rule = try #require(try waiting().first)
        #expect(Set(rule.keys) == ["id", "conditions", "combination", "action", "isEnabled"])
        #expect(UUID(uuidString: rule["id"] as? String ?? "") == id)
        #expect(appID(rule) == "com.example.a")
        #expect(rule["combination"] as? String == "all")
        let action = try #require(rule["action"] as? [String: [String: Any]])
        let target = try #require((action["showItems"]?["targets"] as? [[String: Any]])?.first)
        #expect(Set(target.keys) == ["id", "name"])
    }

    @Test("What Rebrab writes passes the contract the module holds it to")
    func writtenDraftsPassTheContract() throws {
        _ = write([draft("com.example.a", ["com.example.h:One", "com.example.h:Two"])])
        let rules = ImportedTriggerDraftBatch.read(Defaults.data(forKey: .importedTriggerDrafts))
        #expect(rules.count == 1)
        #expect(rules.allSatisfy { $0.isWithinLimits })
    }

    @Test("A previous build’s pending rules survive a new import, with duplicate and enabled rules handled as before")
    func appendsToLegacy() throws {
        let legacyID = UUID()
        let old: [String: Any] = [
            "id": legacyID.uuidString, "appBundleID": "com.example.app", "appName": "Old", "isEnabled": true,
            "targets": [["id": "com.example.h:One", "name": "One"]],
        ]
        let data = try JSONSerialization.data(withJSONObject: ["version": 1, "rules": [old]] as [String: Any])
        Defaults.set(data, forKey: .importedTriggerDrafts)
        let id = UUID()
        let action = ImportedTriggerDraft.Action.switchProfile(profileID: id, name: "Work", restorePrevious: true)
        var battery = ImportedTriggerDraft(conditions: [.batteryLevel(comparison: .below, percent: 20)], action: action)
        battery.isEnabled = true
        var again = battery
        again.id = UUID()
        let written = write([draft("com.example.app", ["com.example.h:One"]), battery, again])
        #expect(written == .init(kept: 1, alreadyWaiting: 2))
        let waiting = try waiting()
        #expect(waiting.count == 2)
        #expect(waiting.first?["id"] as? String == legacyID.uuidString)
        #expect(waiting.allSatisfy { $0["isEnabled"] as? Bool == false })
        let records = ImportedTriggerDraftBatch.read(Defaults.data(forKey: .importedTriggerDrafts))
        #expect(records.last?.action == action)
    }

    @Test("Nothing to write writes nothing and pings no one")
    func emptyWritesNothing() {
        let pings = Pings()
        #expect(write([], pings: pings) == .init())
        #expect(Defaults.data(forKey: .importedTriggerDrafts) == nil)
        #expect(pings.names.isEmpty)
    }

    @Test("Drafts already waiting stay; a repeat, by ID or by app and items, is not added twice, and is counted")
    func appendsWithoutRepeats() throws {
        let first = draft("com.example.a", ["com.example.h:One", "com.example.h:Two"])
        #expect(write([first]).kept == 1)
        let again = draft("com.example.a", ["com.example.h:Two", "com.example.h:One"])
        let sameID = draft("com.example.c", ["com.example.h:Three"], id: first.id)
        let new = draft("com.example.d", ["com.example.h:Four"])
        let pings = Pings()
        #expect(write([again, sameID, new], pings: pings) == .init(kept: 1, alreadyWaiting: 2, droppedForLimit: 0, keyIsFull: false))
        #expect(try waiting().map(appID) == ["com.example.a", "com.example.d"])
        #expect(write([again], pings: pings) == .init(kept: 0, alreadyWaiting: 1, droppedForLimit: 0, keyIsFull: false))
        #expect(pings.names.count == 1, "A write that kept nothing pings no one")
    }

    @Test("At most 50 wait in the key; the rest are counted, and the result says the key is full")
    func capsTheKey() throws {
        let many = (0 ..< 60).map { draft("com.example.app\($0)", ["com.example.h:Item\($0)"]) }
        let result = write(many)
        #expect(result == .init(kept: 50, alreadyWaiting: 0, droppedForLimit: 10, keyIsFull: true))
        #expect(try waiting().count == 50)
        let later = write([draft("com.example.more", ["com.example.h:More"])])
        #expect(later == .init(kept: 0, alreadyWaiting: 0, droppedForLimit: 1, keyIsFull: true))
    }

    @Test("The note says 50 are waiting when that is why, and says nothing when nothing was left out")
    func noteWording() throws {
        #expect(ImportedTriggerDraftsWriter.WriteResult(kept: 3).note == nil)
        #expect(ImportedTriggerDraftsWriter.WriteResult(kept: 3, alreadyWaiting: 2).note == nil)
        let full = ImportedTriggerDraftsWriter.WriteResult(droppedForLimit: 1, keyIsFull: true).note
        #expect(full?.contains("50 are already waiting for the Triggers module") == true)
        let large = ImportedTriggerDraftsWriter.WriteResult(droppedForLimit: 1).note
        #expect(large?.contains("too large") == true)
    }

    @Test("A draft the contract refuses is not written, and is counted")
    func refusedByTheContract() throws {
        let tooMany = draft("com.example.a", (0 ..< 51).map { "com.example.h:Item\($0)" })
        let badID = draft("bad id", ["com.example.h:One"])
        let ok = draft("com.example.ok", ["com.example.h:Ok"])
        #expect(write([tooMany, badID, ok]) == .init(kept: 1, alreadyWaiting: 0, droppedForLimit: 2, keyIsFull: false))
        #expect(try waiting().map(appID) == ["com.example.ok"])
    }

    @Test("A key that would pass the size the module reads is trimmed from the end, and what was trimmed is counted")
    func trimmedToTheByteCap() throws {
        // Fifty drafts of fifty 300-scalar identifiers pass every other limit and come to about 800 KB.
        let long = String(repeating: "x", count: 280)
        let heavy = (0 ..< 50).map { index in
            draft("com.example.app\(index)", (0 ..< 50).map { "com.example.h:\(index)-\($0)-\(long)" })
        }
        let result = write(heavy)
        let data = try #require(Defaults.data(forKey: .importedTriggerDrafts))
        #expect(data.count <= ImportedTriggerDraftLimits.maximumBytes)
        #expect(result.kept > 0 && result.kept < 50)
        #expect(result.kept + result.droppedForLimit == 50)
        #expect(try waiting().count == result.kept)
    }

    // MARK: Reading what is already there

    /// A key that is valid JSON of version 2, padded to exactly `size` bytes, holding one planted draft.
    private func plantPadded(size: Int) throws {
        func encoded(padding: Int) throws -> Data {
            let rule = try JSONSerialization.jsonObject(with: JSONEncoder().encode(draft("com.example.planted", ["com.example.h:Planted"])))
            return try JSONSerialization.data(
                withJSONObject: ["version": 2, "rules": [rule], "padding": String(repeating: "x", count: padding)] as [String: Any]
            )
        }
        let empty = try encoded(padding: 0)
        let data = try encoded(padding: size - empty.count)
        try #require(data.count == size)
        Defaults.set(data, forKey: .importedTriggerDrafts)
    }

    @Test("A key of 262,145 bytes counts as empty and is replaced; one of 262,144 is read")
    func oversizedKeyIsReplaced() throws {
        try plantPadded(size: ImportedTriggerDraftLimits.maximumBytes + 1)
        #expect(write([draft("com.example.a", ["com.example.h:One"])]).kept == 1)
        #expect(try waiting().map(appID) == ["com.example.a"])
        try plantPadded(size: ImportedTriggerDraftLimits.maximumBytes)
        #expect(write([draft("com.example.b", ["com.example.h:Two"])]).kept == 1)
        #expect(try waiting().map(appID) == ["com.example.planted", "com.example.b"])
    }

    @Test("A key of another version counts as empty and is replaced")
    func otherVersionIsReplaced() throws {
        try plant([draft("com.example.planted", ["com.example.h:Planted"])], version: 3)
        #expect(write([draft("com.example.a", ["com.example.h:One"])]).kept == 1)
        #expect(try waiting().map(appID) == ["com.example.a"])
    }

    @Test("A key that is not readable is replaced by the new drafts, not added to")
    func unreadableKeyIsReplaced() throws {
        Defaults.set(Data("junk".utf8), forKey: .importedTriggerDrafts)
        #expect(write([draft("com.example.a", ["com.example.h:One"])]).kept == 1)
        #expect(try waiting().count == 1)
    }

    @Test("One bad rule among good ones is dropped alone, and every waiting draft is switched off")
    func lossyAndForcedOff() throws {
        let good = draft("com.example.good", ["com.example.h:Good"], enabled: true)
        let bad = draft("bad id", ["com.example.h:Bad"])
        let alsoGood = draft("com.example.also", ["com.example.h:Also"], enabled: true)
        try plant([good, bad, alsoGood])
        // A rule that doesn't even decode sits beside them.
        let planted = try #require(Defaults.data(forKey: .importedTriggerDrafts))
        var object = try #require(try JSONSerialization.jsonObject(with: planted) as? [String: Any])
        object["rules"] = (object["rules"] as? [Any] ?? []) + [["id": 3]]
        Defaults.set(try JSONSerialization.data(withJSONObject: object), forKey: .importedTriggerDrafts)
        #expect(write([draft("com.example.new", ["com.example.h:New"])]).kept == 1)
        let rules = try waiting()
        #expect(rules.map(appID) == ["com.example.good", "com.example.also", "com.example.new"])
        #expect(rules.allSatisfy { $0["isEnabled"] as? Bool == false })
    }

    @Test("A planted key nested ten thousand deep counts as empty and doesn't crash the write")
    func deepKeyIsHarmless() throws {
        let depth = 10000
        Defaults.set(Data((String(repeating: "[", count: depth) + String(repeating: "]", count: depth)).utf8), forKey: .importedTriggerDrafts)
        #expect(write([draft("com.example.a", ["com.example.h:One"])]).kept == 1)
    }

    // MARK: The live services

    @Test("The sheet's live services write the drafts")
    func liveServicesWrite() throws {
        let services = ProfileImportModel.Services.live(chooseFile: { _ in nil }, apply: { _, done in done(.reported(.init(added: 1))) })
        let result = services.writeTriggerDrafts([draft("com.example.a", ["com.example.h:One"])])
        #expect(result.kept == 1)
        #expect(try waiting().count == 1)
    }
}
