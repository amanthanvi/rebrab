//
//  ProfileLayoutRefusedOrderReadTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// PRF-019 Stage 1 (#413), the third review round (N1): an order write a profile apply makes, refused before it changed
/// anything, records the keys it was asked for; with a read, only a planned change counts as refused, so a bar that
/// already shows the order is applied.
@MainActor
@Suite("Profile layout: a refused order write against a read that shows the order", .serialized, .scratchDefaults)
struct ProfileLayoutRefusedOrderReadTests {
    private static let container = PreferenceContainer.menuBar(home: "/nonexistent")
    private static let u1Key = "status:com.example.u1::U1"
    private static let u2Key = "status:com.example.u2::U2"

    @Test("A profile's order write refused with the order already in place is applied when the read shows the order")
    func refusalOfAnOrderInPlaceIsApplied() throws {
        let table: [String: Double] = ["module:Clock": 0, Self.u1Key: 300, Self.u2Key: 200]
        let (store, directory) = makeStore(table)
        defer { try? FileManager.default.removeItem(at: directory) }
        let u1 = Self.item("u1", "U1", x: 1000), u2 = Self.item("u2", "U2", x: 1030)
        let report = LayoutApplyReport()
        // A profile's own order, through applyOrder, with no lane hold: the writer refuses before it plans anything.
        let written = LayoutApplyReport.$current.withValue(report) {
            HiddenBarGate.$barDrawn.withValue({ true }) {
                ProfileEdit(moved: [], apple: AppleScope(owned: [], listed: [])).run {
                    store.applyOrder(desiredOrder: [u1, u2].map(\.uniqueIdentifier), liveItems: [u1, u2], experimentalSystemItemHiding: false)
                }
            }
        }
        #expect(written.isEmpty)
        let outcome = try #require(report.orderOutcomes.last)
        let keys = [ItemKey(Self.u1Key), ItemKey(Self.u2Key)]
        #expect(outcome.disposition == .refused, "disposition \(outcome.disposition)")
        #expect(outcome.operation?.writesOrder == true)
        #expect(Set(outcome.requested) == Set(keys) && outcome.planned.isEmpty, "applyOrder passes the keys it asked for")
        #expect(report.refusedRequiredOrder(in: nil), "with no read, a key the write was asked for counts")
        #expect(!report.refusedRequiredOrder(in: Set(keys)), "with a read, nothing planned was refused")

        let expected = ProfileLayoutVerification.Expected(
            displayID: 1, sections: [:], tableOrder: [[Self.u1Key, Self.u2Key]], drawnOrder: [], hiddenOwners: [:], limits: []
        )
        let read = ProfileLayoutVerification.Sample(
            displayID: 1, steady: true, sections: [:], positions: [Self.u1Key: 300, Self.u2Key: 200], drawnItems: [], hiddenOwners: [:]
        )
        let verdict = ProfileLayoutVerification.verdict(
            for: expected, first: read, afterSettle: read, requiredRefusalProved: report.refusedRequiredOrder(in: Set(keys))
        )
        #expect(verdict == .applied(limits: []))
    }

    // MARK: Support

    /// Each stand-in app's process: numbers no app runs under.
    nonisolated private static let pids: [String: Int32] = ["u1": 999_231, "u2": 999_232]

    private static func item(_ name: String, _ title: String, x: Double) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.\(name)"), title: title, instanceIndex: 0),
            windowID: CGWindowID(x * 10) + 1, ownerPID: 100, sourcePID: pids[name],
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: title, isOnScreen: true
        )
    }

    private func makeStore(_ table: [String: Double]) -> (MechanismPositionStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ProfileLayoutRefusedOrderRead-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let preferences = InMemoryPreferences([Self.container: [PositionTable.preferenceKey: .dictionary(table.mapValues(PlistValue.real))]])
        let control = MenuBarController(
            stateDirectory: directory, preferences: preferences, home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: Bar(), requiresGrants: false
        )
        return (MechanismPositionStore(mechanism: MenuBarMechanism(testing: control)), directory)
    }

    /// U1 and U2 drawn left to right, as the table orders them, and the Clock.
    private struct Bar: BarReading {
        func snapshot() throws -> MenuBarSnapshot {
            let apps = [("u1", 1000.0), ("u2", 1030.0)].map { name, x in
                DrawnItem(
                    kind: .statusItem, frame: CGRect(x: x, y: 0, width: 24, height: 24), ownerPID: ProfileLayoutRefusedOrderReadTests.pids[name] ?? 0,
                    bundleID: "com.example.\(name)", bundlePath: "/Applications/\(name).app", executableName: name
                )
            }
            let clock = DrawnItem(
                kind: .systemItem, frame: CGRect(x: 1401.5, y: 0, width: 198.5, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.clock"
            )
            return MenuBarSnapshot(agentPID: 1, barFrame: nil, items: (apps + [clock]).enumerated().map { index, item in
                var item = item
                item.childIndex = index
                return item
            })
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot { try snapshot() }
    }
}
