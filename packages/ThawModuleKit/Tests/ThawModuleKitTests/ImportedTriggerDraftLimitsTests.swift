//
//  ImportedTriggerDraftLimitsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleKit

@Suite("Imported trigger draft limits")
struct ImportedTriggerDraftLimitsTests {
    private typealias Limits = ImportedTriggerDraftLimits

    @Test("The key and the limits are pinned: Rebrab and the module both read them from here")
    func pinned() {
        #expect(Limits.key == "ImportedTriggerDraftsV1")
        #expect(Limits.maximumDrafts == 50 && Limits.maximumTriggers == 200 && Limits.maximumItems == 50)
        #expect(Limits.maximumTextLength == 300 && Limits.maximumBundleIDLength == 255 && Limits.maximumBytes == 256 * 1024)
    }

    @Test("Bundle IDs: letters, digits, dots, hyphens, underscores; not starting with a dot or hyphen; at most 255", arguments: [
        ("com.example.app", true), ("A", true), ("1.a-b_c", true), (String(repeating: "a", count: 255), true),
        (String(repeating: "a", count: 256), false), ("", false), (".hidden", false), ("-dash", false), ("_under", false),
        ("has space", false), ("café.app", false), ("a\u{202E}b", false), ("a:b", false),
    ])
    func bundleIDs(text: String, valid: Bool) {
        #expect(Limits.isBundleID(text) == valid)
    }

    @Test("Item identifiers: bundle ID, colon, title; nothing around; no control or direction characters; at most 300 scalars", arguments: [
        ("com.example.app:Item-0", true), ("com.example.app:A:1", true), ("com.example.app:é", true),
        ("com.example.app:" + String(repeating: "x", count: 284), true), ("com.example.app:" + String(repeating: "x", count: 285), false),
        ("com.example.app:", false), (":Item", false), ("noColon", false), (" com.example.app:Item", false), ("com.example.app:Item\n", false),
        ("com.example.app:It\u{7}em", false), ("com.example.app:It\u{202E}em", false), ("bad id:Item", false),
        ("com.example.app:e" + String(repeating: "\u{301}", count: 400), false),
    ])
    func itemIdentifiers(text: String, valid: Bool) {
        #expect(Limits.isItemIdentifier(text) == valid)
    }

    @Test("Names: not blank, at most 300 scalars, no control or direction characters", arguments: [
        ("Editor", true), ("  Editor  ", true), (String(repeating: "x", count: 300), true), (String(repeating: "x", count: 301), false),
        ("", false), ("   ", false), ("Ed\nitor", false), ("Ed\u{2028}itor", false), ("Ed\u{202E}itor", false), ("Ed\u{2066}itor", false),
        ("a" + String(repeating: "\u{301}", count: 400), false), ("👨‍👩‍👧 Family", true),
    ])
    func names(text: String, valid: Bool) {
        #expect(Limits.isName(text) == valid)
    }

    @Test("A draft is well formed with one to 50 distinct items, each well formed")
    func drafts() {
        func items(_ count: Int) -> [(id: String, name: String)] { (0 ..< count).map { ("com.example.h:Item\($0)", "Item") } }
        #expect(Limits.isWellFormed(appBundleID: "com.example.a", appName: "A", items: items(1)))
        #expect(Limits.isWellFormed(appBundleID: "com.example.a", appName: "A", items: items(50)))
        #expect(!Limits.isWellFormed(appBundleID: "com.example.a", appName: "A", items: items(51)))
        #expect(!Limits.isWellFormed(appBundleID: "com.example.a", appName: "A", items: []))
        #expect(!Limits.isWellFormed(appBundleID: "com.example.a", appName: "A", items: items(1) + items(1)), "The same item twice")
        #expect(!Limits.isWellFormed(appBundleID: "bad id", appName: "A", items: items(1)))
        #expect(!Limits.isWellFormed(appBundleID: "com.example.a", appName: " ", items: items(1)))
    }
}
