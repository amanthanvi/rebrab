//
//  MoveInspectorRevealLockTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 03#4: Troubleshooting's Recent item moves lists no move that names an item behind the lock, as the
/// moved item or the one it was put beside, in the app's pane or through the settings link, and the link wipes what the
/// settings process shows once logging goes off. Nothing is drawn.
@MainActor
@Suite("Reveal lock: Recent item moves", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct MoveInspectorRevealLockTests {
    private static let pal = RevealLockListsWorld.item(app: "Pal", "Pal")
    private static let sol = RevealLockListsWorld.item(app: "Sol", "Sol")
    private static let other = RevealLockListsWorld.item(app: "Other", "Other")

    /// Pal behind Hidden's lock, and three moves: Sol beside Pal, Pal beside Sol, Sol beside Other.
    private func record(in monitor: MovePipelineMonitor) throws -> RevealLockListsWorld {
        let lists = try RevealLockListsWorld()
        lists.assign([Self.pal.uniqueIdentifier: .hidden])
        monitor.recordStoreMove(Self.sol, to: .leftOfItem(Self.pal), satisfied: true)
        monitor.recordStoreMove(Self.pal, to: .rightOfItem(Self.sol), satisfied: true)
        monitor.recordStoreMove(Self.sol, to: .rightOfItem(Self.other), satisfied: false)
        return lists
    }

    private func moved(_ records: [MovePipelineMonitor.MoveRecord]) -> [String] {
        records.map { "\($0.itemIdentifier ?? "nil") > \($0.anchorIdentifier ?? "nil")" }
    }

    private static let open = "\(sol.uniqueIdentifier) > \(other.uniqueIdentifier)"

    @Test("The pane lists a move only while neither item it names is behind the lock, and one named by text only while no lock is on")
    func paneListsOnlyOpenMoves() throws {
        let monitor = MovePipelineMonitor()
        let lists = try record(in: monitor)
        #expect(moved(MoveInspectorSection.shownRecords(of: monitor, gate: lists.gate)) == [Self.open])

        monitor.recordStoreMove(item: "Clock", destination: "Hidden", satisfied: true)
        #expect(moved(MoveInspectorSection.shownRecords(of: monitor, gate: lists.gate)) == [Self.open], "a lock is on")
        lists.gate.setLock(false, .hidden)
        #expect(MoveInspectorSection.shownRecords(of: monitor, gate: lists.gate).count == 4, "no lock: every move")
    }

    @Test("The settings link sends only the moves the pane may list, none with no gate, and an empty list once logging goes off")
    func linkSendsOnlyOpenMovesAndWipesOnLoggingOff() throws {
        let harness = ToolsResetHarness {}
        let lists = try record(in: harness.moveMonitor)
        harness.gate = lists.gate
        let moves = try #require(harness.link.feature.statuses[ToolsLink.moves])
        let sent = { moves().flatMap { SettingsLinkPayload.decode(MovePipelineMonitor.Snapshot.self, from: $0) } }

        harness.tools.enableDiagnosticLogging = false
        #expect(moves() == nil, "nothing sent yet, nothing to wipe")
        harness.tools.enableDiagnosticLogging = true
        harness.gate = nil
        #expect(sent()?.records.isEmpty ?? true, "no gate to screen by: no move")
        harness.gate = lists.gate
        #expect(try moved(#require(sent()).records) == [Self.open])
        harness.tools.enableDiagnosticLogging = false
        #expect(try #require(sent()).records.isEmpty, "the settings process's list is wiped")
    }
}
