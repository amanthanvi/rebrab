//
//  UntitledKeyDriftTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// One app's walk, read and record for #309's detector, at PIDs from 100_309. Entries sit where the walked items do, so
/// `MechanismPositionStore.isDrawnEntry` matches them.
@MainActor
enum DriftWorld {
    static let bundle = "com.example.drift"
    static let pid: pid_t = 100_309
    static let bar = StandInMergeFixture.bar

    static func key(_ title: String, bundle: String = bundle) -> String {
        "\(bundle):\(title)"
    }

    /// A walked item: untitled ones are `Item-K`, as the walk names them.
    static func walked(_ title: String, x: CGFloat, bundle: String = bundle, pid: pid_t = pid) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(bundle), title: title, instanceIndex: 0),
            windowID: CGWindowID(x) + 1, ownerPID: pid, sourcePID: pid,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: title, isOnScreen: true
        )
    }

    static func entry(x: CGFloat, bundle: String = bundle, pid: pid_t = pid, index: Int = 0) -> DrawnItem {
        StandInMergeFixture.entry(bundle: bundle, pid: pid, x: x, index: index)
    }

    /// The entries the read draws for these walked items.
    static func entries(for items: [MenuBarItem]) -> [DrawnItem] {
        items.enumerated().map { entry(x: $1.bounds.minX, bundle: $1.tag.namespace.bundleIdentifier ?? bundle, pid: $1.ownerPID, index: $0) }
    }

    static func record(_ saved: [String: [String]]) -> SectionLayoutRecord {
        SectionLayoutRecord(savedOrder: saved)
    }

    static func running(_ byPID: [pid_t: String] = [pid: bundle]) -> RunningApplicationSnapshot {
        RunningApplicationSnapshot(processIDs: Set(byPID.keys), bundleIdentifiers: Set(byPID.values), bundleIdentifiersByPID: byPID)
    }

    static func facts(
        _ entries: [DrawnItem],
        folded: Bool = false,
        display: CGRect? = bar,
        running: RunningApplicationSnapshot? = running(),
        age: Duration = .zero
    ) -> StandInMergeProof.Facts {
        StandInMergeProof.Facts(snapshot: StandInMergeFixture.snapshot(entries, folded: folded), table: nil, age: age, display: display, running: running)
    }
}

@MainActor
@Suite("Untitled keys no item wears are found only on a complete walk (#309)")
struct UntitledKeyDriftTests {
    private typealias World = DriftWorld

    /// Item-0 Visible, Item-1 and Item-2 Hidden.
    private let record = DriftWorld.record(["visible": [DriftWorld.key("Item-0")], "hidden": [DriftWorld.key("Item-1"), DriftWorld.key("Item-2")]])
    /// Two untitled items: the walk wears Item-0 and Item-1.
    private let two = [DriftWorld.walked("Item-0", x: 800), DriftWorld.walked("Item-1", x: 850)]

    private func find(_ walked: [MenuBarItem], _ facts: StandInMergeProof.Facts, record: SectionLayoutRecord? = nil) -> [String: Set<String>] {
        UntitledKeyDrift.find(walked: walked, record: record ?? self.record, facts: facts, own: ["com.rebrab"])
    }

    @Test("A complete walk with two untitled items leaves Item-2 unworn; three wear every key")
    func unwornKeys() {
        #expect(find(two, World.facts(World.entries(for: two))) == [World.bundle: [World.key("Item-2")]])
        let three = two + [World.walked("Item-2", x: 900)]
        #expect(find(three, World.facts(World.entries(for: three))).isEmpty)
    }

    @Test("A drawn entry no walked item matches, or a walked item no entry matches, isn't a complete walk")
    func incompleteWalks() {
        let extraEntry = World.entries(for: two) + [World.entry(x: 950, index: 2)]
        #expect(find(two, World.facts(extraEntry)).isEmpty)
        let extraWalked = two + [World.walked("Item-2", x: 950)]
        #expect(find(extraWalked, World.facts(World.entries(for: two))).isEmpty)
    }

    @Test("Two processes with the bundle aren't judged")
    func twoProcesses() {
        let running = World.running([World.pid: World.bundle, 100_310: World.bundle])
        #expect(find(two, World.facts(World.entries(for: two), running: running)).isEmpty)
    }

    @Test("An entry in macOS's overflow isn't judged")
    func overflow() {
        #expect(find(two, World.facts(World.entries(for: two), folded: true)).isEmpty)
    }

    @Test("Entries off the cache's display aren't judged")
    func otherDisplay() {
        #expect(find(two, World.facts(World.entries(for: two), display: CGRect(x: 4000, y: 0, width: 1000, height: 33))).isEmpty)
    }

    @Test("An app that draws nothing (Rebrab hides it) isn't judged, though every key would read unworn")
    func nothingDrawn() {
        #expect(find([], World.facts([])).isEmpty)
    }

    @Test("A titled sibling must match an entry, but isn't one of the untitled items the walk counts")
    func titledSibling() {
        let walked = [World.walked("Meter", x: 800), World.walked("Item-0", x: 850)]
        let withTitled = DriftWorld.record([
            "visible": [World.key("Meter"), World.key("Item-0")],
            "hidden": [World.key("Item-1")],
        ])
        #expect(find(walked, World.facts(World.entries(for: walked)), record: withTitled) == [World.bundle: [World.key("Item-1")]])
        #expect(find(walked, World.facts(World.entries(for: [walked[1]])), record: withTitled).isEmpty, "the titled item's entry is missing")
    }

    @Test("Only apps with two or more Item-K keys, not Apple's, not Rebrab's own, on a read at most a second old")
    func eligibility() {
        let one = DriftWorld.record(["hidden": [World.key("Item-3")]])
        #expect(find(two, World.facts(World.entries(for: two)), record: one).isEmpty)
        let apple = "com.apple.example"
        let appleWalk = [World.walked("Item-0", x: 800, bundle: apple)]
        let appleRecord = DriftWorld.record(["hidden": [World.key("Item-1", bundle: apple), World.key("Item-2", bundle: apple)]])
        #expect(UntitledKeyDrift.find(
            walked: appleWalk, record: appleRecord, facts: World.facts(World.entries(for: appleWalk), running: World.running([World.pid: apple])), own: []
        ).isEmpty)
        #expect(UntitledKeyDrift.find(walked: two, record: record, facts: World.facts(World.entries(for: two)), own: [World.bundle]).isEmpty)
        #expect(find(two, World.facts(World.entries(for: two), age: .seconds(2))).isEmpty)
    }

    @Test("An app is held drifted after the same unworn keys on two passes in a row; one pass, or a changed set, isn't")
    func twoPasses() {
        var state = UntitledKeyDriftState()
        let found = [World.bundle: Set([World.key("Item-2")])]
        state.note(found)
        #expect(state.drifted.isEmpty, "one pass")
        state.note(found)
        #expect(state.drifted == found)
        state.note([World.bundle: [World.key("Item-1"), World.key("Item-2")]])
        #expect(state.drifted.isEmpty, "another set starts again")
        state.note(found)
        state.note(found)
        state.note([:])
        #expect(state.drifted.isEmpty, "a pass that finds nothing for the app ends it")
    }

    @Test("Layout names a drifted app only when its Item-K keys sit in two or more sections")
    func noticeGate() {
        #expect(UntitledKeyDrift.needsNotice(World.bundle, record: record))
        let oneSection = DriftWorld.record(["hidden": [World.key("Item-0"), World.key("Item-1"), World.key("Item-2")]])
        #expect(!UntitledKeyDrift.needsNotice(World.bundle, record: oneSection))
        let titledElsewhere = DriftWorld.record(["visible": [World.key("Meter")], "hidden": [World.key("Item-0"), World.key("Item-1")]])
        #expect(!UntitledKeyDrift.needsNotice(World.bundle, record: titledElsewhere), "titled keys don't count")
    }
}
