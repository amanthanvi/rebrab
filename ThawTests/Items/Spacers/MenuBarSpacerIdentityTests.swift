//
//  MenuBarSpacerIdentityTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

@MainActor
@Suite(.scratchDefaults)
struct MenuBarSpacerIdentityTests {
    @Test
    func liveSpacersRequireTheRunningOwnerAndKnownUUID() throws {
        let descriptor = MenuBarSpacer()
        Defaults.set(try JSONEncoder().encode([descriptor]), forKey: .menuBarSpacers)
        let title = MenuBarSpacerIdentity.autosavePrefix + descriptor.id.uuidString
        #expect(MenuBarSpacerIdentity.matches(MenuBarItemTag(namespace: .thaw, title: title)))
        let impostor = MenuBarItemTag(namespace: .string("com.example.other"), title: title)
        #expect(!MenuBarSpacerIdentity.matches(impostor))
        #expect(!MenuBarSpacerIdentity.matches(MenuBarItemTag(namespace: .null, title: title)))
        #expect(!MenuBarSpacerIdentity.matches(MenuBarItemTag(namespace: .thaw, title: title, instanceIndex: 1)))
        #expect(!MenuBarSpacerIdentity.matches(MenuBarItemTag(namespace: .thaw, title: "Item-0")))
        #expect(!MenuBarSpacerIdentity.matches(MenuBarItemTag(namespace: .thaw, title: "Thaw.Spacer.invalid")))
        let unknown = MenuBarSpacerIdentity.autosavePrefix + UUID().uuidString
        #expect(!MenuBarSpacerIdentity.matches(MenuBarItemTag(namespace: .thaw, title: unknown)))
        let legacy = MenuBarSpacerIdentity.legacyAutosavePrefix + descriptor.id.uuidString
        #expect(!MenuBarSpacerIdentity.matches(MenuBarItemTag(namespace: .thaw, title: legacy)))
        let foreignItem = LayoutEditorWorld.item(impostor)
        #expect(RebrabMenuBarBackend().canAssign(foreignItem, to: .hidden, experimentalSystemItemHiding: false))
    }

    @Test
    func savedAliasesRequireASupportedOwnerAndKnownUUID() {
        let id = UUID()
        let current = MenuBarSpacerIdentity.autosavePrefix + id.uuidString
        let legacy = MenuBarSpacerIdentity.legacyAutosavePrefix + id.uuidString
        #expect(MenuBarSpacerIdentity.savedID(for: "com.amanthanvi.rebrab.dev:\(current)", knownIDs: [id]) == id)
        #expect(MenuBarSpacerIdentity.savedID(for: "com.stonerl.Thaw.debug:\(legacy)", knownIDs: [id]) == id)
        #expect(MenuBarSpacerIdentity.savedID(for: "com.example.other:\(current)", knownIDs: [id]) == nil)
        #expect(MenuBarSpacerIdentity.savedID(for: "com.stonerl.Thaw:\(legacy)", knownIDs: []) == nil)
        #expect(MenuBarSpacerIdentity.savedID(for: "com.stonerl.Thaw:\(legacy):1", knownIDs: [id]) == nil)
    }

    @Test
    func severalSpacersReloadWithTheirSlotsAndVisibilityKeys() throws {
        let first = MenuBarSpacer(width: 32, content: .divider)
        let second = MenuBarSpacer(width: 67, content: .text("Aa"))
        Defaults.set(try JSONEncoder().encode([first, second]), forKey: .menuBarSpacers)

        let firstName = MenuBarSpacerIdentity.autosavePrefix + first.id.uuidString
        let firstLegacy = MenuBarSpacerIdentity.legacyAutosavePrefix + first.id.uuidString
        let secondName = MenuBarSpacerIdentity.autosavePrefix + second.id.uuidString
        let secondLegacy = MenuBarSpacerIdentity.legacyAutosavePrefix + second.id.uuidString
        ControlItemDefaults[.preferredPosition, firstLegacy] = CGFloat(17)
        ControlItemDefaults[.preferredPosition, secondLegacy] = CGFloat(51)
        ControlItemDefaults[.preferredPosition, secondName] = CGFloat(43)
        Defaults.store.set(false, forKey: "NSStatusItem Visible \(firstLegacy)")
        Defaults.store.set(false, forKey: "NSStatusItem VisibleCC \(firstLegacy)")

        let manager = MenuBarSpacerManager()
        manager.performSetup()
        defer {
            for spacer in manager.spacers { manager.removeSpacer(id: spacer.id) }
        }

        #expect(manager.spacers == [first, second])
        #expect(ControlItemDefaults[.preferredPosition, firstName] == CGFloat(17))
        #expect(ControlItemDefaults[.preferredPosition, firstLegacy] == nil)
        #expect(ControlItemDefaults[.preferredPosition, secondName] == CGFloat(43))
        #expect(Defaults.store.object(forKey: "NSStatusItem Visible \(firstLegacy)") == nil)
        #expect(Defaults.store.object(forKey: "NSStatusItem VisibleCC \(firstLegacy)") == nil)
        #expect(Defaults.store.bool(forKey: "NSStatusItem Visible \(firstName)"))
        #expect(Defaults.store.bool(forKey: "NSStatusItem VisibleCC \(firstName)"))

        let data = try #require(Defaults.data(forKey: .menuBarSpacers))
        #expect(try JSONDecoder().decode([MenuBarSpacer].self, from: data) == [first, second])

        manager.removeSpacer(id: first.id)
        #expect(Defaults.store.object(forKey: "NSStatusItem Visible \(firstName)") == nil)
        #expect(Defaults.store.object(forKey: "NSStatusItem VisibleCC \(firstName)") == nil)
        #expect(Defaults.store.bool(forKey: "NSStatusItem Visible \(secondName)"))
    }
}
