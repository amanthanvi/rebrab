//
//  JournalTrimTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import MenuBarControl
@testable import MenuBarControlCore
import Testing

/// The order journal drops the writes nothing reads, and nothing else: it is what puts the original menu bar back.
@Suite("A trimmed order journal")
struct JournalTrimTests {
    private let container = PreferenceContainer.menuBar(home: "/nonexistent")
    private let a = ItemKey("status:com.example.a::A")
    private let b = ItemKey("status:com.example.b::B")
    private let c = ItemKey("status:com.example.c::C")
    private let late = ItemKey("status:com.example.late::L")

    /// The table before Rebrab first wrote it. `late` appears afterwards.
    private var original: PositionTable {
        PositionTable(raw: [
            "module:Clock": .real(0), "module:BentoBox-0": .real(151), a.rawValue: .real(200.5), b.rawValue: .real(260), c.rawValue: .real(320),
        ])
    }

    private func withStore(
        _ table: PositionTable? = nil, _ body: (InMemoryPreferences, PositionTableStore, _ directory: URL) throws -> Void
    ) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-trim-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let preferences = InMemoryPreferences([container: [PositionTable.preferenceKey: (table ?? original).plist]])
        let journal = JournalStore(url: directory.appendingPathComponent("journal.json"), lock: testLock)
        try body(preferences, PositionTableStore(preferences: preferences, container: container, journal: journal), directory)
    }

    /// A journal as Rebrab 1.0 to 1.2 left it after years of moves: every write of every key, a key that appeared after the
    /// snapshot, an app Per-app hiding switched off, one it was switching off, and an Apple item.
    private func longJournal(openPlacement: Bool) throws -> (journal: Journal, table: PositionTable, open: TemporaryPosition?) {
        var journal = Journal()
        var table = original
        func move(_ key: ItemKey, to value: Double) {
            journal.recordTableWrite(before: table, changes: [PositionChange(key: key, from: table[key], to: value)], writer: "1.0")
            table = table.applying([PositionChange(key: key, from: table[key], to: value)])
        }
        move(a, to: 290)
        table = PositionTable(raw: table.raw.merging([late.rawValue: .real(240)]) { $1 })
        move(late, to: 270)
        move(b, to: 350)
        for key in [a, b, late] {
            let writes = try #require(journal.table.touched[key.rawValue]?.writes)
            let history = (0 ..< 200).map { JournalWrite(previous: .real(Double($0)), written: .real(Double($0 + 1)), at: writes[0].at, writer: "1.1") }
            let latest = JournalWrite(previous: .real(200), written: writes[0].written, at: writes[0].at + 60, writer: "1.2")
            journal.table.touched[key.rawValue]?.writes = writes + history + [latest]
        }
        journal.recordTrackedWrite(bundleID: "com.example.hidden", previous: true, written: false)
        journal.beginTrackedWrite(bundleID: "com.example.interrupted", previous: true, intended: false)
        journal.recordAppleHide(.siri, original: true)
        guard openPlacement else { return (journal, table, nil) }
        let open = try #require(TemporaryPosition(key: a, edge: .before, table: table))
        let write = JournalWrite(previous: table.raw[a.rawValue], written: .real(open.placed), at: Date(timeIntervalSince1970: 1_800_000_000))
        journal.table.touched[a.rawValue]?.writes.append(write)
        journal.markTemporaryPosition(open)
        return (journal, table.applying([open.move]), open)
    }

    @Test("However often an item moves, its key keeps four writes at most, with what it was at first and where it is now")
    func aKeyKeepsItsFirstWriteAndTheLatest() throws {
        try withStore { _, store, _ in
            for move in 0 ..< 60 {
                let key = move % 3 == 0 ? b : a
                try store.write(plan: { try PositionPlanner.move(key, move % 2 == 0 ? .before : .after, c, in: $0) })
                let journal = try store.journal.load(), table = try store.read()
                #expect(journal.table.original == original.raw)
                for (name, entry) in journal.table.touched {
                    #expect(entry.writes.count <= 4)
                    #expect(entry.writes.first?.previous == original.raw[name])
                    #expect(entry.writes.last?.written == table.raw[name])
                }
            }
            #expect(try store.journal.load().table.touched.count == 2)
        }
    }

    @Test("Closing a temporary placement ends the entry with the move before it, whatever was journaled while it was open")
    func aTemporaryPlacementComesOffCleanly() throws {
        var (journal, table, placement) = try longJournal(openPlacement: true)
        let open = try #require(placement)
        let before = try #require(journal.table.touched[a.rawValue]?.writes.dropLast().last)
        for move in 0 ..< 6 {
            let change = PositionChange(key: b, from: table[b], to: Double(500 + move))
            journal.recordTableWrite(before: table, changes: [change])
            table = table.applying([change])
            #expect(journal.pendingPosition == open)
        }
        journal.finishTemporaryPosition(open)
        #expect(journal.pendingPosition == nil)
        #expect(journal.table.touched[a.rawValue]?.writes.last == before)
        #expect(journal.table.touched[a.rawValue]?.writes.first?.previous == original.raw[a.rawValue])
    }

    @Test("Trimming a journal earlier versions wrote changes no answer it gives, nor what Restore puts back", arguments: [false, true])
    func restoresTheSame(openPlacement: Bool) throws {
        let (long, table, open) = try longJournal(openPlacement: openPlacement)
        var trimmed = long
        trimmed.table.trimHistory()
        #expect(trimmed.table.touched.values.allSatisfy { $0.writes.count == 3 })
        #expect(trimmed.table.original == long.table.original)
        #expect(trimmed.pendingPosition == open)
        #expect(trimmed.lateKeys.map(\.key) == long.lateKeys.map(\.key) && trimmed.lateKeys.map(\.predecessor) == long.lateKeys.map(\.predecessor))
        #expect(trimmed.lateKeys.map(\.firstValue) == long.lateKeys.map(\.firstValue))
        #expect(trimmed.tracked == long.tracked && trimmed.appleHides == long.appleHides)
        let restored = try [long, trimmed].map { journal in
            var result = PositionTable()
            try withStore(table) { _, store, _ in
                try store.journal.save(journal)
                let outcome = try store.restore()
                #expect(outcome.restored.contains(a) && outcome.placed == [late])
                #expect(try store.journal.load().table == TableJournal())
                result = try store.read()
            }
            return result
        }
        #expect(restored[0] == restored[1])
        for key in [a, b, c] { #expect(restored[1].raw[key.rawValue] == original.raw[key.rawValue]) }
    }

    // Fields this build doesn't know were never kept through a save. What it does know must be.
    @Test("One move shrinks an old file and keeps everything else in it", arguments: [false, true])
    func oneMoveShrinksAnOldFile(openPlacement: Bool) throws {
        let (long, table, open) = try longJournal(openPlacement: openPlacement)
        try withStore(table) { _, store, _ in
            try store.journal.save(long)
            var file = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: store.journal.url)) as? [String: Any])
            file["addedLater"] = ["note": 1]
            try JSONSerialization.data(withJSONObject: file).write(to: store.journal.url)
            let size = try Data(contentsOf: store.journal.url).count
            try store.write(plan: { try PositionPlanner.move(c, .after, late, in: $0) })
            #expect(try Data(contentsOf: store.journal.url).count < size / 10)
            let journal = try store.journal.load()
            #expect(journal.table.original == long.table.original)
            #expect(journal.pendingPosition == open)
            #expect(journal.tracked == decoded(long).tracked && journal.appleHides == decoded(long).appleHides)
            #expect(Set(journal.table.touched.keys) == Set(long.table.touched.keys).union([c.rawValue]))
            for (name, entry) in decoded(long).table.touched {
                #expect(journal.table.touched[name]?.writes.first == entry.writes.first)
                #expect(journal.table.touched[name]?.writes.last == entry.writes.last)
                #expect(journal.table.touched[name]?.afterSnapshot == entry.afterSnapshot)
                #expect(journal.table.touched[name]?.snapshotPredecessor == entry.snapshotPredecessor)
            }
        }
    }

    /// The journal as a file gives it back: dates to the second.
    private func decoded(_ journal: Journal) -> Journal {
        (try? JSONDecoder.journal.decode(Journal.self, from: JSONEncoder.journal.encode(journal))) ?? Journal()
    }

    @Test("A journal from a newer version is refused, and its file isn't touched")
    func aNewerJournalIsLeftAlone() throws {
        let (long, table, _) = try longJournal(openPlacement: true)
        try withStore(table) { preferences, store, _ in
            try store.journal.save(long)
            var file = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: store.journal.url)) as? [String: Any])
            file["version"] = Journal.currentVersion + 1
            let bytes = try JSONSerialization.data(withJSONObject: file)
            try bytes.write(to: store.journal.url)
            #expect(throws: JournalError.newerVersion(Journal.currentVersion + 1)) {
                try store.write(plan: { try PositionPlanner.move(c, .after, late, in: $0) })
            }
            #expect(try Data(contentsOf: store.journal.url) == bytes)
            #expect(preferences.writeCount == 0)
        }
    }

    @Test("A trimming save that fails leaves the old file whole and the menu bar as it was, and the next move goes on from it")
    func aFailedTrimLeavesTheOldFile() throws {
        let (long, table, _) = try longJournal(openPlacement: false)
        try withStore(table) { preferences, store, directory in
            try store.journal.save(long)
            let bytes = try Data(contentsOf: store.journal.url)
            let move = { (table: PositionTable) in try PositionPlanner.move(c, .after, late, in: table) }
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
            #expect(throws: (any Error).self) { try store.write(plan: move) }
            #expect(try Data(contentsOf: store.journal.url) == bytes)
            #expect(preferences.writeCount == 0)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try store.write(plan: move)
            #expect(preferences.writeCount == 1)
            #expect(try Data(contentsOf: store.journal.url).count < bytes.count / 10)
        }
    }
}
