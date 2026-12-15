//
//  FolderNotesCompletenessTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// Wringer 02#3: the folder notes (what each member's section was before the folder) are saved by replacing the whole stored
/// value, so a read that lost anything must stop writes: the next save would write the smaller set over what the store held.
/// `FolderPriorSections.load` keeps what it can read and says whether it read everything; `GroupFolders` folds that into
/// `canWrite`, as it does for the folder list and the styles.
@MainActor
@Suite("Folder notes: what a read keeps and when it stops writes")
struct FolderNotesCompletenessTests {
    private let suites = ScratchSuites(prefix: "FolderNotesCompletenessTests")
    private typealias Note = FolderPriorSections.Note

    private static let folder = UUID()
    private static let member = "com.example.a:A"
    private static let note = ["before": "visible", "placed": "hidden"]

    private func scratch() throws -> UserDefaults {
        try #require(suites.make())
    }

    private func load(_ stored: Any?) throws -> (values: FolderPriorSections, complete: Bool) {
        let defaults = try scratch()
        if let stored { defaults.set(stored, forKey: FolderPriorSections.defaultsKey) }
        return FolderPriorSections.load(from: defaults)
    }

    @Test("Nothing stored is complete and empty; notes, or a folder with none, read in full")
    func readableStoresAreComplete() throws {
        let none = try load(nil)
        #expect(none.complete)
        #expect(none.values.entries.isEmpty)

        let full = try load([Self.folder.uuidString: [Self.member: Self.note]])
        #expect(full.complete)
        #expect(full.values.entry(for: Self.folder) == [Self.member: Note(before: .visible, placed: .hidden)])

        let empty = try load([Self.folder.uuidString: [String: Any]()])
        #expect(empty.complete)
        #expect(empty.values.entry(for: Self.folder) == [:], "a folder with no notes is present, not absent")
    }

    @Test("A store of the wrong kind reads as empty and incomplete")
    func wrongContainer() throws {
        let stored: [Any] = ["unreadable", [1, 2], 7, Data([1])]
        for value in stored {
            let read = try load(value)
            #expect(!read.complete, "\(value)")
            #expect(read.values.entries.isEmpty, "\(value)")
        }
    }

    @Test("A folder key that isn't a folder's ID is incomplete and the readable folders stay")
    func badFolderKey() throws {
        let read = try load([Self.folder.uuidString: [Self.member: Self.note], "not-a-uuid": [Self.member: Self.note]])
        #expect(!read.complete)
        #expect(read.values.entries.count == 1)
        #expect(read.values.entry(for: Self.folder)?[Self.member] == Note(before: .visible, placed: .hidden))
    }

    @Test("Two spellings of one folder ID are incomplete, not a silent choice between them")
    func duplicateFolderID() throws {
        let read = try load([
            Self.folder.uuidString.lowercased(): [Self.member: Self.note],
            Self.folder.uuidString.uppercased(): ["com.example.b:B": Self.note],
        ])
        #expect(!read.complete)
        #expect(read.values.entries.count == 1)
    }

    @Test("A folder whose entry isn't a dictionary stays present and empty, and the read is incomplete")
    func unreadableEntryStaysPresent() throws {
        let read = try load([Self.folder.uuidString: "nope"])
        #expect(!read.complete)
        #expect(read.values.entry(for: Self.folder) == [:], "absent would read as a folder made before notes were kept")
    }

    @Test("A note that can't be read is dropped from the read and makes it incomplete; its neighbours stay")
    func unreadableNotes() throws {
        let good: [String: Any] = ["com.example.good:G": Self.note]
        let cases: [(String, Any)] = [
            ("a section this build doesn't know", ["before": "sideways", "placed": "hidden"]),
            ("a note that isn't a dictionary", "nope"),
            ("a missing field", ["before": "visible"]),
            ("a field that isn't text", ["before": 3, "placed": "hidden"]),
        ]
        for (name, bad) in cases {
            var entry = good
            entry[Self.member] = bad
            let read = try load([Self.folder.uuidString: entry])
            #expect(!read.complete, Comment(rawValue: name))
            #expect(read.values.entry(for: Self.folder)?["com.example.good:G"] == Note(before: .visible, placed: .hidden), Comment(rawValue: name))
            #expect(read.values.entry(for: Self.folder)?[Self.member] == nil, Comment(rawValue: name))
        }
    }

    @Test("A note with a field this build doesn't know is read, and incomplete, so a save can't drop the field")
    func extraFieldIsIncomplete() throws {
        let fields: [String: Any] = ["before": "visible", "placed": "hidden", "future": 7]
        let read = try load([Self.folder.uuidString: [Self.member: fields]])
        #expect(!read.complete)
        #expect(read.values.entry(for: Self.folder)?[Self.member] == Note(before: .visible, placed: .hidden))
    }
}

/// `GroupFolders.swift:79`: the folder list and styles being readable is not enough; the notes count too.
@MainActor
@Suite("Folder notes stop folder writes when unreadable", .serialized, .scratchDefaults)
struct FolderNotesWriteGuardTests {
    private static let foldersKey = "MenuBarItemGroupManager.folderGroups"

    private func folders(notes: Any?, listing folder: UUID) throws -> (GroupFolders, URL) {
        if let notes { Defaults.store.set(notes, forKey: FolderPriorSections.defaultsKey) }
        Defaults.store.set([folder.uuidString], forKey: Self.foldersKey)
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (GroupFolders(iconDirectory: directory), directory)
    }

    @Test("Absent notes leave folder writes on; any note read that lost something turns them off")
    func canWriteFollowsNoteCompleteness() throws {
        let folder = UUID()
        let note = ["before": "visible", "placed": "hidden"]
        let cases: [(String, Any?, Bool)] = [
            ("absent", nil, true),
            ("complete", [folder.uuidString: ["com.example.a:A": note]], true),
            ("a key that isn't a folder", ["not-a-uuid": ["com.example.a:A": note]], false),
            ("the wrong kind of store", "unreadable", false),
            ("a note with an unknown field", [folder.uuidString: ["com.example.a:A": ["before": "visible", "placed": "hidden", "future": 7] as [String: Any]]], false),
        ]
        for (name, notes, writable) in cases {
            Defaults.store.removeObject(forKey: FolderPriorSections.defaultsKey)
            let (folders, directory) = try folders(notes: notes, listing: folder)
            defer { try? FileManager.default.removeItem(at: directory) }
            #expect(folders.canWrite == writable, Comment(rawValue: name))
        }
    }

    @Test("Readable notes load and stay available while writes are off")
    func readableNotesSurviveARefusal() throws {
        let folder = UUID()
        let fields: [String: Any] = ["before": "visible", "placed": "hidden", "future": 7]
        let notes: [String: Any] = [folder.uuidString: ["com.example.a:A": fields]]
        let (folders, directory) = try folders(notes: notes, listing: folder)
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(!folders.canWrite)
        #expect(folders.priorSectionsEntry(for: folder)?["com.example.a:A"] == .init(before: .visible, placed: .hidden))
        folders.restoreFolder(folder, priorSections: [:])
        #expect((Defaults.store.object(forKey: FolderPriorSections.defaultsKey) as? NSDictionary) == (notes as NSDictionary))
    }

    @Test("Complete notes keep folder writes on, and a note save then replaces the stored value")
    func completeNotesWrite() throws {
        let folder = UUID()
        let notes: [String: Any] = [folder.uuidString: ["com.example.a:A": ["before": "visible", "placed": "hidden"]]]
        let (folders, directory) = try folders(notes: notes, listing: folder)
        defer { try? FileManager.default.removeItem(at: directory) }

        #expect(folders.canWrite)
        folders.restoreFolder(folder, priorSections: [:])
        let stored = Defaults.store.dictionary(forKey: FolderPriorSections.defaultsKey) as? [String: [String: [String: String]]]
        #expect(stored?[folder.uuidString] == [:])
    }
}
