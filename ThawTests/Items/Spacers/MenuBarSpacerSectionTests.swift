//
//  MenuBarSpacerSectionTests.swift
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
struct MenuBarSpacerSectionTests {
    @Test("Adding a sibling of a locked spacer uses only the clicking window’s grant", arguments: [false, true])
    func addInUnlockedPresentation(chip: Bool) async throws {
        let world = try FolderRestoreWorld()
        let app = world.appState
        let manager = app.spacerManager
        manager.performSetup(controller: world.controller)
        defer { manager.replaceSpacers([]) }
        let hidden = try #require(manager.addSpacer(in: .hidden, at: 0, order: [], undoManager: nil))
        try world.lock([.hidden], answering: [.granted])
        let gate = app.menuBarManager.revealGate
        let granted = UUID(), other = UUID()
        gate.presentationOpened(granted)
        gate.presentationOpened(other)
        defer { gate.presentationClosed(other) }
        await gate.unlockForPresentation([.hidden], presentationID: granted)
        app.layoutFeedback.announce = { _, _ in }
        app.layoutUndo.groupsByEvent = true
        defer { app.layoutUndo.removeAllActions() }

        func click(in host: UUID?) {
            if chip {
                let button = LayoutSpacerButton()
                button.appState = app
                button.presentationID = host
                button.addToVisible()
            } else {
                LayoutNewSpacer.addToVisible(appState: app, presentationID: host, undoManager: app.layoutUndo)
            }
        }

        RevealLockPresentationScope.$activeID.withValue(granted) { click(in: other) }
        #expect(manager.spacers == [hidden])
        #expect(app.layoutFeedback.refusal?.namesNothing == true)
        #expect(!app.layoutUndo.canUndo)
        app.layoutFeedback.clear()
        RevealLockPresentationScope.$activeID.withValue(other) { click(in: granted) }
        let visible = try #require(manager.spacers.last)
        #expect(manager.spacers.count == 2 && visible.id != hidden.id)
        #expect(world.controller.record.members(of: .hidden) == [hidden.identifier])
        #expect(world.controller.record.members(of: .visible) == [visible.identifier])
        #expect(manager.displayedIDs == [visible.id])
        #expect(app.layoutFeedback.refusal == nil)
        #expect(app.layoutUndo.undoActionName == MenuBarSpacerManager.addActionName)
        #expect(gate.isLocked(.hidden) && gate.isLocked(.hidden, for: other))
        gate.presentationClosed(granted)
        click(in: granted)
        #expect(manager.spacers == [hidden, visible])
        #expect(app.layoutFeedback.refusal?.namesNothing == true)
        #expect(world.script.asked == 1)
    }

    @Test("Each spacer follows its own section, including across a relaunch and nested reveals")
    func concealment() throws {
        let visible = MenuBarSpacer(), first = MenuBarSpacer(), second = MenuBarSpacer(), always = MenuBarSpacer()
        let descriptors = [visible, first, second, always]
        Defaults.set(try JSONEncoder().encode(descriptors), forKey: .menuBarSpacers)
        let controller = RebrabSectionController(context: nil, hider: QuietHider(), defaults: Defaults.store)
        controller.applyProfileLayout(itemSectionMap: [:], itemOrder: [
            "visible": [visible.identifier], "hidden": [second.identifier, first.identifier], "alwaysHidden": [always.identifier],
        ])
        let world = LayoutEditorWorld()
        let app = world.appState
        app.menuBarManager.sectionController = controller
        app.itemManager.appState = app
        let manager = app.spacerManager
        manager.performSetup(controller: controller)
        defer { manager.replaceSpacers([]) }
        #expect(manager.displayedIDs == [visible.id])
        let listing = app.itemManager.publishedListing(hider: controller, allowsAlwaysHidden: true)
        #expect(listing[.hidden].map(\.uniqueIdentifier) == [second.identifier, first.identifier])
        #expect(listing[.alwaysHidden].map(\.uniqueIdentifier) == [always.identifier])
        #expect(app.itemManager.itemCache.managedItems.isEmpty)
        controller.show(.hidden, reconcileBoundary: false, synchronizeOrder: false)
        #expect(manager.displayedIDs == [visible.id, first.id, second.id])
        controller.show(.alwaysHidden, reconcileBoundary: false, synchronizeOrder: false)
        #expect(manager.displayedIDs == Set(descriptors.map(\.id)))
        controller.hideRevealedSections()
        #expect(manager.displayedIDs == [visible.id])
        controller.setSection(.visible, identifier: second.identifier)
        #expect(manager.displayedIDs == [visible.id, second.id])
        #expect(SectionLayoutRecord.load(from: Defaults.store)?.members(of: .hidden) == [first.identifier])
    }

    @Test("A drop into Hidden creates one slot. Undo, redo and removal preserve order and appearance")
    func addRemoveUndo() throws {
        let controller = RebrabSectionController(context: nil, hider: QuietHider(), defaults: Defaults.store)
        let manager = MenuBarSpacerManager()
        manager.performSetup(controller: controller)
        defer { manager.replaceSpacers([]) }
        let undo = UndoManager()
        undo.groupsByEvent = false
        let first = try #require(manager.addSpacer(in: .hidden, at: 0, order: [], undoManager: nil))
        undo.beginUndoGrouping()
        let second = try #require(manager.addSpacer(in: .hidden, at: 0, order: [first.identifier], undoManager: undo))
        undo.endUndoGrouping()
        #expect(controller.record.members(of: .hidden) == [second.identifier, first.identifier])
        #expect(manager.displayedIDs.isEmpty)
        undo.undo()
        #expect(controller.record.members(of: .hidden) == [first.identifier])
        #expect(manager.spacers == [first])
        undo.redo()
        #expect(controller.record.members(of: .hidden) == [second.identifier, first.identifier])
        undo.beginUndoGrouping()
        manager.setColor(NSColor.systemRed.cgColor, for: second.id, undoManager: undo)
        undo.endUndoGrouping()
        #expect(manager.spacers.last?.color != nil)
        undo.undo()
        #expect(manager.spacers.last?.color == nil)
        undo.redo()
        manager.setWidth(88, for: second.id)
        manager.setContent(.text("Desk"), for: second.id, undoManager: nil)
        let expected = manager.spacers
        undo.beginUndoGrouping()
        manager.removeSpacer(id: second.id, undoManager: undo)
        undo.endUndoGrouping()
        #expect(controller.record.assignedSection(of: second.identifier) == nil)
        undo.undo()
        #expect(manager.spacers == expected)
        #expect(controller.record.members(of: .hidden) == [second.identifier, first.identifier])
        #expect(manager.displayedIDs.isEmpty)
    }

    @Test("Profiles and backups round-trip multiple withdrawn spacers and replace them only at commit")
    func restore() throws {
        let first = MenuBarSpacer(width: 88, content: .text("Desk")), second = MenuBarSpacer(width: 28)
        let earlier = "com.stonerl.Thaw:\(MenuBarSpacerIdentity.legacyAutosavePrefix)\(first.id.uuidString)"
        let map = [earlier: "hidden", second.identifier: "hidden"]
        let order = ["hidden": [second.identifier, earlier]]
        let profile = MenuBarLayoutSnapshot(
            savedSectionOrder: order, pinnedHiddenBundleIDs: [], pinnedAlwaysHiddenBundleIDs: [], customNames: [:],
            itemSectionMap: map, itemOrder: order, spacers: [first, second], imported: true
        )
        let decoded = try JSONDecoder().decode(MenuBarLayoutSnapshot.self, from: JSONEncoder().encode(profile))
        let backup = LayoutBackup(created: .now, reason: .beforeRestore, build: "test", itemSectionMap: map, itemOrder: order, spacers: decoded.spacers)
        let world = LayoutEditorWorld()
        let app = world.appState
        let controller = RebrabSectionController(context: nil, hider: QuietHider(), defaults: Defaults.store)
        app.menuBarManager.sectionController = controller
        app.itemManager.appState = app
        let manager = app.spacerManager
        manager.performSetup(controller: controller)
        defer { manager.replaceSpacers([]) }
        #expect(decoded.spacers == [first, second])
        #expect(decoded.spacerInput.allowsCommit(to: manager))
        #expect(LayoutBackups.validate(backup, knownSpacerIDs: []))
        #expect(LayoutBackups.coverage(of: backup, listed: [first.identifier, second.identifier]).absent == 0)
        #expect(LayoutBackups.coverage(of: backup, listed: [second.identifier]).absent == 1)
        let request = try #require(LayoutBackups.restoreLayout(backup, appState: app, places: { _ in [:] })())
        #expect(request.input.descriptors == decoded.spacers)
        #expect(manager.spacers.isEmpty)
        ExplicitLayoutEdit.perform {
            _ = app.itemManager.commitProfile(groups: .leave, itemSectionMap: request.itemSectionMap, itemOrder: request.itemOrder, to: controller, input: request.input)
        }
        #expect(manager.spacers == [first, second])
        #expect(manager.displayedIDs.isEmpty)
        #expect(controller.record.members(of: .hidden) == [second.identifier, first.identifier])
        var changed = backup
        changed.spacers?[0].width = 42
        #expect(!backup.sameLayout(as: changed))
        #expect(!LayoutBackups.Outcome(keysWritten: 0, sectionsChanged: 0, absent: 0, spacersChanged: true).changedNothing)
        changed.spacers = [first, first]
        #expect(!LayoutBackups.validate(changed))
        #expect(!MenuBarSpacer.validForImport((0 ... MenuBarSpacer.importLimit).map { _ in MenuBarSpacer() }))
        manager.committingSpacers(nil) {}
        #expect(manager.spacers == [first, second])
        manager.committingSpacers([]) {}
        #expect(manager.spacers.isEmpty)
    }

    @Test("Unrecognized bytes survive setup, add and profile replacement")
    func unreadableDescriptors() {
        let data = Data("not a descriptor list".utf8)
        Defaults.set(data, forKey: .menuBarSpacers)
        let manager = MenuBarSpacerManager()
        manager.performSetup()
        manager.addSpacer()
        #expect(!manager.replaceSpacers([MenuBarSpacer()]))
        #expect(manager.spacers.isEmpty)
        #expect(manager.lastPersistenceFailure != nil)
        #expect(Defaults.data(forKey: .menuBarSpacers) == data)
    }

    @Test("A differently typed defaults value is held as unreadable and survives setup")
    func malformedDefaults() throws {
        Defaults.set("unknown", forKey: .menuBarSpacers)
        let manager = MenuBarSpacerManager()
        manager.performSetup()
        manager.addSpacer()
        #expect(!manager.canEdit)
        #expect(throws: CocoaError.self) { try manager.capturedSpacers() }
        #expect(Defaults.string(forKey: .menuBarSpacers) == "unknown")
    }

    private final class QuietHider: SectionHiding {
        let unavailableReason: String? = nil
        let isPerApp = false
        let perAppHidden: Set<String> = []
        let perAppUntracked: Set<String> = []
        let perAppChangedExternally: Set<String> = []
        func userWantsHidden(_ owners: Set<String>) { #expect(owners.isDisjoint(with: ThawMenuBarIdentity.ownedBundleIdentifiers)) }
        func apply(_ plan: HidingPlan, presenting _: Set<String>) async -> HidingApplyOutcome { .applied(plan) }
    }
}
