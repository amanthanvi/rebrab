//
//  TriggerHoldSnapshotTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleKit

@Suite("Trigger hold snapshots")
struct TriggerHoldSnapshotTests {
    private typealias Snapshot = TriggerHoldSnapshot
    private typealias Hold = TriggerHoldDescriptor

    private struct Frame: Codable {
        let holds: Snapshot
    }

    private func item(_ id: String, _ expiry: UInt64? = nil) -> Hold {
        Hold(key: .item(id), expiresAtNanoseconds: expiry)
    }

    private func hidden(_ expiry: UInt64? = nil) -> Hold {
        Hold(key: .hiddenSection, expiresAtNanoseconds: expiry)
    }

    @Test("Section first, then canonical item IDs in UTF-8 order, with exact continuous deadlines")
    func wireFormat() throws {
        let holds = [item("z:é", .max), item("a:clock:12:45:1", 0), hidden()]
        let snapshot = try Snapshot(holds)
        let json = #"[["hidden","noContinuousDeadline"],["a:clock:12:45:1","0"],["z:é","18446744073709551615"]]"#
        #expect(try JSONEncoder().encode(snapshot) == Data(json.utf8))
        #expect(try Snapshot(canonicalJSON: Data(json.utf8)) == snapshot)
        #expect(try JSONEncoder().encode(Snapshot(holds.reversed())) == Data(json.utf8))
        #expect(try JSONEncoder().encode(Snapshot([])) == Data("[]".utf8))
        #expect(try JSONEncoder().encode(Snapshot([item("z:e\u{301}")])) == JSONEncoder().encode(Snapshot([item("z:é")])))
    }

    @Test("Malformed, noncanonical and duplicate entries invalidate the entire array", arguments: [
        "null", "{}", "[[]]", "[null]", #"[["hidden"]]"#, #"[["hidden","1","extra"]]"#,
        #"[["","1"]]"#, #"[["hidden","1"],["hidden","2"]]"#, #"[["alwaysHidden","1"]]"#,
        #"[["a:1","1"],["hidden","1"]]"#, #"[["b:1","1"],["a:1","1"]]"#, #"[["a:1","1"],["a:1","2"]]"#,
        #"[["no-separator","1"]]"#, #"[["a:e\u0301","1"]]"#, #"[["a:t","-1"]]"#, #"[["a:t","01"]]"#,
        #"[["a:t","18446744073709551616"]]"#, #"[["a:t","1.0"]]"#, #"[["a:t","1e1"]]"#,
        #"[["a:t",1]]"#, #"[["a:t",false]]"#, #"[["a:t",null]]"#, #"[["a:t","+1"]]"#,
    ])
    func malformed(_ json: String) {
        #expect(throws: (any Error).self) { try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8)) }
    }

    @Test("Live item IDs preserve app names, instance suffixes and titles that import drafts cannot represent")
    func liveItems() throws {
        let items = [
            item("com.example.status:Status "), item("com.example.status:Status"),
            item("com.example.status:\nNow Playing"), item("com.example.status:"),
            item("-Helper App:Item-0:2"), item("com.example.status:" + String(repeating: "x", count: 301)),
        ]
        let selected = try Snapshot.select(items, retaining: Snapshot([]), at: 0)
        #expect(selected.omitted.isEmpty)
        #expect(try selected.snapshot == Snapshot(items))
        let bytes = try JSONEncoder().encode(selected.snapshot)
        let decoded = try Snapshot(canonicalJSON: bytes)
        #expect(decoded == selected.snapshot)
        #expect(try decoded.retained(from: selected.snapshot, at: 0, canonicalItemID: { $0 }) == selected.snapshot)
    }

    @Test("Local snapshots cannot masquerade as the section or contain equivalent keys twice")
    func localIdentities() {
        #expect(throws: (any Error).self) { try Snapshot([item("hidden")]) }
        #expect(throws: (any Error).self) { try Snapshot([item("a:é"), item("a:e\u{301}", 1)]) }
        #expect(throws: (any Error).self) { try Snapshot([hidden(1), hidden()]) }
    }

    /// With the section this fills the entire array. The slash, quote, backslash and emoji each cost more than one byte.
    private func fullSet() -> [Hold] {
        let large = (0 ..< 39).map { index in
            let prefix = "m:\(index)"
            return item(prefix + String(repeating: "x", count: 280 - prefix.utf8.count))
        }
        let last = "z:/\"\\🍏" + String(repeating: "x", count: 201)
        return [hidden()] + large + [item(last)]
    }

    @Test("Both directions fit the exact limit as inline JSON and shortening cannot grow the acknowledgment")
    func byteLimit() throws {
        let full = try Snapshot(fullSet())
        let bytes = try JSONEncoder().encode(full)
        #expect(bytes.count == 12_288)
        #expect(try Snapshot(canonicalJSON: bytes) == full)
        let frame = try JSONEncoder().encode(Frame(holds: full))
        #expect(frame.count == bytes.count + #"{"holds":}"#.utf8.count)
        #expect(frame.count + 1 <= ModuleEventFraming.maxLineBytes)
        #expect(try JSONDecoder().decode(Frame.self, from: frame).holds == full)
        let timed = try Snapshot(full.holds.map { Hold(key: $0.key, expiresAtNanoseconds: .max) })
        let ack = try full.retained(from: timed, at: 0, canonicalItemID: { $0 })
        #expect(ack == timed)
        #expect(try JSONEncoder().encode(ack).count == bytes.count)
    }

    @Test("Refuse overlong raw input and a compact input whose canonical encoding exceeds the limit by one byte")
    func overBudget() throws {
        let full = fullSet()
        let bytes = try JSONEncoder().encode(Snapshot(full))
        #expect(throws: (any Error).self) { try Snapshot(canonicalJSON: bytes + Data(" ".utf8)) }
        #expect(throws: (any Error).self) { try Snapshot(canonicalJSON: Data("[ ]".utf8)) }
        let larger = full.dropLast() + [item("z:/\"\\🍏" + String(repeating: "x", count: 202))]
        #expect(throws: (any Error).self) { try Snapshot(Array(larger)) }
        let compact = String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: #"\/"#, with: "x/")
        #expect(compact.utf8.count == 12_288)
        let frame = Data("{\"holds\":\(compact)}".utf8)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(Frame.self, from: frame) }
    }

    @Test("Live registrations get first choice, then new keys in order, skipping those that do not fit")
    func selection() throws {
        let existing = try Snapshot(fullSet())
        let new = [item("a:1"), item("b:2"), item("c:3")]
        let first = try Snapshot.select(new + existing.holds, retaining: existing, at: 10)
        #expect(first.snapshot == existing)
        #expect(first.omitted == new.map(\.key))
        let candidates = Array(existing.holds.dropFirst()) + [item("a:" + String(repeating: "1", count: 20))] + new.dropFirst()
        let second = try Snapshot.select(candidates.reversed(), retaining: existing, at: 10)
        #expect(second.snapshot.holds == [new[1]] + existing.holds.dropFirst())
        #expect(second.omitted == [.item("a:" + String(repeating: "1", count: 20)), .item("c:3")])
        let same = try Snapshot.select(candidates, retaining: existing, at: 10)
        #expect(same.snapshot == second.snapshot)
        #expect(same.omitted == second.omitted)
    }

    @Test("An expired key seeking a fresh hold loses priority and invalid local IDs surface as omitted")
    func expiredPriority() throws {
        let desired = fullSet()
        let last = try #require(desired.last)
        let registrations = try Snapshot(desired.dropLast() + [Hold(key: last.key, expiresAtNanoseconds: 10)])
        let candidates = desired + [item("a:1"), item("no-separator")]
        let before = try Snapshot.select(candidates, retaining: registrations, at: 9)
        #expect(try before.snapshot == Snapshot(desired))
        #expect(before.omitted == [.item("a:1"), .item("no-separator")])
        let after = try Snapshot.select(candidates, retaining: registrations, at: 10)
        #expect(after.snapshot.holds.contains(item("a:1")))
        #expect(after.omitted == [.item("no-separator"), last.key])
    }

    @Test("Overlapping local owners contribute the latest unexpired time and untimed wins")
    func aggregate() throws {
        let desired = [hidden(9), hidden(11), hidden(15), item("a:A", 10), item("a:B", .max), item("a:B"), item("a:C", 8)]
        let result = try Snapshot.select(desired, retaining: Snapshot([]), at: 10)
        #expect(result.snapshot.holds == [hidden(15), item("a:B")])
        #expect(result.omitted.isEmpty)
        #expect(try Snapshot.select(desired.reversed(), retaining: Snapshot([]), at: 10).snapshot == result.snapshot)
    }

    @Test("A snapshot can only release or shorten this sender's existing registrations")
    func intersection() throws {
        let existing = try Snapshot([hidden(), item("a:a", 5), item("a:b", 12), item("a:c", 15), item("a:d"), item("a:e"), item("a:f", 11)])
        let desired = try Snapshot([hidden(20), item("a:a"), item("a:b", 30), item("a:c"), item("a:d", 10), item("a:f", 11), item("a:g")])
        let ack = try desired.retained(from: existing, at: 10, canonicalItemID: { $0 })
        #expect(ack.holds == [hidden(20), item("a:b", 12), item("a:c", 15), item("a:f", 11)])
        #expect(try ack.retained(from: existing, at: 20, canonicalItemID: { $0 }).holds.isEmpty)
        #expect(try Snapshot([]).retained(from: existing, at: 0, canonicalItemID: { $0 }).holds.isEmpty)
        #expect(try desired.retained(from: Snapshot([]), at: 0, canonicalItemID: { $0 }).holds.isEmpty)
    }

    @Test("An untimed request cannot outlive the section's original continuous deadline")
    func sectionExpiry() throws {
        let existing = try Snapshot([hidden(.max), item("a:1")])
        let desired = try Snapshot([hidden(), item("a:1")])
        #expect(try desired.retained(from: existing, at: .max - 1, canonicalItemID: { $0 }) == existing)
        #expect(try desired.retained(from: existing, at: .max, canonicalItemID: { $0 }).holds == [item("a:1")])
    }

    @Test("A host alias invalidates even a key that would not be retained")
    func hostIdentities() throws {
        let existing = try Snapshot([hidden(), item("app:Item-0")])
        let desired = try Snapshot([hidden(), item("app:_NS:1")])
        #expect(throws: (any Error).self) {
            try desired.retained(from: existing, at: 0, canonicalItemID: { _ in "app:Item-0" })
        }
    }
}
