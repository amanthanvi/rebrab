//
//  NewDisplayBarSeedTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// MB-SB-002: with "Only on displays with a notch" on, a display seen for the first time gets the Rebrab Bar only if the
/// template has it on and the display has a notch. A known display is never touched.
@MainActor
@Suite("New display Bar seed", .serialized, .scratchDefaults)
struct NewDisplayBarSeedTests {
    private static let template = DisplayThawBarConfiguration.defaultConfiguration
        .withUseThawBar(true)
        .withThawBarLocation(.mousePointer)
        .withThawBarLayout(.grid)
        .withGridColumns(6)

    private static let notched = NewDisplayBarSeed.Screen(uuid: "NOTCHED", name: "Built-in", hasNotch: true)
    private static let plain = NewDisplayBarSeed.Screen(uuid: "PLAIN", name: "Studio", hasNotch: false)

    private static func seed(
        _ screens: [NewDisplayBarSeed.Screen],
        existing: [String: DisplayThawBarConfiguration] = [:],
        template: DisplayThawBarConfiguration = template,
        onlyOnNotched: Bool
    ) -> [String: DisplayThawBarConfiguration] {
        NewDisplayBarSeed.seeded(existing, screens: screens, template: template, onlyOnNotched: onlyOnNotched)
    }

    @Test("With the rule on, a new notched display turns the Bar on")
    func newNotchedDisplayTurnsOn() {
        let result = Self.seed([Self.notched], onlyOnNotched: true)
        #expect(result["NOTCHED"]?.useThawBar == true)
    }

    @Test("With the rule on, a new display without a notch turns the Bar off, though the template has it on")
    func newPlainDisplayTurnsOff() {
        let result = Self.seed([Self.plain], onlyOnNotched: true)
        #expect(result["PLAIN"]?.useThawBar == false)
    }

    @Test("The rule only restricts the template: with the template's Bar off, a notched display gets none either")
    func ruleNeverWidensTheTemplate() {
        let off = Self.template.withUseThawBar(false)
        let result = Self.seed([Self.notched, Self.plain], template: off, onlyOnNotched: true)
        #expect(result["NOTCHED"]?.useThawBar == false)
        #expect(result["PLAIN"]?.useThawBar == false)
    }

    @Test("A display that already has an entry keeps it, whichever way its switch was set by hand")
    func knownDisplaysAreKept() {
        let handOn = Self.template.withUseThawBar(true).withGridColumns(3)
        let handOff = Self.template.withUseThawBar(false).withGridColumns(9)
        let existing = ["PLAIN": handOn, "NOTCHED": handOff]
        let fresh = NewDisplayBarSeed.Screen(uuid: "FRESH", name: "Other", hasNotch: false)

        let result = Self.seed([Self.plain, Self.notched, fresh], existing: existing, onlyOnNotched: true)

        #expect(result["PLAIN"] == handOn, "a plain display the user turned the Bar on for stays on")
        #expect(result["NOTCHED"] == handOff, "a notched display the user turned the Bar off for stays off")
        #expect(result["FRESH"]?.useThawBar == false, "a new one beside them is still seeded by the rule")
    }

    @Test("With the rule off, a new display starts as the template does, notch or not")
    func ruleOffKeepsTodaysDefault() {
        for templateOn in [true, false] {
            let template = Self.template.withUseThawBar(templateOn)
            let result = Self.seed([Self.notched, Self.plain], template: template, onlyOnNotched: false)
            #expect(result["NOTCHED"] == template)
            #expect(result["PLAIN"] == template)
        }
    }

    @Test("Everything but the Bar switch comes from the template")
    func otherFieldsComeFromTheTemplate() throws {
        let result = try #require(Self.seed([Self.plain], onlyOnNotched: true)["PLAIN"])
        #expect(result == Self.template.withUseThawBar(false))
        #expect(result.thawBarLocation == .mousePointer)
        #expect(result.thawBarLayout == .grid)
        #expect(result.gridColumns == 6)
    }

    @Test("The Template tab offers the switch only while the template's Bar is on")
    func switchIsOfferedWhileTheBarIsOn() {
        #expect(NewDisplayBarSeed.offersSwitch(templateUsesThawBar: true))
        #expect(!NewDisplayBarSeed.offersSwitch(templateUsesThawBar: false))
    }

    @Test("The manager reads the rule from its settings and seeds the screens it captures by it, notch or no notch on this Mac")
    func managerSeedsByTheRuleInItsSettings() throws {
        try Defaults.set(JSONEncoder().encode([String: DisplayThawBarConfiguration]()), forKey: .displayThawBarConfigurations)
        try Defaults.set(JSONEncoder().encode(Self.template), forKey: .globalDisplayConfiguration)
        Defaults.set(true, forKey: .useThawBarOnlyOnNotchedDisplay)
        let manager = DisplaySettingsManager()
        manager.connectedScreens = { [Self.notched, Self.plain] }

        manager.seedConnectedDisplays()

        #expect(manager.configurations["NOTCHED"]?.useThawBar == true)
        #expect(manager.configurations["PLAIN"]?.useThawBar == false)
        #expect(manager.knownDisplays["NOTCHED"] == KnownDisplay(name: "Built-in", hasNotch: true))
        #expect(manager.knownDisplays["PLAIN"] == KnownDisplay(name: "Studio", hasNotch: false))

        // The same screens with the rule off start as the template does.
        Defaults.set(false, forKey: .useThawBarOnlyOnNotchedDisplay)
        manager.connectedScreens = { [NewDisplayBarSeed.Screen(uuid: "LATER", name: "Later", hasNotch: false)] }
        manager.seedConnectedDisplays()
        #expect(manager.configurations["LATER"]?.useThawBar == true)
    }
}
