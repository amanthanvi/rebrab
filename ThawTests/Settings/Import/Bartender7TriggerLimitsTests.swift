//
//  Bartender7TriggerLimitsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawModuleKit

/// The import holds the drafts it makes to the contract the Triggers module reads them by, so what is reported as imported arrives.
@MainActor
@Suite("Bartender 7 trigger limits")
struct Bartender7TriggerLimitsTests {
    private static func legacyTrigger(
        app: String = "com.example.app", items: [String: String]
    ) -> [String: Any] {
        [
            "name": "T", "type": ["App"], "triggerSpecificDict": ["App-BundleID": app, "App-When": "Running"],
            "menuBarItemsToActivate": items,
        ]
    }

    private static func read(_ triggers: [String: [String: Any]]) -> Bartender7TriggerReader {
        var reader = Bartender7TriggerReader(knownBundleIDs: ["com.example.host"], appName: { $0 })
        reader.read(domain: ["TriggerSettings": triggers])
        return reader
    }

    private static func items(_ count: Int) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (0 ..< count).map { ("com.example.host-Item\($0)", "Item \($0)") })
    }

    @Test("A draft of 50 items is kept; one of 51 is refused, with a reason")
    func itemCap() {
        let fifty = Self.read(["T1": Self.legacyTrigger(items: Self.items(50))])
        #expect(fifty.drafts.count == 1)
        let more = Self.read(["T1": Self.legacyTrigger(items: Self.items(51))])
        #expect(more.drafts.isEmpty)
        #expect(more.report.outcome(for: "T") == .notImported(reason: Bartender7ImportReason.triggerShape))
    }

    @Test("An item name of 300 characters is kept; 301 is refused")
    func nameLength() {
        let kept = Self.read(["T1": Self.legacyTrigger(items: ["com.example.host-Item": String(repeating: "n", count: 300)])])
        #expect(kept.drafts.count == 1)
        let refused = Self.read(["T1": Self.legacyTrigger(items: ["com.example.host-Item": String(repeating: "n", count: 301)])])
        #expect(refused.drafts.isEmpty)
        #expect(refused.report.outcome(for: "T") == .notImported(reason: Bartender7ImportReason.triggerShape))
    }

    @Test("An item name with a control or bidi character is refused")
    func nameCharacters() {
        for bad in ["Item\u{0007}", "Item\u{202E}", "Item\nTwo"] {
            let reader = Self.read(["T1": Self.legacyTrigger(items: ["com.example.host-Item": bad])])
            #expect(reader.drafts.isEmpty, "\(bad.debugDescription)")
        }
    }

    @Test("An item whose title makes an identifier of 301 characters is refused")
    func identifierLength() {
        let reader = Self.read(["T1": Self.legacyTrigger(items: ["com.example.host-\(String(repeating: "t", count: 301))": "Item"])])
        #expect(reader.drafts.isEmpty)
        #expect(reader.report.outcome(for: "T") == .notImported(reason: Bartender7ImportReason.triggerShape))
    }

    @Test("At most 50 drafts come from one import, and each trigger past that says why")
    func draftCap() {
        let triggers = Dictionary(uniqueKeysWithValues: (0 ..< 60).map { index in
            (String(format: "T%02d", index), Self.legacyTrigger(app: "com.example.app\(index)", items: ["com.example.host-Item": "Item"]) .merging(["name": "Trigger \(index)"]) { $1 })
        })
        let reader = Self.read(triggers)
        #expect(reader.drafts.count == ImportedTriggerDraftLimits.maximumDrafts)
        let refused = (50 ..< 60).map { reader.report.outcome(for: "Trigger \($0)") }
        #expect(refused.allSatisfy { $0 == .notImported(reason: Bartender7ImportReason.triggerLimit) })
        #expect(Bartender7ImportReason.triggerLimit.localized.key == "Rebrab brings in at most 50 triggers from one import; set this one up in Rebrab's Triggers")
    }

    @Test("What the import makes passes the contract the module holds it to, and decodes as the module's rule")
    func hostDraftPassesTheContract() throws {
        let reader = Self.read(["T1": Self.legacyTrigger(items: Self.items(3))])
        let draft = try #require(reader.drafts.first)
        #expect(draft.isWithinLimits)
        let wire = try JSONSerialization.jsonObject(with: JSONEncoder().encode(draft)) as? [String: Any]
        #expect(Set(wire?.keys ?? [:].keys) == ["id", "conditions", "combination", "action", "isEnabled"])
        #expect(wire?["isEnabled"] as? Bool == false)
    }

    @Test("A draft a person could not have made, set directly, fails the contract")
    func contractRefusesShapes() {
        func draft(app: String = "com.example.app", name: String = "App", item: String = "com.example.h:Item", count: Int = 1) -> Bartender7TriggerDraft {
            Bartender7TriggerDraft(appBundleID: app, appName: name, targets: (0 ..< count).map { .init(id: "\(item)\($0)", name: "N") })
        }
        #expect(draft().isWithinLimits)
        #expect(!draft(count: 51).isWithinLimits)
        #expect(!draft(app: String(repeating: "a", count: 256)).isWithinLimits)
        #expect(!draft(app: ".leading.dot").isWithinLimits)
        #expect(!draft(app: "-leading.dash").isWithinLimits)
        #expect(!draft(name: String(repeating: "n", count: 301)).isWithinLimits)
        #expect(!draft(name: "Bidi\u{202E}").isWithinLimits)
        #expect(!draft(item: String(repeating: "i", count: 301)).isWithinLimits)
    }
}
