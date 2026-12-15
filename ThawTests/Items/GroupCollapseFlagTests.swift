//
//  GroupCollapseFlagTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// Collapse is gone (#292): it only flipped a stored flag that nothing drew. Show as Folder is the one-item form of a
/// group. Groups saved with the flag, in the record or in a profile, still load and save it as it was; nothing writes it.
@MainActor
@Suite("A saved group's collapse flag (#292)", .serialized, .scratchDefaults)
struct GroupCollapseFlagTests {
    private let suites = ScratchSuites(prefix: "GroupCollapseFlag")

    /// A group set as a build with Collapse saved it: one collapsed group of two members.
    private static let savedByAnOlderBuild = Data("""
    {"version":1,"groups":[{"id":"6F1C2E2A-3B4D-4E5F-8A9B-0C1D2E3F4A5B","name":"Tools",\
    "memberIdentifiers":["com.example.a:A","com.example.b:B"],"isCollapsed":true}],"suppressedAutomaticNamespaces":[]}
    """.utf8)

    private static let id = UUID(uuidString: "6F1C2E2A-3B4D-4E5F-8A9B-0C1D2E3F4A5B")

    @Test("An older record's collapsed group loads, survives an edit and loads again as it was")
    func recordRoundTrips() throws {
        let defaults = try #require(suites.make())
        defaults.set(Self.savedByAnOlderBuild, forKey: Defaults.Key.menuBarItemGroups.rawValue)
        let id = try #require(Self.id)

        let manager = MenuBarItemGroupManager(defaults: defaults)
        #expect(manager.groupSet.group(id: id)?.isCollapsed == true)

        // Any edit saves the whole set again.
        manager.rename(.user(id), to: "Renamed", members: [])
        let reloaded = MenuBarItemGroupManager(defaults: defaults)
        #expect(reloaded.groupSet.group(id: id)?.name == "Renamed")
        #expect(reloaded.groupSet.group(id: id)?.isCollapsed == true, "the flag is kept, not reset")
    }

    @Test("A profile's group set with the flag decodes and encodes it unchanged")
    func profileGroupsRoundTrip() throws {
        let decoded = try JSONDecoder().decode(MenuBarItemGroupSet.self, from: Self.savedByAnOlderBuild)
        let id = try #require(Self.id)
        #expect(decoded.group(id: id)?.isCollapsed == true)
        let again = try JSONDecoder().decode(MenuBarItemGroupSet.self, from: JSONEncoder().encode(decoded))
        #expect(again == decoded)
    }

    @Test("Nothing offers Collapse or writes the flag: the Groups list and the item menu have no such entry")
    func noCollapseInTheSource() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let menus = ["Thaw/Settings/SettingsPanes/Layout/MenuBarLayoutGroupsSection.swift", "Thaw/Panels/LayoutBar/LayoutBarItemMenu.swift"]
        for path in menus {
            let source = try String(contentsOf: root.appending(path: path), encoding: .utf8)
            #expect(!source.contains("\"Collapse"), "\(path) offers Collapse")
            #expect(!source.contains("\"Expand"), "\(path) offers Expand")
            #expect(!source.contains("isCollapsed"), "\(path) reads the flag")
        }
        let enumerator = try #require(FileManager.default.enumerator(at: root.appending(path: "Thaw"), includingPropertiesForKeys: nil))
        var writers: [String] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let source = try String(contentsOf: url, encoding: .utf8)
            if source.contains("setCollapsed(") { writers.append(url.lastPathComponent) }
        }
        #expect(writers.isEmpty, "the flag is written in \(writers)")
    }
}
