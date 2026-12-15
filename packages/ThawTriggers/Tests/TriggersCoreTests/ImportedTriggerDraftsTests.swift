//
//  ImportedTriggerDraftsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleKit
import ThawModuleTestSupport
@testable import TriggersCore

/// What the module takes from the key an import leaves in Rebrab's defaults. The key and the ping that points at it can both be
/// planted by any process of the user's, so the key is read as untrusted: only switched-off drafts of the shape Rebrab writes come
/// out of it, a few at a time, and anything else changes nothing.
@MainActor
@Suite("Imported trigger drafts")
struct ImportedTriggerDraftsTests {
    private func rule(
        id: UUID = UUID(), app: String = "com.example.editor", name: String = "Editor",
        items: [(String, String)] = [("com.example.helper:Item", "Item")], enabled: Bool = false
    ) -> [String: Any] {
        [
            "id": id.uuidString, "appBundleID": app, "appName": name, "isEnabled": enabled,
            "targets": items.map { ["id": $0.0, "name": $0.1] },
        ]
    }

    private func data(_ rules: [[String: Any]], version: Int = 1) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["version": version, "rules": rules])
    }

    private func existing(app: String = "com.example.other", item: String = "com.example.helper:Other") -> Trigger {
        Trigger(condition: .appRunning(.init(bundleID: app, name: app)), actions: [.showItems([.init(id: item, name: item)])])
    }

    // MARK: Reading

    @Test("A draft comes in as an app-running trigger that shows its items, switched off")
    func aDraftComesInSwitchedOff() throws {
        let id = UUID()
        let added = ImportedTriggerDrafts.triggers(from: try data([rule(id: id, enabled: false)]), adding: []).added
        let trigger = try #require(added.first)
        #expect(added.count == 1 && trigger.id == id && !trigger.isEnabled && trigger.isValid)
        #expect(trigger.condition == .appRunning(.init(bundleID: "com.example.editor", name: "Editor")))
        #expect(trigger.actions == [.showItems([.init(id: "com.example.helper:Item", name: "Item")])])
    }

    @Test("A draft that says it is switched on comes in switched off")
    func aDraftIsAlwaysOff() throws {
        let added = ImportedTriggerDrafts.triggers(from: try data([rule(enabled: true)]), adding: []).added
        #expect(added.count == 1 && added.allSatisfy { !$0.isEnabled })
    }

    struct Malformed: CustomTestStringConvertible, Sendable {
        var label: String
        var app = "com.example.editor"
        var name = "Editor"
        var items: [Item] = [Item(id: "com.example.helper:Item", name: "Item")]

        struct Item: Sendable {
            var id: String
            var name: String
        }

        var testDescription: String { label }
    }

    nonisolated static let malformedCases: [Malformed] = {
        let long = String(repeating: "x", count: 301)
        var cases: [Malformed] = []
        cases.append(Malformed(label: "a bundle ID with a space", app: "bad id"))
        cases.append(Malformed(label: "an empty bundle ID", app: ""))
        cases.append(Malformed(label: "a blank name", name: "   "))
        cases.append(Malformed(label: "a name with a newline", name: "Ed\nitor"))
        cases.append(Malformed(label: "a very long name", name: long))
        cases.append(Malformed(label: "no items", items: []))
        cases.append(Malformed(label: "an item with no colon", items: [.init(id: "justATitle", name: "Item")]))
        cases.append(Malformed(label: "an item with no title", items: [.init(id: "com.example.helper:", name: "Item")]))
        cases.append(Malformed(label: "an item whose bundle ID is bad", items: [.init(id: "bad id:Item", name: "Item")]))
        cases.append(Malformed(label: "an item padded with a space", items: [.init(id: " com.example.helper:Item", name: "Item")]))
        cases.append(Malformed(label: "an item with a control character", items: [.init(id: "com.example.helper:It\u{7}em", name: "Item")]))
        cases.append(Malformed(label: "an item name that is blank", items: [.init(id: "com.example.helper:Item", name: " ")]))
        cases.append(Malformed(label: "51 items", items: (0 ..< 51).map { .init(id: "com.example.helper:Item\($0)", name: "Item") }))
        cases.append(Malformed(label: "an identifier of 301 scalars", items: [.init(id: "com.example.h:" + String(repeating: "x", count: 287), name: "Item")]))
        cases.append(Malformed(label: "an item name of 301 scalars", items: [.init(id: "com.example.h:Item", name: long)]))
        cases.append(Malformed(label: "a bundle ID of 256 characters", app: String(repeating: "a", count: 256)))
        cases.append(Malformed(label: "a bundle ID starting with a dot", app: ".hidden.app"))
        cases.append(Malformed(label: "a bundle ID starting with a hyphen", app: "-app"))
        cases.append(Malformed(label: "a name with a right-to-left override", name: "Ed\u{202E}itor"))
        cases.append(Malformed(label: "a name of one letter and 400 combining marks", name: "e" + String(repeating: "\u{301}", count: 400)))
        cases.append(Malformed(
            label: "the same item twice",
            items: [.init(id: "com.example.helper:Item", name: "A"), .init(id: "com.example.helper:Item", name: "B")]
        ))
        return cases
    }()

    @Test("A malformed draft is dropped and the good one beside it stays", arguments: ImportedTriggerDraftsTests.malformedCases)
    func malformedIsDropped(_ bad: Malformed) throws {
        let good = rule(app: "com.example.good", items: [("com.example.helper:Good", "Good")])
        let broken = rule(app: bad.app, name: bad.name, items: bad.items.map { ($0.id, $0.name) })
        let added = ImportedTriggerDrafts.triggers(from: try data([broken, good]), adding: []).added
        #expect(added.count == 1)
        #expect(added.first?.condition == .appRunning(.init(bundleID: "com.example.good", name: "Editor")))
    }

    @Test("A draft with a field of the wrong type or a missing one is dropped, not the whole key")
    func wrongTypesAreDropped() throws {
        let broken: [[String: Any]] = [["id": "not-a-uuid", "appBundleID": "a.b", "appName": "A", "targets": []], ["id": 3], [:]]
        let added = ImportedTriggerDrafts.triggers(from: try data(broken + [rule()]), adding: []).added
        #expect(added.count == 1)
    }

    @Test("Only the first 50 drafts are read from a key")
    func capPerAdoption() throws {
        let rules = (0 ..< 60).map { rule(app: "com.example.app\($0)", items: [("com.example.helper:Item\($0)", "Item")]) }
        let added = ImportedTriggerDrafts.triggers(from: try data(rules), adding: []).added
        #expect(added.count == ImportedTriggerDraftLimits.maximumDrafts)
        #expect(added.last?.condition == .appRunning(.init(bundleID: "com.example.app49", name: "Editor")))
    }

    @Test("The list never grows past its ceiling, however many keys are planted, and says what it left out")
    func ceilingOnTheList() throws {
        let full = (0 ..< ImportedTriggerDraftLimits.maximumTriggers - 3).map { existing(app: "com.example.have\($0)", item: "com.example.helper:Have\($0)") }
        let rules = (0 ..< 10).map { rule(app: "com.example.new\($0)", items: [("com.example.helper:New\($0)", "Item")]) }
        let reading = ImportedTriggerDrafts.triggers(from: try data(rules), adding: full)
        #expect(reading.added.count == 3 && reading.deferredByCeiling == 7)
        #expect(ImportedTriggerDrafts.triggers(from: try data(rules), adding: full + reading.added).added.isEmpty)
    }

    @Test("A malformed draft or a duplicate is not counted as left out by the ceiling")
    func deferredCountsOnlyGoodDrafts() throws {
        let full = (0 ..< ImportedTriggerDraftLimits.maximumTriggers).map { existing(app: "com.example.have\($0)", item: "com.example.helper:Have\($0)") }
        let bad = rule(app: "bad id")
        let repeated = rule(app: "com.example.have0", items: [("com.example.helper:Have0", "Have0")])
        let fine = rule(app: "com.example.fine", items: [("com.example.helper:Fine", "Fine")])
        let reading = ImportedTriggerDrafts.triggers(from: try data([bad, repeated, fine]), adding: full)
        #expect(reading.added.isEmpty && reading.deferredByCeiling == 1)
    }

    @Test("Items that join to the same text are still different items")
    func signaturesDoNotCollide() throws {
        let together = rule(items: [("com.example.h:A,com.example.h:B", "AB")])
        let apart = rule(items: [("com.example.h:A", "A"), ("com.example.h:B", "B")])
        #expect(ImportedTriggerDrafts.triggers(from: try data([together, apart]), adding: []).added.count == 2)
    }

    @Test("A key nested ten thousand deep adds nothing and doesn't crash")
    func deepNesting() {
        let depth = 10000
        let nested = Data((String(repeating: "[", count: depth) + String(repeating: "]", count: depth)).utf8)
        #expect(ImportedTriggerDrafts.triggers(from: nested, adding: []).added.isEmpty)
        let inRules = Data(("{\"version\":1,\"rules\":" + String(repeating: "[", count: depth) + String(repeating: "]", count: depth) + "}").utf8)
        #expect(ImportedTriggerDrafts.triggers(from: inRules, adding: []).added.isEmpty)
    }

    @Test("A draft the list already has, by ID or by app and items, is not added twice, nor is a repeat within the key")
    func noDuplicates() throws {
        let have = existing(app: "com.example.editor", item: "com.example.helper:Item")
        #expect(ImportedTriggerDrafts.triggers(from: try data([rule()]), adding: [have]).added.isEmpty, "Same app and items")
        let sameID = rule(id: have.id, app: "com.example.else", items: [("com.example.helper:Else", "Else")])
        #expect(ImportedTriggerDrafts.triggers(from: try data([sameID]), adding: [have]).added.isEmpty, "Same ID")
        #expect(ImportedTriggerDrafts.triggers(from: try data([rule(), rule()]), adding: []).added.count == 1, "Twice in the key")
        let reordered = rule(items: [("com.example.helper:B", "B"), ("com.example.helper:A", "A")])
        let reorderedBack = rule(items: [("com.example.helper:A", "A"), ("com.example.helper:B", "B")])
        #expect(ImportedTriggerDrafts.triggers(from: try data([reordered, reorderedBack]), adding: []).added.count == 1, "Same items in another order")
    }

    @Test("A key that is too large, of another version or not JSON adds nothing")
    func unreadableKeys() throws {
        let padding = String(repeating: "x", count: ImportedTriggerDraftLimits.maximumBytes)
        let large = try data([rule(name: padding)])
        #expect(large.count > ImportedTriggerDraftLimits.maximumBytes)
        #expect(ImportedTriggerDrafts.triggers(from: large, adding: []).added.isEmpty)
        #expect(ImportedTriggerDrafts.triggers(from: try data([rule()], version: 2), adding: []).added.isEmpty)
        #expect(ImportedTriggerDrafts.triggers(from: Data("not json".utf8), adding: []).added.isEmpty)
        #expect(ImportedTriggerDrafts.triggers(from: Data(), adding: []).added.isEmpty)
    }

    @Test("The key's name is the one Rebrab writes")
    func keyIsPinned() {
        #expect(ImportedTriggerDraftLimits.key == "ImportedTriggerDraftsV1")
    }

    // MARK: Adopting, as the module does at start and on a ping

    nonisolated static let garbage: [String] = ["not json", "{\"version\":1,\"rules\":[{\"id\":3}]}", "{\"version\":9,\"rules\":[]}"]

    private func withStores(_ body: (TriggersManager, UserDefaults, UserDefaults) throws -> Void) throws {
        let moduleSuite = ScratchSuites.name("ImportedDraftsModule")
        let hostSuite = ScratchSuites.name("ImportedDraftsHost")
        let module = try #require(UserDefaults(suiteName: moduleSuite))
        let host = try #require(UserDefaults(suiteName: hostSuite))
        defer {
            ScratchSuites.remove(moduleSuite)
            ScratchSuites.remove(hostSuite)
        }
        try body(TriggersManager(store: module), module, host)
    }

    @Test("The module adds the drafts switched off, keeps the triggers it had, saves them and clears the key")
    func adopts() throws {
        try withStores { manager, module, host in
            let mine = existing()
            #expect(manager.save(mine))
            host.set(try data([rule(), rule(app: "com.example.two", items: [("com.example.helper:Two", "Two")])]), forKey: ImportedTriggerDraftLimits.key)
            #expect(manager.adoptImportedDrafts(from: host) == 2)
            #expect(manager.triggers.count == 3 && manager.triggers.first == mine)
            #expect(manager.triggers.dropFirst().allSatisfy { !$0.isEnabled })
            #expect(host.data(forKey: ImportedTriggerDraftLimits.key) == nil)
            #expect(TriggersManager(store: module).triggers == manager.triggers, "They were saved")
        }
    }

    @Test("A ping with no key changes nothing")
    func pingWithNoKey() throws {
        try withStores { manager, _, host in
            #expect(manager.save(existing()))
            let before = manager.triggers
            #expect(manager.adoptImportedDrafts(from: host) == 0)
            #expect(manager.adoptImportedDrafts(from: nil) == 0)
            #expect(manager.triggers == before)
        }
    }

    @Test("A planted key that is malformed or not data changes no trigger", arguments: ImportedTriggerDraftsTests.garbage)
    func plantedGarbage(_ text: String) throws {
        try withStores { manager, module, host in
            #expect(manager.save(existing()))
            let before = manager.triggers
            host.set(Data(text.utf8), forKey: ImportedTriggerDraftLimits.key)
            #expect(manager.adoptImportedDrafts(from: host) == 0)
            #expect(manager.triggers == before && TriggersManager(store: module).triggers == before)
            host.set(text, forKey: ImportedTriggerDraftLimits.key)
            #expect(manager.adoptImportedDrafts(from: host) == 0)
            #expect(manager.triggers == before, "A string is not data")
        }
    }

    @Test("A planted oversized key changes no trigger")
    func plantedOversized() throws {
        try withStores { manager, _, host in
            let before = manager.triggers
            let huge = Data(repeating: UInt8(ascii: "x"), count: ImportedTriggerDraftLimits.maximumBytes + 1)
            host.set(huge, forKey: ImportedTriggerDraftLimits.key)
            #expect(manager.adoptImportedDrafts(from: host) == 0)
            #expect(manager.triggers == before)
        }
    }

    @Test("Adopting the same key twice adds nothing the second time")
    func idempotent() throws {
        try withStores { manager, _, host in
            let planted = try data([rule()])
            host.set(planted, forKey: ImportedTriggerDraftLimits.key)
            #expect(manager.adoptImportedDrafts(from: host) == 1)
            host.set(planted, forKey: ImportedTriggerDraftLimits.key)
            #expect(manager.adoptImportedDrafts(from: host) == 0)
            #expect(manager.triggers.count == 1)
        }
    }

    @Test("When the saved triggers can't be read the drafts wait in the key and nothing is overwritten")
    func unreadableStoreLeavesTheKey() throws {
        try withStores { _, module, host in
            module.set(Data("garbage".utf8), forKey: TriggerStore.storageKey)
            let manager = TriggersManager(store: module)
            #expect(!manager.canEdit)
            let planted = try data([rule()])
            host.set(planted, forKey: ImportedTriggerDraftLimits.key)
            #expect(manager.adoptImportedDrafts(from: host) == 0)
            #expect(host.data(forKey: ImportedTriggerDraftLimits.key) == planted)
            #expect(module.data(forKey: TriggerStore.storageKey) == Data("garbage".utf8))
        }
    }

    @Test("At the ceiling the key stays with the drafts that didn't fit, and they come in once there is room")
    func ceilingKeepsTheKey() throws {
        try withStores { manager, _, host in
            let limit = ImportedTriggerDraftLimits.maximumTriggers
            for index in 0 ..< limit - 3 {
                #expect(manager.save(existing(app: "com.example.have\(index)", item: "com.example.helper:Have\(index)")))
            }
            let rules = (0 ..< 5).map { rule(app: "com.example.new\($0)", items: [("com.example.helper:New\($0)", "Item")]) }
            let planted = try data(rules)
            host.set(planted, forKey: ImportedTriggerDraftLimits.key)
            #expect(manager.adoptImportedDrafts(from: host) == 3)
            #expect(manager.triggers.count == limit)
            let rest = try #require(host.data(forKey: ImportedTriggerDraftLimits.key))
            let deferred = ImportedTriggerDraftBatch.read(rest)
            #expect(deferred.count == 2)
            #expect(manager.adoptImportedDrafts(from: host) == 0, "Nothing new fits")
            #expect(host.data(forKey: ImportedTriggerDraftLimits.key) == rest)
            let deleted = try #require(manager.triggers.last?.id)
            manager.remove(id: deleted)
            manager.remove(id: manager.triggers[0].id)
            #expect(manager.adoptImportedDrafts(from: host) == 2, "The rest come in once there is room")
            #expect(!manager.triggers.contains { $0.id == deleted })
            #expect(manager.triggers.suffix(2).map(\.id) == deferred.map(\.id))
            #expect(host.data(forKey: ImportedTriggerDraftLimits.key) == nil, "Everything is in, so the key clears")
        }
    }

    @Test("200 saved and one draft: nothing is added and the key stays")
    func fullListKeepsTheKey() throws {
        try withStores { manager, _, host in
            for index in 0 ..< ImportedTriggerDraftLimits.maximumTriggers {
                #expect(manager.save(existing(app: "com.example.have\(index)", item: "com.example.helper:Have\(index)")))
            }
            let planted = try data([rule()])
            host.set(planted, forKey: ImportedTriggerDraftLimits.key)
            #expect(manager.adoptImportedDrafts(from: host) == 0)
            #expect(host.data(forKey: ImportedTriggerDraftLimits.key) == planted)
        }
    }
}
