//
//  SpacerAssignmentCommitTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

@MainActor
@Suite(.scratchDefaults)
struct SpacerAssignmentCommitTests {
    private let other = "com.example.existing:Item"

    private func descriptors() throws -> [UUID] {
        let spacers = [MenuBarSpacer(), MenuBarSpacer(), MenuBarSpacer()]
        Defaults.set(try JSONEncoder().encode(spacers), forKey: .menuBarSpacers)
        return spacers.map(\.id)
    }

    private func current(_ id: UUID) -> String {
        "\(ThawMenuBarIdentity.bundleIdentifier):\(MenuBarSpacerIdentity.autosavePrefix)\(id.uuidString)"
    }

    private func legacy(_ id: UUID) -> String {
        "com.stonerl.Thaw:\(MenuBarSpacerIdentity.legacyAutosavePrefix)\(id.uuidString)"
    }

    @Test("Load and startup keep the record until an explicit Layout edit strips two spacers")
    func correctsOnlyAnExplicitLayoutEdit() async throws {
        let ids = try descriptors()
        let hidden = current(ids[0]), alwaysHidden = current(ids[1]), visible = current(ids[2])
        let oldAlias = legacy(ids[2])
        var saved = SectionLayoutRecord(savedOrder: ["visible": [visible], "hidden": [hidden, other, oldAlias]])
        saved.setSection(.alwaysHidden, identifier: hidden)
        saved.setSection(.hidden, identifier: alwaysHidden)
        saved.setSection(.alwaysHidden, identifier: alwaysHidden)
        saved.save(to: Defaults.store)
        let world = LayoutEditorWorld()
        let context = AppSectionControlContext(appState: world.appState, revealAttribution: RevealAttribution())
        let controller = RebrabSectionController(context: context, hider: QuietHider(), defaults: Defaults.store)
        world.appState.menuBarManager.sectionController = controller

        controller.start()
        await controller.applyNow()
        #expect(controller.record == saved)
        #expect(SectionLayoutRecord.load(from: Defaults.store) == saved)
        #expect(controller.record.departed?[hidden]?[.hidden] != nil)

        ExplicitLayoutEdit.perform {
            controller.setSectionOrder([other], for: .hidden)
            #expect(SpacerOrderProtection.current?.onlyCorrection == true)
        }
        #expect(controller.record.members(of: .visible) == [visible])
        #expect(controller.record.members(of: .hidden) == [other, oldAlias])
        #expect(controller.record.members(of: .alwaysHidden).isEmpty)
        #expect(controller.record.departed?[hidden] == nil)
        #expect(controller.record.departed?[alwaysHidden] == nil)
        #expect(controller.section(for: hidden) == .visible && controller.section(for: alwaysHidden) == .visible)
        let corrected = controller.record
        ExplicitLayoutEdit.perform { controller.setSectionOrder([other], for: .hidden) }
        withExtendedLifetime(world) {}
        #expect(controller.record == corrected)
    }

    @Test("Layout undo cannot reinstate a concealed spacer assignment")
    func undoCannotConcealTheSpacerAgain() throws {
        let ids = try descriptors()
        let spacer = LayoutEditorWorld.item(MenuBarItemTag(namespace: .thaw, title: MenuBarSpacerIdentity.autosavePrefix + ids[0].uuidString))
        let neighbor = LayoutEditorWorld.item("Neighbor")
        SectionLayoutRecord(savedOrder: ["hidden": [spacer.uniqueIdentifier, neighbor.uniqueIdentifier]]).save(to: Defaults.store)
        let controller = RebrabSectionController(context: nil, hider: QuietHider(), defaults: Defaults.store)
        let world = LayoutEditorWorld()
        world.appState.menuBarManager.sectionController = controller
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        LayoutBarKeyboard.applySectionOrder(
            [neighbor], previousOrder: [spacer, neighbor], section: .hidden, appState: world.appState,
            undoManager: undo, actionName: "Reorder"
        )
        undo.endUndoGrouping()
        #expect(undo.canUndo)
        undo.undo()
        #expect(controller.record.members(of: .hidden) == [neighbor.canonicalIdentifier])
        #expect(controller.record.assignedSection(of: spacer.uniqueIdentifier) == nil)
    }

    @Test("The profile map wins across aliases and preserves the authored Visible slot")
    func mapWinsAndUnprovedIDsSurvive() throws {
        let ids = try descriptors()
        let hidden = current(ids[0]), visible = current(ids[1]), visibleAlias = legacy(ids[1])
        let foreign = "com.example.other:\(MenuBarSpacerIdentity.autosavePrefix)\(ids[0].uuidString)"
        let missing = current(UUID()), generic = "\(ThawMenuBarIdentity.bundleIdentifier):Item-0"
        let map = [hidden: "hidden", visible: "visible"]
        let order = ["visible": [other, visible, legacy(ids[0])], "hidden": [visibleAlias, foreign, missing, generic]]
        let controller = RebrabSectionController(context: nil, hider: QuietHider(), defaults: Defaults.store)

        let preview = controller.previewProfile(itemSectionMap: map, itemOrder: order, input: .imported)
        let receipt = ExplicitLayoutEdit.perform { controller.commitProfileLayout(itemSectionMap: map, itemOrder: order, input: .imported) }
        #expect(receipt.record == preview.record)
        #expect(receipt.corrected == [ids[0], ids[1]])
        #expect(receipt.allowedMoves([hidden, legacy(ids[0]), visible, other]) == [other])
        #expect(controller.record.members(of: .visible) == [other, visible])
        #expect(controller.record.members(of: .hidden) == [foreign, missing, generic])
        #expect(controller.record.assignedSection(of: hidden) == nil)
    }

    @Test("Restore and Rebuild report a correction without writing order keys", arguments: [false, true])
    func repairUsesTheExplicitCorrection(rebuild: Bool) async throws {
        Defaults.set(false, forKey: .confirmProfileSwitches)
        let ids = try descriptors()
        let hidden = current(ids[0]), visible = current(ids[1])
        let originalOrder = ["hidden": [hidden], "visible": [visible]]
        SectionLayoutRecord(savedOrder: originalOrder).save(to: Defaults.store)
        let controller = RebrabSectionController(context: nil, hider: QuietHider(), defaults: Defaults.store)
        let world = LayoutEditorWorld()
        let appState = world.appState
        appState.itemManager.appState = appState
        appState.menuBarManager.sectionController = controller
        let folder = FileManager.default.temporaryDirectory.appending(path: "spacer-repair-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = backup(["hidden": [legacy(ids[0])], "visible": [visible]])
        let targetURL = try #require(try LayoutBackups.save(target, in: folder))
        let requests = LayoutBackups.BackupRequests()
        requests.seed = backup(originalOrder)
        let outcome = try await LayoutBackups.$asked.withValue(requests) {
            if rebuild { return try await LayoutBackups.rebuild(appState: appState, folder: folder, preflight: {}) { _ in [:] } }
            return try await LayoutBackups.restore(targetURL, appState: appState, folder: folder, preflight: {}) { _ in [:] }
        }
        #expect(outcome.spacersKeptVisible == 1 && outcome.keysWritten == 0)
        #expect(controller.record.members(of: .visible) == [visible])
        #expect(controller.record.members(of: .hidden).isEmpty)
        let summary = rebuild ? LayoutBackups.summary(of: outcome) : LayoutBackups.restoreSummary(of: outcome)
        #expect(summary.components(separatedBy: SpacerAssignmentResolver.notice).count == 2)
        #expect(LayoutBackups.load(targetURL, in: folder)?.itemOrder == target.itemOrder)
        withExtendedLifetime(world) {}
    }

    @Test("Backup validation admits only a proved legacy spacer alias")
    func repairBackupAllowsExactlyTheProvedAlias() throws {
        let ids = try descriptors()
        #expect(LayoutBackups.validate(backup(["hidden": [legacy(ids[0])]])))
        #expect(!LayoutBackups.validate(backup(["hidden": [legacy(UUID())]])))
        #expect(!LayoutBackups.validate(backup(["hidden": ["com.stonerl.Thaw:Thaw.ControlItem.other"]])))
        #expect(!LayoutBackups.validate(backup(["hidden": ["com.example.other:\(MenuBarSpacerIdentity.legacyAutosavePrefix)\(ids[0].uuidString)"]])))
    }

    @Test("A mixed plan may write other keys but cannot respace a corrected spacer")
    func writerRefusesCollateralSpacerChanges() throws {
        let id = UUID()
        let app = try #require(OrderWriteOrigin.ownLocation)
        let spacer = ItemKey.status(location: app, name: MenuBarSpacerIdentity.autosavePrefix + id.uuidString)
        let legitimate = ItemKey.status(location: "com.example.other", name: "Other")
        let adjustment = PositionChange(key: legitimate, from: 400, to: 500)
        let drift = PositionChange(key: spacer, from: 300, to: 350)
        try ExplicitLayoutEdit.perform {
            SpacerOrderProtection.current?.protect([id])
            #expect(throws: MechanismPositionStore.RespacesFixedKey.self) { try MechanismPositionStore.permittedChanges([adjustment, drift]) }
            let permitted = try MechanismPositionStore.permittedChanges([adjustment])
            #expect(permitted == [adjustment])
        }
        try ExplicitLayoutEdit.perform {
            let permitted = try MechanismPositionStore.permittedChanges([drift])
            #expect(permitted == [drift], "a later explicit Visible reorder is allowed")
        }
    }

    @Test("A concealed order excludes the local spacer and keeps the same title from another app")
    func concealedOrderExcludesOnlyTheLocalSpacer() {
        let id = UUID(), manager = MenuBarItemManager()
        let title = MenuBarSpacerIdentity.autosavePrefix + id.uuidString
        let spacer = LayoutEditorWorld.item(MenuBarItemTag(namespace: .thaw, title: title))
        let other = LayoutEditorWorld.item(MenuBarItemTag(namespace: .string("com.example.other"), title: title))
        #expect(manager.concealedOrderIdentifiers([spacer, other], spacerIDs: [id]) == [other.uniqueIdentifier])
    }

    @Test("Swap and Swap Back use the same assignment refusal for live and listed-only own items")
    func swapRefusesOwnItems() throws {
        let ids = try descriptors()
        let titles = ids.prefix(2).map { MenuBarSpacerIdentity.autosavePrefix + $0.uuidString }
            + [GroupFolders.autosavePrefix + UUID().uuidString, "Item-0"]
        let backend = RebrabMenuBarBackend()
        let own = titles.map { LayoutEditorWorld.item(MenuBarItemTag(namespace: .thaw, title: $0)) }
        for item in own {
            #expect(!SwapEnvironment.canHide(item.uniqueIdentifier, item: item, backend: backend))
            #expect(!SwapEnvironment.canHide("com.example.before:Earlier", item: item, backend: backend))
            #expect(!SwapEnvironment.canHide(item.uniqueIdentifier, item: nil, backend: backend))
        }
        let other = LayoutEditorWorld.item("Swappable")
        #expect(SwapEnvironment.canHide(other.uniqueIdentifier, item: other, backend: backend))
        #expect(SwapEnvironment.canHide(other.uniqueIdentifier, item: nil, backend: backend))

        let ownIDs = own.map(\.uniqueIdentifier)
        let listed = Dictionary(uniqueKeysWithValues: own.dropLast().map { ($0.uniqueIdentifier, $0) })
        let canHide = { (identifier: String) in SwapEnvironment.canHide(identifier, item: listed[identifier], backend: backend) }
        let incoming = "com.example.incoming:Item"
        let order = ["visible": ownIDs + [other.uniqueIdentifier], "hidden": [incoming]]
        let swapped = MenuBarManager.transmutedOrder(order, canHide: canHide)
        #expect(swapped["visible"] == [incoming] + ownIDs && swapped["hidden"] == [other.uniqueIdentifier])
        let layout = SwapLayout(sectionMap: MenuBarManager.sectionMap(for: swapped), order: swapped)
        let back = SwapController.groupsTraded(layout, canHide: canHide)
        #expect(back.order["visible"] == [other.uniqueIdentifier] + ownIDs && back.order["hidden"] == [incoming])
    }

    @Test("A local profile or Rebuild keeps a former-build alias and preserves an unrelated return slot")
    func localRebuildKeepsAliasAndDepartedSlot() async throws {
        let ids = try descriptors()
        let alias = legacy(ids[0]), spacer = current(ids[1])
        let left = "com.example.left:Left", right = "com.example.right:Right"
        var saved = SectionLayoutRecord(savedOrder: ["visible": [left, other, right], "hidden": [alias, spacer]])
        saved.setSection(.alwaysHidden, identifier: other)
        let slot = try #require(saved.departed?[other]?[.visible])
        saved.save(to: Defaults.store)
        let world = LayoutEditorWorld()
        let appState = world.appState
        appState.itemManager.appState = appState
        let controller = RebrabSectionController(context: nil, hider: QuietHider(), defaults: Defaults.store)
        appState.menuBarManager.sectionController = controller

        let order = OrderRecording.savedOrder(from: controller.sectionItemOrder)
        let map = controller.sectionAssignment.mapValues(\.rawValue)
        #expect(controller.previewProfile(itemSectionMap: map, itemOrder: order).record.assignedSection(of: alias) == .hidden)
        #expect(controller.previewProfile(itemSectionMap: map, itemOrder: order, input: .imported).record.assignedSection(of: alias) == nil)

        let folder = FileManager.default.temporaryDirectory.appending(path: "spacer-rebuild-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let requests = LayoutBackups.BackupRequests()
        requests.seed = backup(["visible": [left, right]])
        let outcome = try await LayoutBackups.$asked.withValue(requests) {
            try await LayoutBackups.rebuild(appState: appState, folder: folder, preflight: {}) { _ in [:] }
        }
        #expect(outcome.spacersKeptVisible == 1)
        #expect(controller.record.assignedSection(of: alias) == .hidden)
        #expect(controller.record.departed?[other]?[.visible] == slot)
        controller.setSection(.visible, identifier: other)
        #expect(controller.record.members(of: .visible) == [left, other, right])
        withExtendedLifetime(world) {}
    }

    @Test("Restore refuses when the old spacer loses its proof before the apply lane")
    func restoreRechecksTheAliasInTheLane() async throws {
        let ids = try descriptors()
        let saved = SectionLayoutRecord(savedOrder: ["visible": [other]])
        saved.save(to: Defaults.store)
        let world = LayoutEditorWorld()
        let appState = world.appState
        appState.itemManager.appState = appState
        let controller = RebrabSectionController(context: nil, hider: QuietHider(), defaults: Defaults.store)
        appState.menuBarManager.sectionController = controller
        let folder = FileManager.default.temporaryDirectory.appending(path: "spacer-proof-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try #require(try LayoutBackups.save(backup(["hidden": [legacy(ids[0])]]), in: folder))
        let requests = LayoutBackups.BackupRequests()
        requests.seed = backup(["visible": [other]])
        await LayoutBackups.$asked.withValue(requests) {
            await #expect(throws: LayoutBackups.RestoreError.spacerAliasUnproved) {
                try await LayoutBackups.restore(url, appState: appState, folder: folder, preflight: {
                    Defaults.store.removeObject(forKey: Defaults.Key.menuBarSpacers.rawValue)
                }) { _ in [:] }
            }
        }
        #expect(controller.record == saved)
        withExtendedLifetime(world) {}
    }

    @Test("Omitted concealed spacers lose their own return slots without calling an order pass")
    func omittedSpacerLosesItsConcealedReturnSlot() async throws {
        let ids = try descriptors()
        let spacer = current(ids[0])
        let neighbor = "com.example.neighbor:Neighbor"
        var saved = SectionLayoutRecord(savedOrder: ["visible": [other, neighbor], "alwaysHidden": [spacer]])
        saved.setSection(.hidden, identifier: spacer)
        saved.setSection(.alwaysHidden, identifier: other)
        saved.save(to: Defaults.store)
        let controller = RebrabSectionController(context: nil, hider: QuietHider(), defaults: Defaults.store)
        let order = ["visible": [neighbor], "alwaysHidden": [other]]
        let manager = MenuBarItemManager()
        let edit = manager.prepareProfileEdit(itemSectionMap: [:], itemOrder: order, controller: controller, override: nil, input: .local)
        #expect(saved.departed?[spacer]?[.alwaysHidden] != nil)
        let didRun = await edit.apply(
            concealed: [.alwaysHidden],
            commit: { controller.commitProfileLayout(itemSectionMap: [:], itemOrder: order) },
            shouldApplyOrder: { SpacerOrderProtection.current?.onlyCorrection != true },
            applyVisible: { Issue.record("The omitted spacer must not cause a Visible order pass") },
            writeConcealed: { _ in Issue.record("The omitted spacer must not cause a concealed write") }
        )
        #expect(!didRun)
        #expect(controller.record.departed?[spacer]?[.alwaysHidden] == nil)
        #expect(controller.record.departed?[other]?[.visible] == saved.departed?[other]?[.visible])
    }

    private func backup(_ order: [String: [String]]) -> LayoutBackup {
        LayoutBackups.backup(
            itemSectionMap: [:], itemOrder: order, pinnedHidden: [], pinnedAlwaysHidden: [],
            table: nil, reason: .beforeProfileApply, build: "test"
        )
    }

    private final class QuietHider: SectionHiding {
        let unavailableReason: String? = nil
        let isPerApp = false
        let perAppHidden: Set<String> = []
        let perAppUntracked: Set<String> = []
        let perAppChangedExternally: Set<String> = []

        func userWantsHidden(_: Set<String>) { /* This fixture has no external visibility state. */ }

        func apply(_ plan: HidingPlan, presenting _: Set<String>) async -> HidingApplyOutcome { .applied(plan) }
    }
}
