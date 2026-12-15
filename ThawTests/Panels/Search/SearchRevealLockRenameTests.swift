//
//  SearchRevealLockRenameTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 06#3: Search finds the item a rename or a ⌘1–3 move acts on through a lookup that drops one behind
/// a lock, so a rename typed before a move behind the lock saves nothing, even before Search's list is screened again.
/// The panel is set up but never shown.
@MainActor
@Suite("Reveal lock: Search renames and moves nothing behind a lock", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct SearchRevealLockRenameTests {
    private static let palHidden = RevealLockListsWorld.item(app: "Pal", "PalHidden")
    private static let palLoose = RevealLockListsWorld.item(app: "Pal", "PalLoose")
    private static let other = RevealLockListsWorld.item(app: "Other", "Other")

    private func names() -> [String: String] {
        Defaults.dictionary(forKey: .menuBarItemCustomNames) as? [String: String] ?? [:]
    }

    @Test("A rename typed for an item that then went behind a lock saves nothing; one for an item still listed saves")
    func renameOfANewlyScreenedItemIsDropped() throws {
        let lists = try RevealLockListsWorld()
        lists.world.seat([Self.palLoose, Self.other], in: .visible)
        lists.world.seat([Self.palHidden], in: .hidden)
        lists.assign([:])
        let panel = MenuBarSearchPanel(windowNotifications: NotificationCenter())
        panel.performSetup(with: lists.appState, displayInvalidations: PassthroughSubject<Void, Never>(), workspaceNotifications: NotificationCenter())
        let loose = MenuBarSearchModel.ItemID(tag: Self.palLoose.tag, windowID: Self.palLoose.windowID)
        #expect(panel.cachedItem(for: loose) != nil)

        panel.model.renameSession = .init(tag: Self.palLoose.tag, windowID: Self.palLoose.windowID, draft: "Secret")
        lists.assign([Self.palHidden.uniqueIdentifier: .hidden])
        #expect(panel.cachedItem(for: loose) == nil, "⌘1–3 and a rename find nothing behind the lock")
        panel.commitRename()
        #expect(names()[Self.palLoose.uniqueIdentifier] == nil, "nothing is saved for it")

        panel.model.renameSession = .init(tag: Self.other.tag, windowID: Self.other.windowID, draft: "Shown")
        panel.commitRename()
        #expect(names()[Self.other.uniqueIdentifier] == "Shown", "an item not behind the lock is renamed as before")
    }
}
