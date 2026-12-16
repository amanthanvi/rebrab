//
//  ShowMenuBarItemIntentTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppIntents
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// Uses the real picker, reveal gate and controller over a scratch layout, a scripted prompt and a no-op hider.
@MainActor
@Suite("Show Menu Bar Item", .serialized, .scratchDefaults)
struct ShowMenuBarItemIntentTests {
    /// As in AppSectionControlContext, ending a token releases only its grant. No menu ever opens.
    @MainActor
    private final class Context: SectionControlContext {
        let gate: RevealGate
        init(_ gate: RevealGate) { self.gate = gate }
        var liveItems: [MenuBarItem] { [] }
        var savedSectionOrder: [String: [String]] { [:] }
        var tempShowInterval: TimeInterval { 1 }
        func isMenuOpen(forItem _: String) async -> Bool { false }
        func hidingDidChange() {}
        func revealWillStart(alreadyRevealed _: Bool) {}
        func restoreOrder(revealing _: MenuBarSectionName) async {}
        func orderDidCommit() {}
        var lockedSections: Set<MenuBarSectionName> { gate.lockedSections }
        func isOpenedItem(_ key: String) -> Bool { gate.isOpenedItem(key) }
        func presentationEnded(_ key: String, grantID: UInt64?) {
            if let grantID { gate.endItemGrant(key, id: grantID) }
        }
    }

    private let lists: RevealLockListsWorld
    private let controller: RebrabSectionController
    private let item = LayoutEditorWorld.item("Lamp")

    init() throws {
        let lists = try RevealLockListsWorld()
        lists.world.seat([item], in: .hidden)
        controller = lists.installLive([(item.uniqueIdentifier, .hidden)])
        controller.context = Context(lists.gate)
        self.lists = lists
    }

    private var intent: ShowMenuBarItemIntent {
        let intent = ShowMenuBarItemIntent()
        intent.item = MenuBarItemEntity(id: item.uniqueIdentifier, name: "Saved item")
        return intent
    }

    private func perform(_ intent: ShowMenuBarItemIntent) async throws {
        try await ThawIntentError.$trustOverride.withValue(true) {
            try await withIntentAppState(lists.appState) {
                _ = try await intent.perform()
            }
        }
    }

    @Test("A saved, screened entity shows only its item after unlocking and schedules only its own concealment")
    func revealAndConceal() async throws {
        let key = item.canonicalIdentifier
        let held = controller.beginTemporaryItemReveal(key)
        defer { controller.endTemporaryItemReveal(key, token: held) }
        #expect(controller.unlockedPresenting.isEmpty)
        let saved = try await ThawIntentError.$trustOverride.withValue(true) {
            try await withIntentAppState(lists.appState) {
                try await RulesController.$override.withValue(.init(controller: controller)) {
                    let query = MenuBarItemEntityQuery()
                    #expect(try await query.suggestedEntities().isEmpty)
                    return try await query.entities(for: [item.uniqueIdentifier]).first
                }
            }
        }
        let show = ShowMenuBarItemIntent()
        show.item = try #require(saved)
        #expect(show.item.bundleIdentifier == nil && show.item.section == nil)
        try await perform(show)
        #expect(lists.script.asked == 1)
        #expect(controller.revealedSection == nil)
        #expect(controller.section(for: item) == .hidden)
        #expect(lists.appState.itemManager.menusOpenedByClick.isEmpty)
        let entries = try #require(controller.activeTemporaryReveals[key])
        let shown = try #require(entries.first { $0.token != held })
        defer { controller.endTemporaryItemReveal(key, token: shown.token) }
        let conceal = try #require(shown.concealTask)
        #expect(controller.unlockedPresenting == [key])
        #expect(entries.first { $0.token == held }?.concealTask == nil)
        let grantID = try #require(shown.grantID)
        #expect(lists.gate.itemGrants[key]?.map(\.id) == [grantID])
        #expect(lists.gate.isScreened(key))
        await conceal.value
        #expect(lists.gate.itemGrants.isEmpty)
        #expect(controller.unlockedPresenting.isEmpty)
        #expect(controller.activeTemporaryReveals[key]?.map(\.token) == [held])
    }

    @Test("A Visible item in overflow gets the temporary reveal without a lock prompt or a click")
    func visibleOverflow() async throws {
        let visible = LayoutEditorWorld.item("Overflow")
        lists.world.seat([visible])
        let recording = RecordingSectionController()
        recording.itemSections[visible.uniqueIdentifier] = .visible
        recording.effectivelyConcealedIdentifiers = [visible.canonicalIdentifier]
        lists.appState.menuBarManager.sectionController = recording
        let show = intent
        show.item = MenuBarItemEntity.make(visible, section: .visible, screened: false)
        try await perform(show)
        #expect(recording.temporaryReveals == [visible.uniqueIdentifier])
        #expect(recording.scheduledConceals == [visible.uniqueIdentifier])
        #expect(recording.shownSections.isEmpty && recording.sectionAssignments.isEmpty)
        #expect(lists.script.asked == 0 && lists.gate.itemGrants.isEmpty)
    }

    @Test("An item already shown stays untouched, and a stale or non-actionable choice never falls back to its section")
    func visibleAndUnavailable() async throws {
        let visible = LayoutEditorWorld.item("Shown")
        let spacer = try LayoutEditorWorld.spacer()
        lists.world.seat([visible, spacer])
        let show = intent
        show.item = MenuBarItemEntity.make(visible, section: .visible, screened: false)
        try await perform(show)
        show.item = MenuBarItemEntity(id: spacer.uniqueIdentifier, name: "Spacer")
        await #expect(throws: ThawIntentError.itemUnavailable) { try await perform(show) }
        show.item = MenuBarItemEntity(id: item.uniqueIdentifier, name: "Stale", bundleIdentifier: "com.example.Wrong")
        await #expect(throws: ThawIntentError.itemUnavailable) { try await perform(show) }
        lists.world.seat([], in: .hidden)
        await #expect(throws: ThawIntentError.itemUnavailable) { try await perform(intent) }
        lists.appState.menuBarManager.sectionController = InertSectionController()
        await #expect(throws: ThawIntentError.hidingUnavailable) { try await perform(intent) }
        #expect(lists.script.asked == 0)
        #expect(controller.activeTemporaryReveals.isEmpty && controller.revealedSection == nil)
    }

    @Test("Zen refuses before authentication and declining a reveal lock is a failed shortcut")
    func zenAndDismissal() async {
        lists.appState.menuBarManager.isZenModeActive = true
        await #expect(throws: ThawIntentError.zenModeIsOn) { try await perform(intent) }
        #expect(lists.script.asked == 0)
        lists.appState.menuBarManager.isZenModeActive = false
        lists.script.outcomes = [.dismissed]
        await #expect(throws: ThawIntentError.allowAtTheMac) { try await perform(intent) }
        #expect(lists.script.asked == 1)
        #expect(controller.activeTemporaryReveals.isEmpty && lists.gate.itemGrants.isEmpty)
    }

    enum Interruption: CaseIterable, Sendable {
        case cancel, zen, relock, replacedItem, replacedController, terminating
    }

    @Test("Changes during authentication discard a late grant and leave the independent hold alone", arguments: Interruption.allCases)
    func interrupted(_ change: Interruption) async throws {
        let key = item.canonicalIdentifier
        let held = controller.beginTemporaryItemReveal(key)
        defer { controller.endTemporaryItemReveal(key, token: held) }
        lists.script.holdsDialog = true
        let request = Task { try await perform(intent) }
        let asking = await lists.script.waitForHeldPrompt(1)
        #expect(asking)
        let manager = lists.appState.menuBarManager
        switch change {
        case .cancel: request.cancel()
        case .zen:
            manager.isZenModeActive = true
            lists.gate.noteZenStarted()
        case .relock: lists.gate.relockAndHide()
        case .replacedItem: lists.world.seat([LayoutEditorWorld.item(item.tag)], in: .hidden)
        case .replacedController: manager.sectionController = RecordingSectionController()
        case .terminating: lists.gate.markTerminating()
        }
        lists.script.release(.granted)
        lists.script.abort()
        if change == .cancel {
            await #expect(throws: CancellationError.self) { try await request.value }
        } else {
            await #expect(throws: ThawIntentError.self) { try await request.value }
        }
        #expect(lists.gate.itemGrants.isEmpty)
        #expect(controller.activeTemporaryReveals[key]?.map(\.token) == [held])
    }

    @Test("Loss of Accessibility at the prompt releases the new grant before presentation")
    func accessibilityRevoked() async {
        var trusted = true
        await #expect(throws: ThawIntentError.accessibilityOff) {
            try await intent.show(in: lists.appState) {
                guard trusted else { throw ThawIntentError.accessibilityOff }
                trusted = false
            }
        }
        #expect(lists.script.asked == 1)
        #expect(lists.gate.itemGrants.isEmpty && controller.activeTemporaryReveals.isEmpty)
    }
}
