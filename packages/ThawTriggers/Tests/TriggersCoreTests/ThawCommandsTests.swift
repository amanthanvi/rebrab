//
//  ThawCommandsTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import TriggersCore

@Suite("Rebrab commands")
struct ThawCommandsTests {
    private func query(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    @Test("Holding an item asks reveal-item to keep it shown")
    func holdURL() {
        let url = ThawCommands.hold(itemID: "com.example.app:Item:1")
        #expect(url.scheme == "rebrab")
        #expect(url.host == "reveal-item")
        #expect(query(url) == ["item-id": "com.example.app:Item:1", "hold": "true"])
    }

    @Test("Releasing an item uses release-item with the same id")
    func releaseURL() {
        let url = ThawCommands.release(itemID: "com.example.app:Item")
        #expect(url.host == "release-item")
        #expect(query(url) == ["item-id": "com.example.app:Item"])
    }

    @Test("Listing items asks Rebrab to answer on the module's own scheme")
    func listItemsURL() {
        let url = ThawCommands.listItems(callbackScheme: "com.amanthanvi.rebrab.module.triggers", requestID: "7")
        #expect(url.host == "list-items")
        #expect(query(url) == ["callback": "com.amanthanvi.rebrab.module.triggers://list-items", "requestId": "7"])
    }
}

@Suite("Rebrab item list")
struct ThawItemListTests {
    private func callback(_ json: String) -> URL {
        var components = URLComponents(string: "com.amanthanvi.rebrab.module.triggers://list-items")!
        components.queryItems = [URLQueryItem(name: "data", value: json)]
        return components.url!
    }

    @Test("A successful reply gives the items in the order Rebrab sent them")
    func readsItems() throws {
        let url = callback(#"{"operation":"list-items","requestId":"7","status":"success","data":{"version":1,"items":[{"id":"com.example.app:Item","name":"Example","section":"hidden","bundleId":"com.example.app"},{"id":"other:Item","name":"Other","section":"visible"}]}}"#)
        let reply = try #require(ThawItemList.reply(fromCallback: url))
        #expect(reply.requestID == "7")
        #expect(reply.items == .success([
            ThawItem(id: "com.example.app:Item", name: "Example", section: "hidden", bundleId: "com.example.app"),
            ThawItem(id: "other:Item", name: "Other", section: "visible", bundleId: nil),
        ]))
    }

    @Test("An error reply keeps Rebrab's explanation")
    func readsErrors() throws {
        let url = callback(#"{"operation":"list-items","requestId":"8","status":"error","error":"permissionMissing","details":"Accessibility permission is not granted"}"#)
        let reply = try #require(ThawItemList.reply(fromCallback: url))
        #expect(reply.items == .failure(.thaw(code: "permissionMissing", details: "Accessibility permission is not granted")))
    }

    @Test("Anything that isn't a list-items reply is ignored")
    func ignoresOtherURLs() {
        #expect(ThawItemList.reply(fromCallback: URL(string: "com.amanthanvi.rebrab.module.triggers://other?data=%7B%7D")!) == nil)
        #expect(ThawItemList.reply(fromCallback: callback("not json")) == nil)
    }
}

@Suite("Rebrab profile commands")
struct ThawProfileCommandsTests {
    private func query(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    private func callback(_ host: String, _ json: String) -> URL {
        var components = URLComponents(string: "com.amanthanvi.rebrab.module.triggers://\(host)")!
        components.queryItems = [URLQueryItem(name: "data", value: json)]
        return components.url!
    }

    @Test("Switching profile names the profile and a callback on the module's scheme")
    func applyURL() {
        let id = UUID()
        let url = ThawCommands.applyProfile(profileID: id, callbackScheme: "com.amanthanvi.rebrab.module.triggers", requestID: "9")
        #expect(url.host == "apply-profile")
        #expect(query(url) == [
            "profile-id": id.uuidString, "requestId": "9", "callback": "com.amanthanvi.rebrab.module.triggers://apply-profile",
        ])
    }

    @Test("An automatic request carries the episode alongside its request ID")
    func includesEpisodeInApplyRequest() {
        let episode = UUID()
        let url = ThawCommands.applyProfile(profileID: UUID(), callbackScheme: "module", requestID: "r1", episodeGeneration: episode)
        #expect(query(url)["profile-episode"] == episode.uuidString)
        #expect(query(url)["requestId"] == "r1")
    }

    @Test("A correlated unverified reply can report settings without claiming success")
    func unverifiedProfileReply() throws {
        let profile = UUID(), episode = UUID()
        let data = """
        {
          "requestId": "r1", "operation": "apply-profile", "status": "unverified",
          "details": "The arrangement could not be verified",
          "data": { "profileId": "\(profile.uuidString)", "profileEpisode": "\(episode.uuidString)", "settingsApplied": true }
        }
        """
        let reply = try #require(ThawProfileReplies.applied(fromCallback: callback("apply-profile", data)))
        #expect(reply.requestID == "r1")
        #expect(reply.profileID == profile)
        #expect(reply.episodeGeneration == episode)
        #expect(reply.settingsApplied)
        #expect(reply.outcome == .unverified)
        #expect(reply.problem == "The arrangement could not be verified")
    }

    @Test("The hidden section is held and released by name")
    func sectionURLs() {
        #expect(ThawCommands.holdHiddenSection().host == "reveal-section")
        #expect(query(ThawCommands.holdHiddenSection()) == ["section": "hidden", "hold": "true"])
        #expect(ThawCommands.releaseHiddenSection().host == "release-section")
        #expect(query(ThawCommands.releaseHiddenSection()) == ["section": "hidden"])
    }

    @Test("The Spaces requests are bare rebrab:// URLs, so the sender is checked like any other")
    func spacesURLs() {
        #expect(ThawCommands.watchSpaces().absoluteString == "rebrab://watch-spaces")
        #expect(ThawCommands.unwatchSpaces().absoluteString == "rebrab://unwatch-spaces")
    }

    @Test("A profile list names the profiles and the active one")
    func readsProfiles() throws {
        let work = UUID(), home = UUID()
        let json = #"{"requestId":"3","operation":"list-profiles","status":"success","data":{"version":1,"activeProfileId":"\#(home.uuidString)","profiles":[{"id":"\#(work.uuidString)","name":"Work","isActive":false},{"id":"\#(home.uuidString)","name":"Home","isActive":true}]}}"#
        let reply = try #require(ThawProfileReplies.listing(fromCallback: callback("list-profiles", json)))
        #expect(reply.requestID == "3")
        #expect(reply.activeProfileID == home)
        #expect(reply.profiles == .success([ThawProfile(id: work, name: "Work", isActive: false), ThawProfile(id: home, name: "Home", isActive: true)]))
    }

    @Test("An applied profile reports no problem, and a refused one says why")
    func readsApplied() throws {
        let ok = #"{"requestId":"4","operation":"apply-profile","status":"success","data":{"version":1,"outcome":"applied"}}"#
        #expect(try #require(ThawProfileReplies.applied(fromCallback: callback("apply-profile", ok))).problem == nil)
        let bad = #"{"requestId":"4","operation":"apply-profile","status":"error","error":"profilesOff","details":"Profiles are turned off"}"#
        #expect(try #require(ThawProfileReplies.applied(fromCallback: callback("apply-profile", bad))).problem == "Profiles are turned off")
        #expect(ThawProfileReplies.applied(fromCallback: callback("list-profiles", ok)) == nil)
    }

    @Test("Only the reply to the request in flight counts")
    @MainActor
    func profileSource() throws {
        let source = ThawProfileSource()
        var active: UUID?
        source.onActiveProfile = { active = $0 }
        var requested: String?
        source.request = { requested = $0 }
        let id = UUID()
        let stray = ThawProfileReplies.Listing(requestID: "x", profiles: .success([]), activeProfileID: id)
        source.receive(stray)
        #expect(active == nil)
        source.refresh()
        source.receive(ThawProfileReplies.Listing(requestID: "other", profiles: .success([]), activeProfileID: id))
        #expect(active == nil)
        source.receive(ThawProfileReplies.Listing(requestID: requested, profiles: .success([ThawProfile(id: id, name: "A", isActive: true)]), activeProfileID: id))
        #expect(active == id)
        #expect(source.profiles.map(\.name) == ["A"])
    }
}
