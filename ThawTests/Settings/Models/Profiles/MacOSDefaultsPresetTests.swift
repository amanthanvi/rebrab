//
//  MacOSDefaultsPresetTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// The macOS Defaults preset (PRF-016): what it leaves in Visible, and that adding it saves a
/// profile without applying it.
@MainActor
@Suite("macOS Defaults preset", .serialized, .scratchDefaults, .barReadable)
struct MacOSDefaultsPresetTests {
    private static let rebrab = MenuBarItemTag.visibleControlItem.tagIdentifier

    private static func layout(_ order: [String: [String]], pinnedHidden: [String] = []) -> MenuBarLayoutSnapshot {
        var map = [String: String]()
        for (section, identifiers) in order {
            for identifier in identifiers {
                map[identifier] = section
            }
        }
        return MenuBarLayoutSnapshot(
            savedSectionOrder: order,
            pinnedHiddenBundleIDs: pinnedHidden,
            pinnedAlwaysHiddenBundleIDs: ["com.third.buried"],
            customNames: ["com.third:A": "Alpha"],
            itemSectionMap: map,
            itemOrder: order
        )
    }

    @Test("Apple's hidden items join Visible beside Rebrab's, other apps' visible items go to Hidden, and Always Hidden stays")
    func remapsSections() {
        let base = Self.layout([
            "visible": [Self.rebrab, "com.apple.controlcenter:WiFi", "com.third:A", "com.apple.MenuBarAgent:Clock", "com.other:B"],
            "hidden": ["com.apple.MenuBarAgent:Bluetooth", "com.third:C", "com.apple.Siri:Siri"],
            "alwaysHidden": ["com.apple.TextInputMenuAgent:Input", "com.third:D"],
        ], pinnedHidden: ["com.apple.Siri", "com.third"])

        let preset = MacOSDefaultsPreset.layout(from: base)

        let order = preset.itemOrder ?? [:]
        #expect(order["visible"] == [
            Self.rebrab,
            "com.apple.MenuBarAgent:Bluetooth", "com.apple.Siri:Siri",
            "com.apple.controlcenter:WiFi", "com.apple.MenuBarAgent:Clock",
        ])
        #expect(order["hidden"] == ["com.third:C", "com.third:A", "com.other:B"])
        #expect(order["alwaysHidden"] == ["com.apple.TextInputMenuAgent:Input", "com.third:D"])
        #expect(preset.savedSectionOrder == order, "the apply needs the two orders to agree")
        let map = preset.itemSectionMap ?? [:]
        #expect(map["com.apple.Siri:Siri"] == "visible")
        #expect(map["com.third:A"] == "hidden")
        #expect(map["com.third:D"] == "alwaysHidden")
        #expect(map[Self.rebrab] == "visible")
        #expect(preset.pinnedHiddenBundleIDs == ["com.third"], "an Apple app pinned to Hidden would hide its items again")
        #expect(preset.pinnedAlwaysHiddenBundleIDs == ["com.third.buried"])
        #expect(preset.customNames == ["com.third:A": "Alpha"])
    }

    @Test("An identifier the preset can't read stays where it is")
    func unreadableIdentifierStays() {
        let base = Self.layout(["visible": ["unparsed", "com.third:A"], "hidden": [":Empty"]])
        let order = MacOSDefaultsPreset.layout(from: base).itemOrder ?? [:]
        #expect(order["visible"] == ["unparsed"])
        #expect(order["hidden"] == [":Empty", "com.third:A"])
    }

    @Test("Adding the preset saves a macOS Defaults profile from the current setup, leaves the active profile alone and undoes as a delete")
    func addingSavesWithoutApplying() throws {
        try ProfileTestDirectory.withManager(seeding: ["Work"]) { manager, _ in
            let appState = AppState()
            let work = try #require(manager.profiles.first?.id)
            manager.activeProfileID = work

            let done = try ProfilePagePerformer(profileManager: manager, appState: appState).perform(.createMacOSDefaults)

            #expect(manager.profiles.map(\.name) == ["Work", "macOS Defaults"])
            #expect(manager.activeProfileID == work, "adding the preset doesn't apply it")
            let added = try #require(manager.profiles.last?.id)
            guard case let .delete(id, _)? = done.undo else {
                Issue.record("adding the preset undoes as a delete")
                return
            }
            #expect(id == added)
            #expect(done.outcome.undoName == "Add macOS Defaults Profile")
            let saved = try manager.loadProfile(id: added)
            let expected = try MacOSDefaultsPreset.layout(from: manager.currentLayoutSnapshot(from: appState))
            #expect(saved.menuBarLayout.itemOrder == expected.itemOrder)
            #expect(saved.menuBarLayout.pinnedHiddenBundleIDs == expected.pinnedHiddenBundleIDs)
        }
    }
}
