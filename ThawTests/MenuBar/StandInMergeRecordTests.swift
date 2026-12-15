//
//  StandInMergeRecordTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// #296: the record's edit (SectionLayoutRecord.mergeStandIn): the app's recorded section wins, an unrecorded key takes
/// the stand-in's slot, departed anchors follow the rename, and the plan after hides a superset of what it hid before.
@MainActor
@Suite("Merging a stand-in key in the section record (#296)")
struct StandInMergeRecordTests {
    private let s = "com.g:Item-0", t = "com.g:PA"

    @Test("T recorded: S goes, T keeps its section and slot")
    func recordedTitleKeepsItsSection() {
        var record = SectionLayoutRecord(savedOrder: ["visible": ["com.a:A", s, "com.b:B"], "hidden": ["com.c:C", t]])
        let merged = record.mergeStandIn(s, into: t)
        #expect(merged)
        #expect(record.assignment == ["com.a:A": .visible, "com.b:B": .visible, "com.c:C": .hidden, t: .hidden])
        #expect(record.members(of: .visible) == ["com.a:A", "com.b:B"])
        #expect(record.members(of: .hidden) == ["com.c:C", t])
    }

    @Test("T unrecorded, S concealed: T takes S's section at S's slot", arguments: [MenuBarSectionName.hidden, .alwaysHidden])
    func concealedSlotIsTaken(section: MenuBarSectionName) {
        var record = SectionLayoutRecord(savedOrder: [section.rawValue: ["com.a:A", s, "com.b:B"]])
        record.mergeStandIn(s, into: t, drawn: ["com.b:B", t, "com.a:A"])
        #expect(record.members(of: section) == ["com.a:A", t, "com.b:B"], "S's slot, not the drawn place")
        #expect(record.assignedSection(of: t) == section)
        #expect(record.assignedSection(of: s) == nil)
    }

    @Test("T unrecorded, S in Visible: T goes where the bar draws it")
    func visibleTakesTheDrawnPlace() {
        var record = SectionLayoutRecord(savedOrder: ["visible": ["com.a:A", s, "com.b:B", "com.c:C"]])
        record.mergeStandIn(s, into: t, drawn: ["com.a:A", "com.b:B", t, "com.c:C"])
        #expect(record.members(of: .visible) == ["com.a:A", "com.b:B", t, "com.c:C"])
        #expect(record.assignedSection(of: t) == .visible)
    }

    @Test("T unrecorded and not drawn, S in Visible: T takes S's slot, after S's nearest recorded predecessor")
    func visibleFallsBackToTheSlot() {
        var record = SectionLayoutRecord(savedOrder: ["visible": ["com.a:A", s, "com.b:B"]])
        record.mergeStandIn(s, into: t, drawn: ["com.b:B", "com.a:A"])
        #expect(record.members(of: .visible) == ["com.a:A", t, "com.b:B"])
    }

    @Test("Other keys' departed anchors name T instead of S, and S's own departed slot isn't inherited")
    func departedAnchorsFollow() {
        var record = SectionLayoutRecord(savedOrder: ["hidden": ["com.a:A", s, "com.b:B"]])
        // S left Visible once, so it has a departed slot there; B leaves Hidden after S, its anchors naming S.
        record.setSection(.visible, identifier: s)
        record.setSection(.hidden, identifier: s)
        record.setSection(.visible, identifier: "com.b:B")
        #expect(record.departed?["com.b:B"]?[.hidden]?.after.contains(s) == true)
        record.mergeStandIn(s, into: t)
        #expect(record.departed?[s] == nil)
        #expect(record.departed?[t] == nil, "T doesn't inherit S's slots")
        let anchors = record.departed?["com.b:B"]?[.hidden]
        #expect(anchors?.after.contains(s) == false)
        #expect(anchors?.after.first == t)
        // B coming back sits after T, where it sat after S.
        record.setSection(.hidden, identifier: "com.b:B")
        #expect(record.members(of: .hidden) == ["com.a:A", t, "com.b:B"])
    }

    @Test("S unrecorded, or S and T the same key: nothing changes")
    func nothingToMerge() {
        var record = SectionLayoutRecord(savedOrder: ["hidden": [t]])
        let unrecorded = record.mergeStandIn(s, into: t), same = record.mergeStandIn(t, into: t)
        #expect(!unrecorded)
        #expect(!same)
        #expect(record.assignment == [t: .hidden])
    }

    // MARK: The monotone property

    @Test(
        "Every pairing: the plan after the merge hides a superset of what it hid before, whatever is revealed",
        arguments: [MenuBarSectionName?.none, .hidden, .alwaysHidden]
    )
    func mergeOnlyAddsHiding(revealed: MenuBarSectionName?) {
        let sections: [MenuBarSectionName] = [.visible, .hidden, .alwaysHidden]
        for standIn in sections {
            for titled in sections.map(Optional.some) + [nil] {
                var saved = [standIn.rawValue: [s]]
                if let titled { saved[titled.rawValue, default: []].append(t) }
                var record = SectionLayoutRecord(savedOrder: saved)
                let before = HidingPlan.make(assignment: record.assignment, revealed: revealed).hiddenApps
                record.mergeStandIn(s, into: t)
                let after = HidingPlan.make(assignment: record.assignment, revealed: revealed).hiddenApps
                #expect(after.isSuperset(of: before), "S \(standIn), T \(titled.map(\.rawValue) ?? "unrecorded")")
                if titled == nil { #expect(after == before, "an unrecorded T changes nothing on the bar") }
            }
        }
    }

    @Test("With nothing revealed, the pairing table's After column: S Visible and T concealed hides the app, every other pairing keeps it as it was")
    func pairingTable() {
        let rows: [(MenuBarSectionName, MenuBarSectionName, Bool, Bool)] = [
            (.visible, .hidden, false, true), (.visible, .alwaysHidden, false, true), (.hidden, .visible, false, false),
            (.hidden, .alwaysHidden, true, true), (.alwaysHidden, .visible, false, false), (.alwaysHidden, .hidden, true, true),
        ]
        for (standIn, titled, hiddenBefore, hiddenAfter) in rows {
            var record = SectionLayoutRecord(savedOrder: [standIn.rawValue: [s], titled.rawValue: [t]])
            #expect(HidingPlan.make(assignment: record.assignment, revealed: nil).hiddenApps.contains("com.g") == hiddenBefore)
            record.mergeStandIn(s, into: t)
            #expect(HidingPlan.make(assignment: record.assignment, revealed: nil).hiddenApps.contains("com.g") == hiddenAfter)
        }
    }
}
