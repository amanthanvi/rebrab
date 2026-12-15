//
//  SwapRecoveryCallerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// What Restore Original Layout, Reset Settings, Rebuild and a profile's commit do with a swap they can't trade back or
/// end (wringer 01#3): the swap is kept, and only Restore's journal work goes on without it.
@MainActor
@Suite("Swap recovery callers", .serialized, .scratchDefaults, .barReadable)
struct SwapRecoveryCallerTests {
    private static let a = "com.example.a:A", w = "com.example.w:W"
    private static let before = [a: "visible", w: "hidden"]
    private static let swappedMap = [a: "hidden", w: "visible"]
    private static let swappedOrder = ["visible": [w], "hidden": [a]]

    private static func memory() -> SwapMemory {
        var memory = SwapMemory(sectionsBefore: before, sectionsSwapped: swappedMap, orderBefore: ["visible": [a], "hidden": [w]])
        memory.phase = .swapped
        return memory
    }

    /// Defaults that stop saving the section record when told to, as a record that doesn't persist.
    private final class RecordDroppingDefaults: UserDefaults {
        var dropsRecord = false

        override func set(_ value: Any?, forKey defaultName: String) {
            if dropsRecord, defaultName == SectionLayoutRecord.defaultsKey { return }
            super.set(value, forKey: defaultName)
        }
    }

    private static func droppingDefaults() throws -> (RecordDroppingDefaults, String) {
        let name = "SwapRecoveryCallerTests-\(UUID().uuidString)"
        let defaults = try #require(RecordDroppingDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return (defaults, name)
    }

    private static func isSwapKept(_ error: LayoutBackups.RestoreError) -> Bool {
        if case .swapKept = error { return true }
        return false
    }

    private func swappedApp(_ controller: any MenuBarSectionControlling) -> AppState {
        let appState = AppState()
        appState.itemManager.appState = appState
        appState.menuBarManager.sectionController = controller
        Self.memory().save()
        appState.menuBarManager.swap.isSwapped = true
        return appState
    }

    // MARK: Restore Original Layout

    @Test("Restore Original Layout restores its journal whether the swap was traded back, kept for later or refused")
    func restoreOriginalProceedsOnRefusedAndInertSwapBack() async {
        for swap in [SwapBackResult.done, .keptForLater, .refused("the reason")] {
            var restored = false
            let report = await MenuBarControlSession.restoreTradingSwapBack(tradeBack: { swap }) {
                restored = true
                return MenuBarController.RestoreReport()
            }
            #expect(restored, "the journal's restore runs after \(swap)")
            if case .refused = swap {
                #expect(report.failures.count == 1 && report.failures[0].contains("the reason"), "Restore and Quit stays open and says why")
            } else {
                #expect(report.failures.isEmpty)
            }
        }
        // An inert controller keeps a saved swap for later, and has nothing to keep without one.
        let appState = swappedApp(InertSectionController())
        #expect(await appState.menuBarManager.tradeSwapBack(appState: appState) == .keptForLater)
        #expect(SwapMemory.load() == Self.memory() && appState.menuBarManager.isSwapped)
        SwapMemory.clear()
        appState.menuBarManager.swap.isSwapped = false
        #expect(await appState.menuBarManager.tradeSwapBack(appState: appState) == .done)
    }

    /// A bar that draws only the Clock: a restore reads it and has nothing of its own to fail.
    private struct ClockOnlyBar: BarReading {
        func snapshot() throws -> MenuBarSnapshot {
            MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [
                DrawnItem(kind: .systemItem, frame: CGRect(x: 1557, y: 0, width: 151, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.clock"),
            ])
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot { try snapshot() }
    }

    @Test("Restore and Quit lists a refused trade back among its failures and stays running; under a write scope, with no alert")
    func restoreAndQuitStaysOnARefusedTradeBackUnderAScope() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "SwapRecoveryCallerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let control = MenuBarController(
            stateDirectory: directory, preferences: InMemoryPreferences(), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: ClockOnlyBar(), requiresGrants: false
        )
        let suites = ScratchSuites(prefix: "SwapRecoveryCallerTests")
        let session = MenuBarControlSession(mechanism: MenuBarMechanism(testing: control, modeDefaults: suites.store()))
        var quit = false
        var shown: [[String]] = []
        session.terminate = { quit = true }
        session.presentRestoreFailure = { shown.append($0) }
        session.runningApplicationsForCoexistence = { [] }
        session.tradeSwapBack = { _ in .refused("the reason") }
        let failure = "Rebrab kept the swap because the swapped sections couldn’t be traded back: the reason."
        let scope: Set<String> = ["com.example.fixture"]

        let report = await TestingWriteScope.$locations.withValue(scope) { await session.restoreOriginalLayout() }
        #expect(report.failures == [failure], "the journal has nothing to fail: the refusal is the one failure")

        await TestingWriteScope.$locations.withValue(scope) { await session.restoreAndQuit() }
        #expect(!quit && shown.isEmpty, "a scoped copy stays running and shows no alert (#464)")

        await session.restoreAndQuit()
        #expect(!quit && shown == [[failure]], "unscoped, it stays and says why")

        session.tradeSwapBack = { _ in .done }
        await TestingWriteScope.$locations.withValue(scope) { await session.restoreAndQuit() }
        #expect(quit, "with the swap traded back, the scoped Restore and Quit quits")
    }

    // MARK: Reset Settings

    @Test("Reset Settings says whether the swap was traded back, kept for later, or kept after a refusal")
    func resetSettingsSurfacesPartialOutcomeWhenSwapBackRefused() async throws {
        var messages: [String] = []
        for swap in [SwapBackResult.done, .keptForLater, .refused("the reason")] {
            let performer = ToolsTaskPerformer(
                waitForMoves: {},
                resetSettings: { swap },
                rebuildSavedLayout: { throw LayoutBackups.RestoreError.cancelled },
                forgetStrandedRepairs: {},
                restartMenuBar: {},
                resetPermissions: { "" },
                chooseReducedMode: {},
                openRecovery: {},
                writeItemList: { FileManager.default.temporaryDirectory },
                restoreBackup: { _ in throw LayoutBackups.RestoreError.cancelled },
                relaunch: {},
                quit: {}
            )
            try await performer.perform(.run(.resetSettings)) { event in
                if case let .message(text) = event { messages.append(text) }
            }
        }
        try #require(messages.count == 3)
        #expect(messages[0] == "Settings were reset to defaults.")
        #expect(messages[1].contains("kept") && messages[1] != messages[0])
        #expect(messages[2].contains("the reason") && messages[2].contains("kept the swap"))
    }

    // MARK: Rebuild Saved Layout

    @Test("Rebuild Saved Layout refuses on a swap it can't trade back, writing nothing and keeping the swap")
    func rebuildRefusesOnAKeptSwap() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SwapRecoveryCallerTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let controller = RecordingSectionController(order: [.visible: [Self.w], .hidden: [Self.a]])
        controller.sectionAssignment = [Self.w: .visible, Self.a: .hidden]
        let appState = swappedApp(controller)
        let corrupt = Data("{not json".utf8)
        Defaults.store.set(corrupt, forKey: SwapMemory.defaultsKey)
        let reason = try #require(SwapController.unusableReason(.corrupt))
        await #expect(throws: LayoutBackups.RestoreError.swapKept(reason)) {
            _ = try await LayoutBackups.withTestPreimage {
                try await LayoutBackups.rebuild(appState: appState, folder: folder, preflight: {}) { _ in [:] }
            }
        }
        #expect(controller.commitScopes.isEmpty, "nothing committed over the swap")
        #expect(Defaults.store.data(forKey: SwapMemory.defaultsKey) == corrupt && appState.menuBarManager.isSwapped)

        let inert = swappedApp(InertSectionController())
        let kept = await #expect(throws: LayoutBackups.RestoreError.self) {
            _ = try await LayoutBackups.withTestPreimage {
                try await LayoutBackups.rebuild(appState: inert, folder: folder, preflight: {}) { _ in [:] }
            }
        }
        #expect(kept.map(Self.isSwapKept) == true, "an inert controller's kept swap refuses Rebuild too")
        #expect(SwapMemory.load() == Self.memory())
    }

    // MARK: A profile's or a reset's commit

    @Test("A profile or reset committed on an inert controller, or not saved, leaves the swap; a saved one ends it")
    func inertCommitDoesNotClearSwapState() throws {
        let inertApp = swappedApp(InertSectionController())
        let inert = inertApp.menuBarManager.sectionController
        inertApp.itemManager.commitProfileLayout(itemSectionMap: Self.before, itemOrder: ["visible": [Self.a], "hidden": [Self.w]], to: inert)
        #expect(SwapMemory.load() == Self.memory() && inertApp.menuBarManager.isSwapped)
        inertApp.itemManager.resetControllerAssignment(to: [:], controller: inert)
        #expect(SwapMemory.load() == Self.memory() && inertApp.menuBarManager.isSwapped)

        let (defaults, name) = try Self.droppingDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let controller = RebrabSectionController(context: nil, hider: ListingHider(), defaults: defaults, ownBundleIDs: [])
        let app = swappedApp(controller)
        app.itemManager.commitProfileLayout(itemSectionMap: Self.before, itemOrder: ["visible": [Self.a], "hidden": [Self.w]], to: controller)
        #expect(SwapMemory.load() == nil && !app.menuBarManager.isSwapped, "a saved replacement ends the swap")

        Self.memory().save()
        app.menuBarManager.swap.isSwapped = true
        defaults.dropsRecord = true
        app.itemManager.commitProfileLayout(itemSectionMap: Self.swappedMap, itemOrder: Self.swappedOrder, to: controller)
        #expect(controller.sectionAssignment[Self.a] == .hidden, "the controller took the layout")
        #expect(SectionLayoutRecord.load(from: defaults)?.assignment[Self.a] == .visible, "but didn't save it")
        #expect(SwapMemory.load() == Self.memory() && app.menuBarManager.isSwapped, "so the swap stays")
    }

    // MARK: The live check

    @Test("The live check reads the record back from the controller's defaults: a trade back it didn't save keeps the swap")
    func liveTradeBackKeepsTheSwapWhenTheRecordIsNotSaved() async throws {
        let (defaults, name) = try Self.droppingDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let controller = RebrabSectionController(context: nil, hider: ListingHider(), defaults: defaults, ownBundleIDs: [])
        ExplicitLayoutEdit.perform {
            controller.applyProfileLayout(itemSectionMap: Self.swappedMap, itemOrder: Self.swappedOrder)
        }
        let swappedRecord = SwapSections.TradeBack(sectionMap: Self.swappedMap, order: Self.swappedOrder)
        #expect(SwapEnvironment.verifyCommitted(swappedRecord, controller: controller))
        #expect(!SwapEnvironment.verifyCommitted(swappedRecord, controller: InertSectionController()))
        #expect(!SwapEnvironment.verifyCommitted(swappedRecord, controller: nil))

        let appState = swappedApp(controller)
        defaults.dropsRecord = true
        #expect(await appState.menuBarManager.tradeSwapBack(appState: appState) == .refused(SwapController.unsavedReason))
        #expect(controller.sectionAssignment[Self.a] == .visible, "the commit ran")
        #expect(appState.menuBarManager.isSwapped && SwapMemory.load()?.phase == .swapped, "the swap is kept")
        #expect(SectionLayoutRecord.load(from: defaults)?.assignment[Self.a] == .hidden, "the saved record is still swapped")
    }
}
