//
//  ThawBarContentsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// MB-SB-011: the per-display contents choice, how it is stored, read back, copied and offered.
@MainActor
@Suite("Rebrab Bar contents setting")
struct ThawBarContentsTests {
    private let oldKeys = """
    "useIceBar": true, "iceBarLocation": 0, "alwaysShowHiddenItems": false, "iceBarLayout": 2, "gridColumns": 7,
    "itemSpacingOffset": 3, "thawBarItemScale": 0.8, "useThawBarForAlwaysHidden": true
    """

    private func decode(_ body: String) throws -> DisplayThawBarConfiguration {
        try JSONDecoder().decode(DisplayThawBarConfiguration.self, from: Data("{\(body)}".utf8))
    }

    // MARK: Which contents a bar lists

    @Test("A display's choice counts only while its Bar is on; a forced open on a display whose Bar is off lists Hidden only")
    func effectiveContents() {
        #expect(ThawBarContents.effective(.hiddenAndVisible, useThawBar: true) == .hiddenAndVisible)
        #expect(ThawBarContents.effective(.hiddenAndVisible, useThawBar: false) == .hidden)
        #expect(ThawBarContents.effective(.hidden, useThawBar: true) == .hidden)
    }

    @Test("The picker is enabled only where the choice takes effect: with the Bar on, not with only Always Hidden opening in it")
    func pickerIsOfferedWithTheBarOn() {
        #expect(ThawBarContents.offersPicker(useThawBar: true))
        #expect(!ThawBarContents.offersPicker(useThawBar: false))
    }

    // MARK: Storing it

    @Test("The default is Hidden, and it is written under its own key")
    func defaultIsHiddenAndIsEncoded() throws {
        #expect(DisplayThawBarConfiguration.defaultConfiguration.thawBarContents == .hidden)
        let data = try JSONEncoder().encode(DisplayThawBarConfiguration.defaultConfiguration.withThawBarContents(.hiddenAndVisible))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["thawBarContents"] as? String == "hiddenAndVisible")
    }

    @Test("A choice survives a save and a read, in a configuration and in the dictionary profiles and the saved configurations use")
    func roundTrips() throws {
        let configuration = DisplayThawBarConfiguration.defaultConfiguration.withThawBarContents(.hiddenAndVisible)
        let single = try JSONDecoder().decode(DisplayThawBarConfiguration.self, from: JSONEncoder().encode(configuration))
        #expect(single.thawBarContents == .hiddenAndVisible)
        let all = try JSONDecoder().decode(
            [String: DisplayThawBarConfiguration].self,
            from: JSONEncoder().encode(["A": configuration, "B": DisplayThawBarConfiguration.defaultConfiguration])
        )
        #expect(all["A"]?.thawBarContents == .hiddenAndVisible)
        #expect(all["B"]?.thawBarContents == .hidden)
    }

    @Test("A configuration saved before the choice existed reads as Hidden, its other settings intact")
    func olderConfigurationsReadAsHidden() throws {
        let configuration = try decode(oldKeys)
        #expect(configuration.thawBarContents == .hidden)
        #expect(configuration.gridColumns == 7)
        #expect(configuration.useThawBarForAlwaysHidden)
    }

    @Test("A value this build doesn't know, or of the wrong type, reads as Hidden and costs the configuration nothing else")
    func unknownValuesReadAsHidden() throws {
        for bad in ["\"everything\"", "7", "true", "null", "[\"a\"]"] {
            let configuration = try decode(oldKeys + ", \"thawBarContents\": \(bad)")
            #expect(configuration.thawBarContents == .hidden, "\(bad)")
            #expect(configuration.gridColumns == 7, "\(bad)")
            #expect(configuration.thawBarItemScale == 0.8, "\(bad)")
        }
    }

    @Test("One entry with a value this build doesn't know leaves every display's saved configuration in place")
    func oneBadEntryKeepsTheRest() throws {
        let json = "{\"A\": {\(oldKeys), \"thawBarContents\": \"everything\"}, \"B\": {\(oldKeys), \"thawBarContents\": \"hiddenAndVisible\"}}"
        let all = try JSONDecoder().decode([String: DisplayThawBarConfiguration].self, from: Data(json.utf8))
        #expect(all.count == 2)
        #expect(all["A"]?.thawBarContents == .hidden)
        #expect(all["B"]?.thawBarContents == .hiddenAndVisible)
    }

    @Test("Reading a stored name: a known one, a missing one and a stranger")
    func readingAName() {
        #expect(ThawBarContents.reading("hiddenAndVisible") == .hiddenAndVisible)
        #expect(ThawBarContents.reading(nil) == .hidden)
        #expect(ThawBarContents.reading("all") == .hidden)
    }

    // MARK: Copying it

    @Test("Apply template copies the choice with every other Bar setting, and leaves the item spacing to its own prompt")
    func applyTemplateCopiesTheChoice() {
        let template = DisplayThawBarConfiguration.defaultConfiguration
            .withUseThawBar(true).withThawBarContents(.hiddenAndVisible).withThawBarLayout(.grid).withGridColumns(6)
            .withItemSpacingOffset(9)
        let display = DisplayThawBarConfiguration.defaultConfiguration.withItemSpacingOffset(-4)
        let applied = display.copyingBarSettings(from: template)
        #expect(applied.thawBarContents == .hiddenAndVisible)
        #expect(applied == template.withItemSpacingOffset(-4), "every field but the spacing is the template's")
    }

    @Test("A display seen for the first time starts with the template's choice")
    func newDisplaysTakeTheTemplatesChoice() {
        let template = DisplayThawBarConfiguration.defaultConfiguration.withUseThawBar(true).withThawBarContents(.hiddenAndVisible)
        let screen = NewDisplayBarSeed.Screen(uuid: "NEW", name: "Studio", hasNotch: false)
        let seeded = NewDisplayBarSeed.seeded([:], screens: [screen], template: template, onlyOnNotched: false)
        #expect(seeded["NEW"]?.thawBarContents == .hiddenAndVisible)
    }

    // MARK: The link

    @Test("The thawBarContents link key accepts the two names, refuses others, writes the choice and reports it")
    func theURIKey() throws {
        let key = try #require(PerDisplayURIKeys.key("thawBarContents"))
        guard case let .value(accept, update, validValues) = key.kind else {
            Issue.record("the key is a value, not a flag")
            return
        }
        #expect(accept("hiddenAndVisible") == "hiddenAndVisible")
        #expect(accept("hidden") == "hidden")
        #expect(accept("everything") == nil)
        #expect(validValues == "hidden, hiddenAndVisible")
        let apply = try #require(update("hiddenAndVisible"))
        let changed = apply(DisplayThawBarConfiguration.defaultConfiguration)
        #expect(changed.thawBarContents == .hiddenAndVisible)
        #expect(update("everything") == nil)
        #expect(key.reading(changed)["value"] as? String == "hiddenAndVisible")
        #expect(key.defaultScope == .allEnabledDisplays)
    }
}
