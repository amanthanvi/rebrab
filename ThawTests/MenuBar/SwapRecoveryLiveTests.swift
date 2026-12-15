//
//  SwapRecoveryLiveTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarModel
import Testing
@testable import Thaw

/// The swap's recovery through the live environment and the real section controller, whose record is read back from
/// its own defaults (wringer 01#3, R462 S1, S3, F1 and F2). Only the bar reads are stood in for: a hosted test has no
/// menu bar.
@MainActor
@Suite("Swap recovery live path", .serialized, .scratchDefaults, .barReadable)
struct SwapRecoveryLiveTests {
    /// a and w trade places; v stays in Visible, so its order can change.
    private static let a = "com.example.a:A", w = "com.example.w:W", v = "com.example.v:V"
    private static let swappedMap = [a: "hidden", w: "visible", v: "visible"]
    private static let swappedOrder = ["visible": [v, w], "hidden": [a]]

    /// Defaults that stop saving the section record when told to, as a record that doesn't persist.
    private final class RecordDroppingDefaults: UserDefaults {
        var dropsRecord = false

        override func set(_ value: Any?, forKey defaultName: String) {
            if dropsRecord, defaultName == SectionLayoutRecord.defaultsKey { return }
            super.set(value, forKey: defaultName)
        }
    }

    /// A swapped bar: the real controller's record holds the swap, with its memory saved and the flag on.
    private static func swappedApp() throws -> (AppState, RebrabSectionController, RecordDroppingDefaults, String) {
        let name = "SwapRecoveryLiveTests-\(UUID().uuidString)"
        let defaults = try #require(RecordDroppingDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        let controller = RebrabSectionController(context: nil, hider: ListingHider(), defaults: defaults, ownBundleIDs: [])
        ExplicitLayoutEdit.perform {
            controller.applyProfileLayout(itemSectionMap: swappedMap, itemOrder: swappedOrder)
        }
        let appState = AppState()
        appState.itemManager.appState = appState
        appState.menuBarManager.sectionController = controller
        var memory = SwapMemory(
            sectionsBefore: [a: "visible", w: "hidden", v: "visible"], sectionsSwapped: swappedMap, orderBefore: ["visible": [v, a], "hidden": [w]]
        )
        memory.phase = .swapped
        memory.save()
        appState.menuBarManager.swap.isSwapped = true
        return (appState, controller, defaults, name)
    }

    /// The live environment for a press, with the bar reads stood in for: readable, and each item drawn where it was.
    private static func pressEnvironment(_ appState: AppState) throws -> SwapEnvironment {
        let manager = appState.menuBarManager
        let authorization = try #require(manager.revealGate.immediateSwapAuthorization())
        var env = SwapEnvironment.live(appState: appState, manager: manager, authorization: authorization)
        env.barReadable = { true }
        env.drawn = { items in Dictionary(uniqueKeysWithValues: items.map { ($0, SwapPlace.inline) }) }
        env.drawnOrder = { nil }
        env.show = { _, _ in }
        return env
    }

    private static func savedSection(of item: String, in defaults: UserDefaults) -> MenuBarSectionName? {
        SectionLayoutRecord.load(from: defaults)?.assignment[item]
    }

    /// What a press said.
    @MainActor
    private final class Said {
        var texts: [String] = []
    }

    private func settle(_ controller: SwapController) async {
        for _ in 0 ..< 800 where controller.isBusy {
            try? await Task.sleep(for: .milliseconds(5))
        }
        try? await Task.sleep(for: .milliseconds(20))
    }

    @Test("A trade back through the real controller is saved as verified: done, with the memory and the flag gone")
    func liveTradeBackReachesDone() async throws {
        let (appState, _, defaults, name) = try Self.swappedApp()
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(await appState.menuBarManager.tradeSwapBack(appState: appState) == .done)
        #expect(SwapMemory.load() == nil && !appState.menuBarManager.isSwapped)
        #expect(Self.savedSection(of: Self.a, in: defaults) == .visible && Self.savedSection(of: Self.w, in: defaults) == .hidden)
    }

    @Test("A Swap Back's authorized commit through the real controller is saved as verified: the swap ends")
    func liveSwapBackReachesDone() async throws {
        let (appState, _, defaults, name) = try Self.swappedApp()
        defer { defaults.removePersistentDomain(forName: name) }
        let swap = appState.menuBarManager.swap
        #expect(try swap.toggle(Self.pressEnvironment(appState)))
        await settle(swap)
        #expect(!swap.isSwapped && SwapMemory.load() == nil)
        #expect(Self.savedSection(of: Self.a, in: defaults) == .visible && Self.savedSection(of: Self.w, in: defaults) == .hidden)
    }

    @Test("Reset Settings trades a swapped bar back through the real controller and says it's done")
    func resetSettingsTradesBackThroughTheRealController() async throws {
        let (appState, _, defaults, name) = try Self.swappedApp()
        defer { defaults.removePersistentDomain(forName: name) }
        let zoomName = "SwapRecoveryLiveTests-zoom-\(UUID().uuidString)"
        let zoom = try #require(UserDefaults(suiteName: zoomName))
        defer { zoom.removePersistentDomain(forName: zoomName) }
        appState.settings.performSetup(with: appState)
        #expect(try await appState.settings.resetAllSettingsTradingSwapBack(zoomDefaults: zoom) == .done)
        #expect(SwapMemory.load() == nil && !appState.menuBarManager.isSwapped)
        #expect(Self.savedSection(of: Self.a, in: defaults) == .visible)
    }

    @Test("Reset refused before any write trades nothing; one Privacy can't confirm still trades the swap back, then says so")
    func resetTradesBackWhateverPrivacysCheckFinds() async throws {
        let (appState, controller, defaults, name) = try Self.swappedApp()
        defer { defaults.removePersistentDomain(forName: name) }
        let zoomName = "SwapRecoveryLiveTests-zoom-\(UUID().uuidString)"
        let zoom = try #require(UserDefaults(suiteName: zoomName))
        defer { zoom.removePersistentDomain(forName: zoomName) }
        appState.settings.performSetup(with: appState)

        // Another approvals change is being made: Reset refuses before its first write (#463), so nothing is traded.
        let busy = PrivacyStores()
        #expect(busy.transactions.begin())
        await #expect(throws: ApprovalsSettingsLink.EditError.busy) {
            try await appState.settings.resetAllSettingsTradingSwapBack(zoomDefaults: zoom, approvals: busy.context())
        }
        #expect(appState.menuBarManager.isSwapped && SwapMemory.load() != nil, "the swap is as it was")
        #expect(controller.sectionAssignment[Self.a] == .hidden && Self.savedSection(of: Self.a, in: defaults) == .hidden)
        busy.transactions.end()

        // Privacy's check after the last write fails: the reset ran, so the swap is traded back before that's said.
        let faulty = PrivacyStores().context(read: { ApprovalsSettingsLink.StoredApprovals(members: ["com.example.stray"], teams: [:], hashes: [:]) })
        await #expect(throws: AppSettings.ResetUnconfirmed()) {
            try await appState.settings.resetAllSettingsTradingSwapBack(zoomDefaults: zoom, approvals: faulty)
        }
        #expect(!appState.menuBarManager.isSwapped && SwapMemory.load() == nil, "traded back and cleared")
        #expect(Self.savedSection(of: Self.a, in: defaults) == .visible && Self.savedSection(of: Self.w, in: defaults) == .hidden)
    }

    @Test("A Swap Back the record didn't save keeps the swap, and the next press once it saves ends it")
    func unsavedSwapBackIsDoneByTheNextPress() async throws {
        let (appState, controller, defaults, name) = try Self.swappedApp()
        defer { defaults.removePersistentDomain(forName: name) }
        let swap = appState.menuBarManager.swap
        defaults.dropsRecord = true
        #expect(try swap.toggle(Self.pressEnvironment(appState)))
        await settle(swap)
        #expect(swap.isSwapped && SwapMemory.load() != nil, "kept: the record wasn't saved")
        #expect(controller.sectionAssignment[Self.a] == .visible, "the running controller took the trade")

        // The record changes before the press (the order mirrored, unsaved like the trade): the swap, Swapped again at
        // once, still trades back (R462 F1). The running controller already shows the trade and the order, so the press's
        // commit changes nothing in it; the record is saved all the same (S1).
        #expect(controller.adoptObservedOrder([.visible: [Self.a, Self.v]]))
        defaults.dropsRecord = false
        #expect(try swap.toggle(Self.pressEnvironment(appState)))
        await settle(swap)
        #expect(!swap.isSwapped && SwapMemory.load() == nil)
        #expect(Self.savedSection(of: Self.a, in: defaults) == .visible && Self.savedSection(of: Self.w, in: defaults) == .hidden)
        #expect(SectionLayoutRecord.load(from: defaults)?.order[.visible] == [Self.a, Self.v], "the mirrored order stands")
    }

    @Test("A trade back the record didn't save is done again, never cleared, by a retry or a press, until it's saved")
    func unsavedTradeBackIsRetriedNotCleared() async throws {
        let (appState, controller, defaults, name) = try Self.swappedApp()
        defer { defaults.removePersistentDomain(forName: name) }
        let manager = appState.menuBarManager
        defaults.dropsRecord = true
        #expect(await manager.tradeSwapBack(appState: appState) == .refused(SwapController.unsavedReason))
        #expect(controller.sectionAssignment[Self.a] == .visible, "the running controller took the trade")

        // A press swaps back again, not in again.
        let swap = manager.swap
        #expect(try swap.toggle(Self.pressEnvironment(appState)))
        await settle(swap)
        #expect(swap.isSwapped && SwapMemory.load()?.phase == .swapped, "kept, Swapped: the record still isn't saved")
        #expect(controller.sectionAssignment[Self.a] == .visible, "traded back, not swapped again")

        // A retried Reset, Restore or Rebuild: the saved record is still swapped, so the swap is traded again and kept.
        #expect(await manager.tradeSwapBack(appState: appState) == .refused(SwapController.unsavedReason))
        #expect(manager.isSwapped && SwapMemory.load()?.phase == .swapped)
        #expect(Self.savedSection(of: Self.a, in: defaults) == .hidden)

        // The record changes before the retry (the order mirrored, unsaved like the trade), and then saves: a retry is
        // done, though the running controller already shows the trade (R462 F1, S1).
        #expect(controller.adoptObservedOrder([.visible: [Self.a, Self.v]]))
        defaults.dropsRecord = false
        #expect(await manager.tradeSwapBack(appState: appState) == .done)
        #expect(!manager.isSwapped && SwapMemory.load() == nil && Self.savedSection(of: Self.a, in: defaults) == .visible)
        #expect(SectionLayoutRecord.load(from: defaults)?.order[.visible] == [Self.a, Self.v], "the mirrored order stands")
    }

    @Test("A swap back a quit left before its check is done only once the saved record holds it, not the running controller")
    func swapBackLeftBeforeItsCheckGoesByTheSavedRecord() async throws {
        let (appState, controller, defaults, name) = try Self.swappedApp()
        defer { defaults.removePersistentDomain(forName: name) }
        let manager = appState.menuBarManager
        defaults.dropsRecord = true
        #expect(await manager.tradeSwapBack(appState: appState) == .refused(SwapController.unsavedReason))
        // A quit between the commit and its check leaves the phase saved before the commit, with the trade it saved.
        SwapMemory.update { $0.phase = .swappingBack }
        #expect(controller.sectionAssignment[Self.a] == .visible && Self.savedSection(of: Self.a, in: defaults) == .hidden)

        // Only the running controller shows the trade: not done. It's Swapped again and traded again, still unsaved.
        #expect(await manager.tradeSwapBack(appState: appState) == .refused(SwapController.unsavedReason))
        #expect(manager.isSwapped && SwapMemory.load()?.phase == .swapped, "kept: the saved record is still swapped")

        defaults.dropsRecord = false
        #expect(await manager.tradeSwapBack(appState: appState) == .done)
        #expect(!manager.isSwapped && SwapMemory.load() == nil && Self.savedSection(of: Self.a, in: defaults) == .visible)
    }

    // MARK: No memory (R462 F2)

    @Test("A Swap Back with no memory whose record wasn't saved trades the saved record at the next press, not back in")
    func unrecordedSwapBackTradesTheSavedRecord() async throws {
        let (appState, controller, defaults, name) = try Self.swappedApp()
        defer { defaults.removePersistentDomain(forName: name) }
        SwapMemory.clear()
        let swap = appState.menuBarManager.swap
        defaults.dropsRecord = true
        #expect(try swap.toggle(Self.pressEnvironment(appState)))
        await settle(swap)
        #expect(swap.isSwapped && controller.sectionAssignment[Self.a] == .visible, "kept, though the running controller took the trade")
        #expect(Self.savedSection(of: Self.a, in: defaults) == .hidden)

        defaults.dropsRecord = false
        #expect(try swap.toggle(Self.pressEnvironment(appState)))
        await settle(swap)
        #expect(!swap.isSwapped)
        #expect(controller.sectionAssignment[Self.a] == .visible && controller.sectionAssignment[Self.w] == .hidden, "traded back, not in again")
        #expect(Self.savedSection(of: Self.a, in: defaults) == .visible && Self.savedSection(of: Self.w, in: defaults) == .hidden)
    }

    @Test("A trade back with no memory whose record wasn't saved trades the saved record when retried, not back in")
    func unrecordedTradeBackTradesTheSavedRecord() async throws {
        let (appState, controller, defaults, name) = try Self.swappedApp()
        defer { defaults.removePersistentDomain(forName: name) }
        SwapMemory.clear()
        let manager = appState.menuBarManager
        defaults.dropsRecord = true
        #expect(await manager.tradeSwapBack(appState: appState) == .refused(SwapController.unsavedReason))
        #expect(manager.isSwapped && controller.sectionAssignment[Self.a] == .visible, "kept, though the running controller took the trade")

        defaults.dropsRecord = false
        #expect(await manager.tradeSwapBack(appState: appState) == .done)
        #expect(!manager.isSwapped)
        #expect(controller.sectionAssignment[Self.a] == .visible && controller.sectionAssignment[Self.w] == .hidden, "traded back, not in again")
        #expect(Self.savedSection(of: Self.a, in: defaults) == .visible && Self.savedSection(of: Self.w, in: defaults) == .hidden)
    }

    @Test("With no memory, a saved record that can't be read keeps the swap and names the way out; nothing is traded")
    func unreadableSavedRecordKeepsAnUnrecordedSwap() async throws {
        let (appState, controller, defaults, name) = try Self.swappedApp()
        defer { defaults.removePersistentDomain(forName: name) }
        SwapMemory.clear()
        defaults.set(Data("not a record".utf8), forKey: SectionLayoutRecord.defaultsKey)
        let manager = appState.menuBarManager
        #expect(await manager.tradeSwapBack(appState: appState) == .refused(SwapController.savedRecordUnreadReason))

        let said = Said()
        var env = try Self.pressEnvironment(appState)
        env.show = { _, text in said.texts.append(text) }
        #expect(manager.swap.toggle(env))
        await settle(manager.swap)
        #expect(said.texts == [SwapController.keptText(SwapController.savedRecordUnreadReason)])
        #expect(manager.isSwapped && controller.sectionAssignment[Self.a] == .hidden, "nothing traded")
        #expect(defaults.data(forKey: SectionLayoutRecord.defaultsKey) == Data("not a record".utf8), "the saved bytes are kept")
    }
}
