//
//  RestoreUnreadableBarTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarControlCore
import Testing
@testable import Thaw

/// Restore Original Layout and Quit on a bar that can't be read, as while macOS auto-hides the menu bar (#55): the
/// order isn't put back, the journal is kept, and Rebrab stays running and says how to fix it.
@MainActor
@Suite("Restore on a bar that can't be read", .serialized)
struct RestoreUnreadableBarTests {
    private static let home = "/nonexistent"
    private let item = ItemKey("status:com.example.a::A")

    /// What MenuBarAgent's bar reads as while macOS hides it: no items.
    private struct HiddenBar: BarReading {
        func snapshot() throws -> MenuBarSnapshot {
            MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [])
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot {
            try snapshot()
        }
    }

    /// A controller whose journal holds one order write to undo (A from 50 to 100), on a bar that reads as hidden.
    private func make() throws -> (MenuBarController, InMemoryPreferences, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "RestoreUnreadableBarTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let preferences = InMemoryPreferences([
            .menuBar(home: Self.home): [PositionTable.preferenceKey: .dictionary(["module:Clock": .real(0), item.rawValue: .real(100)])],
        ])
        let control = MenuBarController(
            stateDirectory: directory,
            preferences: preferences,
            home: Self.home,
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")),
            reader: HiddenBar(),
            requiresGrants: false
        )
        try control.journal.update { journal in
            journal.recordTableWrite(
                before: PositionTable(raw: ["module:Clock": .real(0), item.rawValue: .real(50)]),
                changes: [PositionChange(key: item, from: 50, to: 100)]
            )
        }
        return (control, preferences, directory)
    }

    private func value(_ key: ItemKey, in preferences: InMemoryPreferences) -> Double? {
        preferences.externalRead(PositionTable.preferenceKey, in: .menuBar(home: Self.home))?.dictionaryValue?[key.rawValue]?.number
    }

    @Test("Cancel preserves the journal and an in-progress restore cannot prompt again")
    func cancellationAndBusyState() async throws {
        let (control, preferences, directory) = try make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = MenuBarControlSession(mechanism: MenuBarMechanism(testing: control))
        let command = session.restoreMenuItem()
        var prompts = 0
        var failures = 0
        var quit = false
        session.runningApplicationsForCoexistence = { [] }
        session.terminate = { quit = true }
        session.presentRestoreFailure = { _ in failures += 1 }
        session.confirmRestoreFromMenu = {
            prompts += 1
            return false
        }

        #expect(session.validateMenuItem(command))
        await session.requestRestoreFromMenu()
        #expect(prompts == 1)
        #expect(!quit && failures == 0)
        #expect(session.beginExclusiveOperation(.resettingPermissions))
        #expect(!session.validateMenuItem(command))
        await session.requestRestoreFromMenu()
        #expect(prompts == 1)
        session.endExclusiveOperation(.resettingPermissions)
        #expect(try !control.journal.load().table.isEmpty)
        #expect(value(item, in: preferences) == 100)

        session.confirmRestoreFromMenu = { true }
        await session.requestRestoreFromMenu()
        #expect(failures == 1)
        #expect(!quit)
    }

    @Test("A manager that starts during confirmation cancels the restore before any swap or write")
    func conflictDuringConfirmation() async throws {
        let (control, preferences, directory) = try make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let mechanism = MenuBarMechanism(testing: control)
        let session = MenuBarControlSession(mechanism: mechanism)
        var shown: [String] = []
        var tradedBack = false
        var quit = false
        session.terminate = { quit = true }
        session.presentRestoreFailure = { shown += $0 }
        session.tradeSwapBack = { _ in tradedBack = true; return .done }
        session.runningApplicationsForCoexistence = { [] }
        session.confirmRestoreFromMenu = { [unowned session] in
            session.runningApplicationsForCoexistence = { [("com.surteesstudios.Bartender", "Other", false)] }
            return true
        }
        await session.requestRestoreFromMenu()
        #expect(shown == [MenuBarControlSession.restoreConflict])
        #expect(mechanism.hasStandDown(.coexistence))
        #expect(!tradedBack && !quit)
        #expect(preferences.writeCount == 0)
        #expect(try !control.journal.load().table.isEmpty)
    }

    @Test("A coexistence signal under the lock blocks both the order and the visibility replay")
    func conflictUnderLock() async throws {
        let (control, preferences, directory) = try make()
        defer { try? FileManager.default.removeItem(at: directory) }
        try control.journal.update { $0.recordTrackedWrite(bundleID: "com.example.a", previous: true, written: false, temporary: false) }
        let before = try control.journal.load()
        let mechanism = MenuBarMechanism(testing: control)
        mechanism.coexistenceSignal.isRaised = true
        let both = await mechanism.restoreOriginalLayout()
        #expect(both.failures.count == 2)
        #expect(both.failures.allSatisfy { $0.contains(MenuBarControlSession.restoreConflict) })
        let tracked = await mechanism.restorePerAppHides()
        #expect(tracked.failures.count == 1)
        #expect(mechanism.restorePerAppHidesNow().failures == tracked.failures)
        #expect(preferences.writeCount == 0)
        #expect(try control.journal.load() == before)
    }

    @Test("A retained visibility entry prevents a successful restore report without exposing the app name")
    func keptEntriesNeedAttention() {
        var report = MenuBarController.RestoreReport()
        report.tracked = AppAllowanceStore.RestoreOutcome(replayed: [], skipped: [], keptInJournal: ["private.example"])
        #expect(report.completionProblems.count == 1)
        #expect(!report.completionProblems.joined().contains("private.example"))
        report.tracked?.keptInJournal.removeAll()
        #expect(report.completionProblems.isEmpty)
    }

    @Test("Restore and Quit on a hidden bar keeps the journal, writes no order, stays running and says why, every time")
    func hiddenBarKeepsTheJournal() async throws {
        let (control, preferences, directory) = try make()
        defer { try? FileManager.default.removeItem(at: directory) }
        let mechanism = MenuBarMechanism(testing: control)
        let session = MenuBarControlSession(mechanism: mechanism)
        var shown: [[String]] = []
        var quit = false
        session.presentRestoreFailure = { shown.append($0) }
        session.terminate = { quit = true }
        session.runningApplicationsForCoexistence = { [] }

        for _ in 1 ... 2 {
            await session.restoreAndQuit()
        }

        #expect(!quit, "quitting would leave the order unrestored with nothing to finish it")
        #expect(shown.count == 2, "a second attempt is refused too")
        #expect(shown.allSatisfy { $0.count == 1 && $0[0].contains("can’t read the menu bar") })
        #expect(try !control.journal.load().table.isEmpty, "the journal is kept")
        #expect(value(item, in: preferences) == 100, "no order is written")
        #expect(session.hasJournaledChanges, "Restore Original Layout stays available")
        #expect(mechanism.standDownReason == nil, "hiding resumes after the refused restore")
    }

    @Test("An unreadable bar's failure names the remedy when macOS hides the bar, and other failures are kept")
    func unreadableBarIsExplained() {
        var report = MenuBarController.RestoreReport()
        report.barUnreadable = true
        report.failures = ["tracked: no grant", MenuBarController.RestoreReport.unreadableBarFailure]

        let hidden = MenuBarMechanism.explainingUnreadableBar(report, barHidden: true)
        #expect(hidden.failures.count == 2)
        #expect(hidden.failures[0] == "tracked: no grant")
        #expect(hidden.failures[1].contains("while it’s hidden"))
        #expect(hidden.failures[1].contains("Show the menu bar, or turn off automatic hiding"))
        #expect(hidden.barUnreadable)

        let unreadable = MenuBarMechanism.explainingUnreadableBar(report, barHidden: false)
        #expect(unreadable.failures[1].contains("can’t read the menu bar right now"))

        var other = MenuBarController.RestoreReport()
        other.failures = ["table: AX shows a different order for A; journal kept"]
        #expect(MenuBarMechanism.explainingUnreadableBar(other, barHidden: true).failures == other.failures)
    }
}
