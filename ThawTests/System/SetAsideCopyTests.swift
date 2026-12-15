//
//  SetAsideCopyTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// #460: a set-aside copy is written as a binary property list and counts only once it reads back equal; it lives beside
/// LayoutBackups, never in it, and Rebrab's own copies are capped.
@Suite("Set-aside copies")
struct SetAsideCopyTests {
    private static func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SetAsideCopyTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// A sub-second date, which an XML property list would round to the second.
    private static let created = Date(timeIntervalSinceReferenceDate: 812_345_678.123_456)

    private static func contents() -> SetAsideCopy.Contents {
        SetAsideCopy.Contents(
            parts: ["folderStyles"],
            defaults: [
                "MenuBarItemGroups": Data("{\"version\":9}".utf8),
                "MenuBarItemGroupManager.folderStyles": ["x": ["seen": created, "flag": true, "n": 3]],
            ],
            pictures: ["\(UUID().uuidString).png": Data([1, 2, 3])]
        )
    }

    @Test("A copy is a binary property list holding one record, read back equal, sub-second dates included")
    func writesAndReadsBack() throws {
        let folder = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let contents = Self.contents()

        let url = try SetAsideCopy.write(contents, kind: .user, in: folder, now: Self.created, build: "test")

        let data = try Data(contentsOf: url)
        var format = PropertyListSerialization.PropertyListFormat.xml
        let object = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
        #expect(format == .binary)
        let array = try #require(object as? [Any], "an array at the top, which defaults import refuses")
        #expect(array.count == 1)
        let record = try #require(array.first as? [String: Any])
        #expect(record["created"] as? Date == Self.created)
        #expect(NSDictionary(dictionary: record["defaults"] as? [String: Any] ?? [:]) == NSDictionary(dictionary: contents.defaults))
        #expect(record["pictures"] as? [String: Data] == contents.pictures)
        #expect(record["parts"] as? [String] == ["folderStyles"])
        #expect(url.lastPathComponent.hasPrefix("unreadable-user-"))
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
    }

    #if DEBUG
        /// Bytes that aren't a property list, then a binary property list that holds something else (#460, S1).
        @Test("A copy that reads back different is refused and removed", arguments: [0, 1])
        func copyIsReadBack(way: Int) throws {
            let folder = try Self.scratch()
            defer { try? FileManager.default.removeItem(at: folder) }
            let other = try way == 0
                ? Data("other".utf8)
                : PropertyListSerialization.data(fromPropertyList: [["format": 1]], format: .binary, options: 0)

            #expect(throws: SetAsideCopy.Failure.readBackFailed) {
                try SetAsideCopy.$writeForTesting.withValue({ _, url in try other.write(to: url) }) {
                    try SetAsideCopy.write(Self.contents(), kind: .user, in: folder, now: Self.created)
                }
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        }
    #endif

    @Test("Under a test run a copy goes only to a folder the test names, and without one there's no copy")
    func testRunNamesTheFolder() throws {
        try SetAsideCopy.$directoryOverride.withValue(nil) {
            // Required first, so a build that answered a folder here writes nothing to it.
            try #require(SetAsideCopy.directory() == nil)
            // Any of the three variables a test host can have, as TestHostEnvironment reads them (N-R2).
            for key in ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"] {
                #expect(SetAsideCopy.directory(environment: [key: "x"]) == nil, "\(key)")
            }
            #expect(SetAsideCopy.directory(environment: [:]) == SetAsideCopy.defaultDirectory(), "outside a test run")
            #expect(throws: SetAsideCopy.Failure.writeFailed) {
                try SetAsideCopy.write(Self.contents(), kind: .automatic, in: SetAsideCopy.directory(), now: Self.created)
            }
        }
    }

    @Test("A folder that can't be written fails the copy", arguments: [false, true])
    func unwritableFolderFails(readOnlyParent: Bool) throws {
        let scratch = try Self.scratch()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scratch.path)
            try? FileManager.default.removeItem(at: scratch)
        }
        let folder = scratch.appending(path: "SetAside", directoryHint: .isDirectory)
        if readOnlyParent {
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: scratch.path)
        } else {
            try Data([0]).write(to: folder)
        }

        #expect(throws: SetAsideCopy.Failure.writeFailed) {
            try SetAsideCopy.write(Self.contents(), kind: .user, in: folder, now: Self.created)
        }
    }

    @Test("Copies sit beside LayoutBackups, never in it, under a name its rings don't count")
    func asideIsNotABackup() throws {
        let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)
        let aside = SetAsideCopy.defaultDirectory(home: home, bundleID: "com.example.app")
        let backups = LayoutBackups.directory(home: home, bundleID: "com.example.app")
        #expect(aside.lastPathComponent == "SetAside")
        #expect(aside.deletingLastPathComponent() == backups.deletingLastPathComponent())
        #expect(aside != backups)
        let folder = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try SetAsideCopy.write(Self.contents(), kind: .automatic, in: folder, now: Self.created)
        #expect(LayoutBackups.Ring.of(fileName: url.lastPathComponent) == nil)
        LayoutBackups.prune(folder, ring: .user, keeping: 0)
        LayoutBackups.prune(folder, ring: .automatic, keeping: 0)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test("Rebrab's own copies keep the newest three; the user's are all kept")
    func automaticCopiesAreCapped() throws {
        let folder = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        var automatic: [URL] = []
        for second in 0 ..< 5 {
            try automatic.append(SetAsideCopy.write(Self.contents(), kind: .automatic, in: folder, now: Self.created.addingTimeInterval(Double(second))))
        }
        var user: [URL] = []
        for second in 0 ..< 4 {
            try user.append(SetAsideCopy.write(Self.contents(), kind: .user, in: folder, now: Self.created.addingTimeInterval(Double(second))))
        }

        let names = try Set(FileManager.default.contentsOfDirectory(atPath: folder.path))
        #expect(names == Set((automatic.suffix(3) + user).map(\.lastPathComponent)))
    }
}
