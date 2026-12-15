//
//  FolderStyleEntriesTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import Testing
@testable import Thaw

/// #460, item 3: a stored folder style keeps what this build doesn't use, and a known field is rewritten only when this
/// build changed it.
@MainActor
@Suite("Folder style entries")
struct FolderStyleEntriesTests {
    private typealias Style = GroupFolders.Style

    @Test("A new entry is stored as it was before #460")
    func newEntryIsTodaysForm() throws {
        let style = Style(symbol: "star", color: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), text: "A")
        let entry = try #require(FolderStyleEntries.entry(for: style, over: nil))
        #expect(entry as? [String: String] == ["symbol": "star", "color": "#FF0000", "text": "A"])
        #expect(FolderStyleEntries.entry(for: Style(), over: nil) == nil)
    }

    @Test("Two keys for one group, in another letter case, make the store incomplete; one key per group stays complete")
    func duplicateKeysAreIncomplete() {
        let id = UUID()
        let upper = id.uuidString, lower = id.uuidString.lowercased()
        let duplicated = FolderStyleEntries.load([upper: ["symbol": "star"], lower: ["symbol": "bolt", "future": 7]])
        #expect(!duplicated.complete, "a save would keep one entry and drop the other's fields (#478)")
        #expect(duplicated.stored.count == 1)
        #expect(FolderStyleEntries.load([lower: ["symbol": "bolt"]]).complete, "control: a lowercase key alone reads")
        #expect(FolderStyleEntries.load([upper: ["symbol": "star"], UUID().uuidString: ["symbol": "bolt"]]).complete)
    }

    @Test("A field this build doesn't know is kept through an edit, whatever its type")
    func unknownFieldsAreCarried() throws {
        for value in Self.futureValues {
            let stored: [String: Any] = ["symbol": "star", "future": value]
            var style = Style.decoded(from: stored)
            style.text = "B"
            let entry = try #require(FolderStyleEntries.entry(for: style, over: stored))
            #expect(entry["text"] as? String == "B")
            #expect(entry["symbol"] as? String == "star")
            #expect(Self.sameValue(entry["future"], value))
        }
    }

    /// A known field's stored value this build can't use: a colour it can't read, a number, another picture format, text
    /// over its cap, a symbol that isn't text.
    private static let unusable: [String: (key: String, value: Any)] = [
        "colorText": ("color", "#GGGGGG"), "colorNumber": ("color", 5), "image": ("image", "x.heic"), "text": ("text", "ABCD"),
        "symbol": ("symbol", 7),
    ]

    @Test("A known field this build can't use is kept until it's set", arguments: ["colorText", "colorNumber", "image", "text", "symbol"])
    func unusableKnownFieldKeptUntilSet(name: String) throws {
        let (key, value) = try #require(Self.unusable[name])
        let stored: [String: Any] = [key: value, "future": "kept"]
        var style = Style.decoded(from: stored)
        // Another field changes: this one stays as stored.
        let other = key == "symbol" ? "color" : "symbol"
        if other == "symbol" { style.symbol = "bolt" } else { style.color = .systemBlue }
        let edited = try #require(FolderStyleEntries.entry(for: style, over: stored))
        #expect(Self.sameValue(edited[key], value))
        // This field is set: the new value replaces it.
        var set = Style.decoded(from: edited)
        switch key {
        case "color": set.color = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        case "image": set.imageName = UUID().uuidString + ".png"
        case "text": set.text = "Z"
        default: set.symbol = "leaf"
        }
        let replaced = try #require(FolderStyleEntries.entry(for: set, over: edited))
        #expect(!Self.sameValue(replaced[key], value))
        #expect(replaced["future"] as? String == "kept")
    }

    @Test("Back to the default look, an entry stays while it carries anything, and goes when it doesn't")
    func defaultLook() {
        #expect(FolderStyleEntries.entry(for: Style(), over: ["symbol": "star"]) == nil)
        #expect(FolderStyleEntries.entry(for: Style(), over: ["symbol": "folder"]) == nil)
        let carried = FolderStyleEntries.entry(for: Style(), over: ["symbol": "star", "future": 1])
        #expect(carried?["future"] as? Int == 1)
        #expect(carried?["symbol"] as? String == "folder")
        let unusable = FolderStyleEntries.entry(for: Style(), over: ["image": "x.heic"])
        #expect(unusable?["image"] as? String == "x.heic")
    }

    @Test("The store merges folders' entries and keeps a non-folder's entry as stored")
    func storeKeepsForeignEntries() {
        let folder = UUID(), foreign = UUID(), turnedOff = UUID()
        let stored: [UUID: [String: Any]] = [
            folder: ["symbol": "star", "future": 1],
            foreign: ["future": [1, 2]],
            turnedOff: ["symbol": "bolt"],
        ]
        let store = FolderStyleEntries.store(
            styles: [folder: Style(symbol: "leaf"), turnedOff: Style(symbol: "bolt")],
            stored: stored,
            folders: [folder],
            foreign: [foreign]
        )
        #expect(store[folder]?["symbol"] as? String == "leaf")
        #expect(store[folder]?["future"] as? Int == 1)
        #expect(store[foreign]?["future"] as? [Int] == [1, 2])
        #expect(store[turnedOff] == nil, "a folder turned off here leaves the store, as before")
    }

    @Test("Picture names are found at any depth, keys included, and only Rebrab's own")
    func pictureNames() {
        let a = UUID().uuidString + ".png", b = UUID().uuidString + ".png", c = UUID().uuidString + ".png"
        let value: [String: Any] = ["image": a, "more": ["dark": [b, "x.png", 3]], c: true, "other": "folder"]
        #expect(FolderStyleEntries.pictureNames(in: value) == [a, b, c])
    }

    /// One value of each property-list type.
    static let futureValues: [Any] = [
        "text", 42, 2.5, true, Date(timeIntervalSinceReferenceDate: 700_000_000.25), Data([7, 8]), [1, "two"], ["k": "v"],
    ]

    /// Equal and of the same property-list type: a Bool that came back as a number, or the reverse, isn't the same (N6).
    static func sameValue(_ lhs: Any?, _ rhs: Any) -> Bool {
        guard let lhs else { return false }
        let left = lhs as AnyObject, right = rhs as AnyObject
        guard CFGetTypeID(left) == CFGetTypeID(right) else { return false }
        if let l = lhs as? NSNumber, let r = rhs as? NSNumber, CFGetTypeID(l) == CFNumberGetTypeID() {
            return l == r && CFNumberIsFloatType(l) == CFNumberIsFloatType(r)
        }
        return left.isEqual(right)
    }
}
