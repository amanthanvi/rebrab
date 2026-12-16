//
//  ProfileDisplaySetTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

@Suite("Profile display combinations")
struct ProfileDisplaySetTests {
    private static let builtin = ProfileDisplaySet.Display(id: "A", name: "Laptop")
    private static let dock = ProfileDisplaySet.Display(id: "B", name: "Studio")

    @Test("Display order is immaterial and names survive the profile manifest")
    func manifest() throws {
        let a = Self.builtin
        let b = Self.dock
        let set = try #require(ProfileDisplaySet([b, a]))
        #expect(set == ProfileDisplaySet([a, b]))
        let old = ProfileMetadata(id: UUID(), name: "Desk", createdAt: .now, modifiedAt: .now, associatedDisplayUUID: "B")
        let oldData = try JSONEncoder().encode(old)
        #expect(!String(decoding: oldData, as: UTF8.self).contains("associatedDisplaySet"))
        var profile = try JSONDecoder().decode(ProfileMetadata.self, from: oldData)
        #expect(profile.associatedDisplaySet == nil)
        profile.associatedDisplaySet = set
        let entry = try JSONDecoder().decode(ProfileMetadata.self, from: JSONEncoder().encode(profile))
        #expect(entry.associatedDisplaySet?.label == "Laptop + Studio")
        #expect(entry.associatedDisplayUUID == "B")
    }

    @Test("Unknown, missing and duplicated IDs never shrink to a different set")
    func invalid() throws {
        let a = Self.builtin
        let id = "ABCDEF00-1111-2222-3333-444444444444"
        for list: [ProfileDisplaySet.Display] in [
            [], [a, a], [a, .init(id: "", name: "Unknown")], [a, .init(id: " ", name: nil)],
            [.init(id: id.lowercased(), name: "First"), .init(id: id, name: "Second")],
            [.init(id: String(repeating: "X", count: 257), name: nil)],
        ] {
            #expect(ProfileDisplaySet(list) == nil)
            let data = try JSONEncoder().encode(list)
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(ProfileDisplaySet.self, from: data) }
        }
    }

    @Test("A set has one owner even after a rename, independent of the menu bar and Space")
    func ownership() throws {
        let original = try #require(ProfileDisplaySet([Self.builtin, Self.dock]))
        let renamed = try #require(ProfileDisplaySet([Self.dock, .init(id: "A", name: "New name")]))
        let office = ProfileMetadata(id: UUID(), name: "Office", createdAt: .now, modifiedAt: .now, associatedDisplayUUID: "A", associatedDisplaySet: original, associatedSpaceKey: "space")
        let home = ProfileMetadata(id: UUID(), name: "Home", createdAt: .now, modifiedAt: .now)
        var list = [office, home]
        ProfileAssociations.assignDisplaySet(renamed, to: home.id, in: &list)
        #expect(list[0].associatedDisplaySet == nil)
        #expect(list[0].associatedDisplayUUID == "A")
        #expect(list[0].associatedSpaceKey == "space")
        #expect(list[1].associatedDisplaySet == renamed)
        #expect(AutomationSummary.switches(of: list[1]).contains("New name + Studio"))
        ProfileAssociations.assignDisplaySet(nil, to: home.id, in: &list)
        #expect(list[1].associatedDisplaySet == nil)
    }
}

extension ProfileDisplaySetTests {
    @Test("Only arriving at a combination switches, even when the menu bar stays on the laptop")
    func exactMatchWins() throws {
        let desk = try #require(ProfileDisplaySet([Self.dock, Self.builtin]))
        let profile = ProfileMetadata(id: UUID(), name: "Desk", createdAt: .now, modifiedAt: .now, associatedDisplaySet: desk)
        let single = ProfileMetadata(id: UUID(), name: "Laptop", createdAt: .now, modifiedAt: .now, associatedDisplayUUID: "A")
        let space = ProfileMetadata(id: UUID(), name: "Space", createdAt: .now, modifiedAt: .now, associatedSpaceKey: "office")
        let list = [single, profile, space]
        var situation = DisplayProfileResolution.Situation(
            displayUUID: "A", previousDisplayUUID: "A", connectedUUIDs: ["A", "B"], previousConnectedUUIDs: ["A"]
        )
        func resolve() -> UUID? {
            DisplayProfileResolution.resolve(situation, profiles: list)?.id
        }
        #expect(resolve() == profile.id)
        situation.activeSpaceKey = "office"
        #expect(resolve() == nil)
        situation.activeSpaceKey = nil
        situation.focusFilterActive = true
        #expect(resolve() == nil)
        situation.focusFilterActive = false
        situation.activeProfileID = profile.id
        #expect(resolve() == nil)
        situation.activeProfileID = nil
        situation.previousConnectedUUIDs = ["B", "A"]
        situation.previousDisplayUUID = "B"
        #expect(resolve() == nil, "A manual choice survives a move between the same pair of displays")
        situation.previousDisplayUUID = "A"
        situation.connectedUUIDs = ["A"]
        #expect(resolve() == single.id)
        situation.connectedUUIDs = ["A", "B", "C"]
        #expect(resolve() == single.id, "A superset is a different combination")
        situation.previousConnectedUUIDs = ["A", "C"]
        #expect(resolve() == nil, "A different unbound set does not reapply the same display rule")
    }

    @Test("Incomplete display readings and ambiguous ownership do not fall through to a different rule")
    func uncertainty() throws {
        let desk = try #require(ProfileDisplaySet([Self.dock, Self.builtin]))
        let first = ProfileMetadata(id: UUID(), name: "Desk", createdAt: .now, modifiedAt: .now, associatedDisplaySet: desk)
        let second = ProfileMetadata(id: UUID(), name: "Other", createdAt: .now, modifiedAt: .now, associatedDisplaySet: desk)
        let single = ProfileMetadata(id: UUID(), name: "Laptop", createdAt: .now, modifiedAt: .now, associatedDisplayUUID: "A")
        var situation = DisplayProfileResolution.Situation(displayUUID: "A", previousDisplayUUID: "B")
        for connected: Set<String>? in [nil, [], ["B"]] {
            situation.connectedUUIDs = connected
            #expect(DisplayProfileResolution.resolve(situation, profiles: [single, first]) == nil)
        }
        situation.connectedUUIDs = ["A", "B"]
        #expect(DisplayProfileResolution.resolve(situation, profiles: [single, first, second]) == nil)
        var duplicateID = single
        duplicateID.associatedDisplaySet = desk
        #expect(DisplayProfileResolution.resolve(situation, profiles: [single, duplicateID]) == nil)
    }
}
