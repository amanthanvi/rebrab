//
//  SnippetRevealLockTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 04#1.3: the system keeps a Hidden items card after it's shown, past any grant. So the snippet
/// lists nothing while Hidden's lock is on, granted or not, lists no item behind a lock that's on, and asks for one
/// reload on the turn after the screening revision moves. The reload is the test's stand-in; nothing is drawn.
@MainActor
@Suite("Reveal lock: the Hidden items snippet", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct SnippetRevealLockTests {
    @MainActor
    final class Counter {
        var count = 0
    }

    private static let open = RevealLockListsWorld.item(app: "Open", "Open")
    private static let kept = RevealLockListsWorld.item(app: "Kept", "Kept")

    /// Open assigned to Hidden and Kept to Always Hidden, which is off, so both are listed in Hidden.
    private func world(locking: [MenuBarSectionName]) throws -> (RevealLockListsWorld, RebrabSectionController) {
        let lists = try RevealLockListsWorld(locking: locking)
        lists.appState.settings.layout.enableAlwaysHiddenSection = false
        lists.world.seat([Self.open, Self.kept], in: .hidden)
        let controller = lists.installLive([(Self.open.uniqueIdentifier, .hidden), (Self.kept.uniqueIdentifier, .alwaysHidden)])
        return (lists, controller)
    }

    private func turns() async {
        for _ in 0 ..< 20 {
            await Task.yield()
        }
    }

    @Test("While Hidden's lock is on, granted or not, the snippet lists nothing and says Hidden is locked")
    func lockedHiddenListsNothingEvenWhenGranted() throws {
        let (lists, _) = try world(locking: [.hidden])
        lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
        try #require(!lists.gate.isLocked(.hidden), "granted")
        let listing = HiddenMenuBarItemsSnippet.listing(in: lists.appState)
        #expect(listing.isLocked && listing.rows.isEmpty && listing.overflowCount == 0)
    }

    @Test("An item behind a lock that's on isn't listed, even while a grant opens its section")
    func itemBehindALockThatIsOnIsNotListed() throws {
        let (lists, _) = try world(locking: [.alwaysHidden])
        lists.gate.installSectionGrants(lists.gate.grant(), for: [.alwaysHidden])
        try #require(!lists.gate.isScreened(Self.kept.uniqueIdentifier), "granted")
        let listing = HiddenMenuBarItemsSnippet.listing(in: lists.appState)
        #expect(!listing.isLocked && listing.rows.map(\.id) == [Self.open.uniqueIdentifier] && listing.overflowCount == 0)
        let keptLoose = "com.example.Kept:KeptLoose"
        #expect(lists.gate.isConfiguredLocked(keptLoose), "an unassigned item of Kept's app, an ambiguous owner, granted or not")
    }

    @Test("A folder icon in Hidden isn't listed, so its saved label, which follows grants, never reaches a card")
    func folderIconIsNotListed() throws {
        let lists = try RevealLockListsWorld(locking: [.alwaysHidden])
        let group = try #require(lists.appState.itemGroupManager.createGroup(name: nil, items: [Self.open, Self.kept]))
        let key = GroupFolders.autosaveName(for: group.id)
        let icon = LayoutEditorWorld.item(MenuBarItemTag(namespace: .thaw, title: key, instanceIndex: 0))
        Defaults.store.set([key: "Kept and Open"], forKey: GroupFolders.labelsKey)
        lists.world.seat([Self.open, icon], in: .hidden)
        lists.installLive([(Self.open.uniqueIdentifier, .hidden), (icon.uniqueIdentifier, .hidden), (Self.kept.uniqueIdentifier, .alwaysHidden)])
        lists.gate.installSectionGrants(lists.gate.grant(), for: [.alwaysHidden])
        #expect(HiddenMenuBarItemsSnippet.listing(in: lists.appState).rows.map(\.id) == [Self.open.uniqueIdentifier])
    }

    @Test("Bumps ask for one reload on the next turn, however many one turn made; a switch and a commit behind a lock ask too")
    func screeningChangesAskForOneReloadATurn() async throws {
        let counter = Counter()
        try await HiddenItemsSnippetReload.$reloadForTesting.withValue({ counter.count += 1 }) {
            let (lists, controller) = try world(locking: [])
            await turns()
            var last = counter.count
            lists.gate.noteSettingsChanged()
            lists.gate.noteSettingsChanged()
            #expect(counter.count == last, "it waits for the next turn")
            await turns()
            #expect(counter.count == last + 1, "two bumps in one turn: one reload")

            last = counter.count
            lists.gate.setLock(true, .alwaysHidden)
            await turns()
            #expect(counter.count > last, "a lock turned on")
            last = counter.count
            _ = ExplicitLayoutEdit.perform { controller.setSection(.alwaysHidden, identifier: Self.open.uniqueIdentifier) }
            await RevealLockFixture.yield { counter.count > last }
            #expect(counter.count > last, "a commit behind a lock")
        }
    }
}
