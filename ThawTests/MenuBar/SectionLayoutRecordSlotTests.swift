//
//  SectionLayoutRecordSlotTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

@Suite("An item that moves out of a section and back takes its place again")
struct SectionLayoutRecordSlotTests {
    private func record(_ visible: [String]) -> SectionLayoutRecord {
        SectionLayoutRecord(savedOrder: ["visible": visible])
    }

    @Test("Hidden and back (⌘2 then ⌘1 in Layout), an item is where it was, not last")
    func backToItsPlace() {
        var record = record(["com.a:A", "com.b:B", "com.c:C", "com.d:D"])
        record.setSection(.hidden, identifier: "com.c:C")
        #expect(record.members(of: .visible) == ["com.a:A", "com.b:B", "com.d:D"])
        record.setSection(.visible, identifier: "com.c:C")
        #expect(record.members(of: .visible) == ["com.a:A", "com.b:B", "com.c:C", "com.d:D"])
        #expect(record.members(of: .hidden) == [])
        #expect(record.assignedSection(of: "com.c:C") == .visible)
    }

    @Test("The first and the last member come back to their ends too")
    func ends() {
        var record = record(["com.a:A", "com.b:B", "com.c:C"])
        record.setSection(.hidden, identifier: "com.a:A")
        record.setSection(.visible, identifier: "com.a:A")
        #expect(record.members(of: .visible) == ["com.a:A", "com.b:B", "com.c:C"])
        record.setSection(.hidden, identifier: "com.c:C")
        record.setSection(.visible, identifier: "com.c:C")
        #expect(record.members(of: .visible) == ["com.a:A", "com.b:B", "com.c:C"])
    }

    @Test("The order may change while it is away: it comes back after the nearest earlier member there, else before the nearest later one, else last")
    func neighboursMoved() {
        var record = record(["com.a:A", "com.b:B", "com.c:C", "com.d:D"])
        record.setSection(.hidden, identifier: "com.c:C")
        // Reordered meanwhile: B (its predecessor) now sits at the end.
        record.setOrder(["com.d:D", "com.a:A", "com.b:B"], for: .visible)
        record.setSection(.visible, identifier: "com.c:C")
        #expect(record.members(of: .visible) == ["com.d:D", "com.a:A", "com.b:B", "com.c:C"])
        // Its predecessor moved on too (to Hidden): before its successor.
        var gone = self.record(["com.a:A", "com.b:B", "com.c:C", "com.d:D"])
        gone.setSection(.hidden, identifier: "com.c:C")
        gone.setSection(.hidden, identifier: "com.b:B")
        gone.setSection(.visible, identifier: "com.c:C")
        #expect(gone.members(of: .visible) == ["com.a:A", "com.c:C", "com.d:D"])
        // Both gone: after the nearest earlier member still there.
        var both = self.record(["com.a:A", "com.b:B", "com.c:C", "com.d:D"])
        both.setSection(.hidden, identifier: "com.c:C")
        both.setSection(.hidden, identifier: "com.b:B")
        both.setSection(.hidden, identifier: "com.d:D")
        both.setSection(.visible, identifier: "com.c:C")
        #expect(both.members(of: .visible) == ["com.a:A", "com.c:C"])
    }

    @Test("An item that goes to a third section and then to the one it left is still at its place; one new to a section goes last")
    func otherSections() {
        var record = record(["com.a:A", "com.b:B", "com.c:C"])
        record.setSection(.hidden, identifier: "com.b:B")
        record.setSection(.alwaysHidden, identifier: "com.b:B")
        record.setSection(.visible, identifier: "com.b:B")
        #expect(record.members(of: .visible) == ["com.a:A", "com.b:B", "com.c:C"], "Visible's slot is kept through the other section")
        record.setSection(.visible, identifier: "com.new:N")
        #expect(record.members(of: .visible).last == "com.new:N")
    }

    @Test("A batch or a group goes out and comes back in its original order, together or one by one, however the members are listed")
    func batchRoundTrip() {
        let start = ["com.a:A", "com.g1:G1", "com.g2:G2", "com.g3:G3", "com.b:B"]
        // Together, listed in order and reversed.
        for listed in [["com.g1:G1", "com.g2:G2", "com.g3:G3"], ["com.g3:G3", "com.g1:G1", "com.g2:G2"]] {
            var record = record(start)
            record.setSection(.hidden, identifiers: listed)
            #expect(record.members(of: .visible) == ["com.a:A", "com.b:B"])
            record.setSection(.visible, identifiers: listed)
            #expect(record.members(of: .visible) == start, "\(listed)")
        }
        // One by one, in order and in reverse.
        for sequence in [["com.g1:G1", "com.g2:G2", "com.g3:G3"], ["com.g3:G3", "com.g2:G2", "com.g1:G1"]] {
            var record = record(start)
            record.setSection(.hidden, identifiers: ["com.g1:G1", "com.g2:G2", "com.g3:G3"])
            for key in sequence { record.setSection(.visible, identifier: key) }
            #expect(record.members(of: .visible) == start, "\(sequence)")
        }
    }

    @Test("A second round trip lands where the first did")
    func secondRoundTrip() {
        var record = record(["com.a:A", "com.b:B", "com.c:C", "com.d:D"])
        for _ in 0 ..< 3 {
            record.setSection(.hidden, identifier: "com.b:B")
            record.setSection(.visible, identifier: "com.b:B")
            #expect(record.members(of: .visible) == ["com.a:A", "com.b:B", "com.c:C", "com.d:D"])
        }
    }

    @Test("An item never assigned (Visible by default) that leaves while another Visible item is recorded comes back by its drawn neighbours")
    func unassignedItem() {
        // The bar draws A, X, C, D; only X is recorded.
        var after = record(["com.x:X"])
        let drawn = ["com.a:A", "com.x:X", "com.c:C", "com.d:D"]
        after.setSection(.hidden, identifier: "com.c:C", drawn: drawn)
        #expect(after.members(of: .visible) == ["com.x:X"])
        after.setSection(.visible, identifier: "com.c:C")
        #expect(after.members(of: .visible) == ["com.x:X", "com.c:C"], "after X, as the bar draws it")
        // Drawn before X: before X.
        var before = record(["com.x:X"])
        before.setSection(.hidden, identifier: "com.c:C", drawn: ["com.a:A", "com.c:C", "com.x:X"])
        before.setSection(.visible, identifier: "com.c:C")
        #expect(before.members(of: .visible) == ["com.c:C", "com.x:X"])
        // With nothing drawn to go by it is last, as it was.
        var blind = record(["com.x:X"])
        blind.setSection(.hidden, identifier: "com.c:C")
        blind.setSection(.visible, identifier: "com.c:C")
        #expect(blind.members(of: .visible) == ["com.x:X", "com.c:C"])
    }

    @Test("A first-time group of Visible-by-default items, with recorded neighbours, comes back in the order it left")
    func firstTimeGroup() {
        // The bar draws X, G1, G2, Y; only X and Y are recorded.
        let drawn = ["com.x:X", "com.g1:G1", "com.g2:G2", "com.y:Y"]
        var together = record(["com.x:X", "com.y:Y"])
        together.setSection(.hidden, identifiers: ["com.g1:G1", "com.g2:G2"], drawn: drawn)
        together.setSection(.visible, identifiers: ["com.g1:G1", "com.g2:G2"])
        #expect(together.members(of: .visible) == ["com.x:X", "com.g1:G1", "com.g2:G2", "com.y:Y"])
        // One by one, in either order (an undo can come back in any).
        for order in [["com.g1:G1", "com.g2:G2"], ["com.g2:G2", "com.g1:G1"]] {
            var single = record(["com.x:X", "com.y:Y"])
            single.setSection(.hidden, identifiers: ["com.g1:G1", "com.g2:G2"], drawn: drawn)
            for key in order { single.setSection(.visible, identifier: key) }
            #expect(single.members(of: .visible) == ["com.x:X", "com.g1:G1", "com.g2:G2", "com.y:Y"], "\(order)")
        }
    }

    @Test("A long departure is remembered beyond the nearest few neighbours")
    func longDeparture() {
        let members = (1 ... 30).map { "com.m\($0):M\($0)" }
        let start = ["com.a:A"] + members + ["com.b:B"]
        var record = record(start)
        record.setSection(.hidden, identifiers: members)
        #expect(record.members(of: .visible) == ["com.a:A", "com.b:B"])
        // They come back one by one, the last first: each finds its place by what is still there.
        for key in members.reversed() { record.setSection(.visible, identifier: key) }
        #expect(record.members(of: .visible) == start)
    }

    @Test("A forgotten item keeps no slot, and a record saved before slots were kept still loads")
    func forgetAndLoad() throws {
        var record = record(["com.a:A", "com.b:B", "com.c:C"])
        record.setSection(.hidden, identifier: "com.b:B")
        let data = try JSONEncoder().encode(record)
        let again = try JSONDecoder().decode(SectionLayoutRecord.self, from: data)
        #expect(again == record, "the slot survives a save and a load")
        record.remove("com.b:B")
        #expect(record.departed == nil)
        // A record saved before slots were kept has no such field.
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        fields["departed"] = nil
        let old = try JSONDecoder().decode(SectionLayoutRecord.self, from: JSONSerialization.data(withJSONObject: fields))
        #expect(old.members(of: .visible) == ["com.a:A", "com.c:C"])
        #expect(old.departed == nil)
    }
}
