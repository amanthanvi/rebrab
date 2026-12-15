//
//  FolderPriorSectionsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// #291: the notes of where a folder's members were, and the rule that puts them back, as values.
@Suite("Folder prior sections")
struct FolderPriorSectionsTests {
    private typealias Note = FolderPriorSections.Note

    private let folder = UUID()
    private let alpha = "com.example.Alpha:A"
    private let beta = "com.example.Beta:B"
    private let gamma = "com.example.Gamma:C"

    private func notes(_ entry: FolderPriorSections.Entry) -> FolderPriorSections {
        var notes = FolderPriorSections()
        notes.begin(folder)
        notes.note(entry.map { ($0.key, $0.value) }, in: folder)
        return notes
    }

    @Test("The first note wins; a new Folder on starts afresh; a folder with no entry is never noted")
    func firstNoteWins() {
        var notes = notes([alpha: Note(before: .visible, placed: .hidden)])
        notes.note([(alpha, Note(before: .hidden, placed: .hidden)), (beta, Note(before: .alwaysHidden, placed: .hidden))], in: folder)
        #expect(notes.entry(for: folder) == [alpha: Note(before: .visible, placed: .hidden), beta: Note(before: .alwaysHidden, placed: .hidden)])

        notes.begin(folder)
        #expect(notes.entry(for: folder) == [:], "an empty entry, not none")

        let legacy = UUID()
        notes.note([(alpha, Note(before: .visible, placed: .hidden))], in: legacy)
        #expect(notes.entry(for: legacy) == nil)
    }

    @Test("A noted member still where the folder put it goes back to its section; one already there isn't listed")
    func restoresNotedMembers() {
        let entry: FolderPriorSections.Entry = [
            alpha: Note(before: .visible, placed: .hidden),
            beta: Note(before: .alwaysHidden, placed: .hidden),
            gamma: Note(before: .hidden, placed: .hidden),
        ]
        let moves = FolderPriorSections.restore(members: [alpha, beta, gamma], entry: entry, current: { _ in .hidden }, live: [:])
        #expect(moves == [alpha: .visible, beta: .alwaysHidden])
    }

    @Test("A member somewhere other than where the folder put it stays: the later edit wins")
    func movedMemberStays() {
        let entry: FolderPriorSections.Entry = [alpha: Note(before: .alwaysHidden, placed: .hidden), beta: Note(before: .hidden, placed: .visible)]
        let current: [String: MenuBarSectionName] = [alpha: .visible, beta: .visible]
        let moves = FolderPriorSections.restore(members: [alpha, beta], entry: entry, current: { current[$0] ?? .hidden }, live: [:])
        #expect(moves == [beta: .hidden], "beta was placed in Visible, so it's still where the folder put it")
    }

    @Test("forget keeps an entry it empties; drop removes it (#364)")
    func forgetKeepsTheEntry() {
        var notes = notes([alpha: Note(before: .visible, placed: .hidden)])
        notes.forget([alpha, beta], in: folder)
        #expect(notes.entry(for: folder) == [:], "empty, not none: the folder isn't taken for one made before notes")
        notes.note([(beta, Note(before: .hidden, placed: .hidden))], in: folder)
        #expect(notes.entry(for: folder) == [beta: Note(before: .hidden, placed: .hidden)], "and it's noted again")

        var dropped = self.notes([alpha: Note(before: .visible, placed: .hidden)])
        dropped.drop([alpha], in: folder)
        #expect(dropped.entry(for: folder) == nil)

        let legacy = UUID()
        notes.forget([alpha], in: legacy)
        #expect(notes.entry(for: legacy) == nil, "a folder with no entry gets none")
    }

    @Test("stale: the joined keys the folder has a note for, less the carried ones; nonMembers: the notes of non-members (#364)")
    func staleAndNonMembers() {
        let entry: FolderPriorSections.Entry = [alpha: Note(before: .visible, placed: .hidden), beta: Note(before: .alwaysHidden, placed: .hidden)]
        #expect(FolderPriorSections.stale(joined: [alpha, gamma], carried: [], entry: entry) == [alpha], "gamma has no note")
        #expect(FolderPriorSections.stale(joined: [alpha, beta], carried: [beta], entry: entry) == [alpha], "a carried note stays")
        #expect(FolderPriorSections.stale(joined: [], carried: [], entry: entry).isEmpty)
        #expect(FolderPriorSections.nonMembers(of: entry, members: [beta, gamma]) == [alpha])
        #expect(FolderPriorSections.nonMembers(of: entry, members: [alpha, beta]).isEmpty)
    }

    @Test("A folder made before notes were kept sends its live members in Hidden to Visible, and nothing else")
    func legacyFolder() {
        let current: [String: MenuBarSectionName] = [alpha: .hidden, beta: .hidden, gamma: .alwaysHidden]
        let moves = FolderPriorSections.restore(
            members: [alpha, beta, gamma],
            entry: nil,
            current: { current[$0] ?? .visible },
            live: [alpha: "com.example.Alpha", gamma: "com.example.Gamma"]
        )
        #expect(moves == [alpha: .visible], "beta isn't running; gamma is in Always Hidden")
    }

    @Test("In a folder with notes, an unnoted member stays put, wherever it is")
    func unnotedMemberStays() {
        let moves = FolderPriorSections.restore(
            members: [alpha, beta],
            entry: [alpha: Note(before: .visible, placed: .hidden)],
            current: { $0 == beta ? .alwaysHidden : .hidden },
            live: [alpha: "com.example.Alpha", beta: "com.example.Beta"]
        )
        #expect(moves == [alpha: .visible])
    }

    @Test("An app's item that isn't a member follows its app when the app's restored members agree, and not otherwise")
    func lateAppItemFollows() {
        let x1 = "com.example.Xray:X1", x2 = "com.example.Xray:X2", x3 = "com.example.Xray:X3"
        let live: [String: String?] = [x1: "com.example.Xray", x2: "com.example.Xray", beta: "com.example.Beta"]
        let agree = FolderPriorSections.restore(
            members: [x1, beta],
            entry: [x1: Note(before: .visible, placed: .hidden), beta: Note(before: .hidden, placed: .hidden)],
            current: { _ in .hidden },
            live: live
        )
        #expect(agree == [x1: .visible, x2: .visible])

        let split = FolderPriorSections.restore(
            members: [x1, x3],
            entry: [x1: Note(before: .visible, placed: .hidden), x3: Note(before: .hidden, placed: .hidden)],
            current: { _ in .hidden },
            live: live
        )
        #expect(split == [x1: .visible], "the app was split before the folder, so x2 has no one section to follow")

        let removed = FolderPriorSections.restore(
            members: [x1],
            entry: [x1: Note(before: .visible, placed: .hidden), x2: Note(before: .alwaysHidden, placed: .hidden)],
            current: { _ in .hidden },
            live: live
        )
        #expect(removed == [x1: .visible], "x2 was noted and then taken out of the group: it isn't restored or carried")
    }

    @Test("Once the restore has run, every note goes except a move that didn't land")
    func settledNotes() {
        let entry: FolderPriorSections.Entry = [
            alpha: Note(before: .visible, placed: .hidden),
            beta: Note(before: .alwaysHidden, placed: .hidden),
            gamma: Note(before: .hidden, placed: .hidden),
            "com.example.Gone:G": Note(before: .visible, placed: .hidden),
        ]
        let now: [String: MenuBarSectionName] = [alpha: .visible, beta: .hidden, gamma: .hidden]
        let settled = FolderPriorSections.settled(entry: entry, moves: [alpha: .visible, beta: .alwaysHidden], now: { now[$0] ?? .hidden })
        #expect(settled == [alpha, gamma, "com.example.Gone:G"])

        var notes = notes(entry)
        notes.drop(settled, in: folder)
        #expect(notes.entry(for: folder) == [beta: Note(before: .alwaysHidden, placed: .hidden)])
        notes.drop([beta], in: folder)
        #expect(notes.entry(for: folder) == nil, "the entry goes with its last note")
    }

    @MainActor
    @Test("Notes are stored with fixed section names and read back; what can't be read counts as no note")
    func storage() throws {
        let suites = ScratchSuites(prefix: "FolderPriorSectionsTests")
        let defaults = try #require(suites.make())
        let empty = UUID()
        var notes = notes([alpha: Note(before: .alwaysHidden, placed: .hidden), beta: Note(before: .visible, placed: .hidden)])
        notes.begin(empty)
        notes.save(to: defaults)

        let stored = try #require(defaults.dictionary(forKey: FolderPriorSections.defaultsKey) as? [String: [String: [String: String]]])
        #expect(stored[folder.uuidString]?[alpha] == ["before": "alwaysHidden", "placed": "hidden"])
        #expect(stored[folder.uuidString]?[beta] == ["before": "visible", "placed": "hidden"])
        #expect(stored[empty.uuidString] == [:])
        let roundTrip = FolderPriorSections.load(from: defaults)
        #expect(roundTrip.values == notes)
        #expect(roundTrip.complete)

        let broken = UUID()
        let entry: [String: Any] = [
            alpha: ["before": "sideways", "placed": "hidden"],
            beta: ["before": "visible", "placed": "hidden", "future": 7],
            gamma: "nope",
        ]
        defaults.set([
            folder.uuidString: entry,
            broken.uuidString: "not a dictionary",
            "not-a-uuid": [alpha: ["before": "visible", "placed": "hidden"]],
        ], forKey: FolderPriorSections.defaultsKey)
        let read = FolderPriorSections.load(from: defaults)
        #expect(!read.complete)
        #expect(read.values.entry(for: folder) == [beta: Note(before: .visible, placed: .hidden)])
        #expect(read.values.entry(for: broken) == [:], "kept empty: no entry would read as a folder made before notes were kept")
        #expect(read.values.entries.count == 2)
    }

    @Test("Pruning keeps only the groups that are left")
    func prune() {
        var notes = notes([alpha: Note(before: .visible, placed: .hidden)])
        let other = UUID()
        notes.begin(other)
        notes.prune(keeping: [other])
        #expect(notes.entry(for: folder) == nil)
        #expect(notes.entry(for: other) == [:])
    }
}
