//
//  NotchProfilePartTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// A profile's notch arrangement.
@MainActor
@Suite("Notch profiles")
struct NotchProfilePartTests {
    private let suiteName = "NotchProfilePartTests.\(UUID().uuidString)"
    private let moduleKeys = ["nowPlaying": ["tintsFromArtwork"], "weather": ["unit"], "calendar": ["warningLeadMinutes"]]

    /// A store holding what a profile may carry beside what it never may.
    private func store() -> UserDefaults {
        let store = UserDefaults(suiteName: suiteName)!
        store.set(true, forKey: "NotchSuiteEnabled")
        store.set(["weather", "nowPlaying"], forKey: "NotchModuleOrder")
        store.set(["nowPlaying"], forKey: "NotchEnabledModules")
        store.set(["widget": "nowPlaying.music", "gradient": false], forKey: "NotchTrayLeadingWidget")
        store.set(0.5, forKey: "NotchHoverDelay")
        store.set(true, forKey: "Notch.nowPlaying.tintsFromArtwork")
        store.set("fahrenheit", forKey: "Notch.weather.unit")
        store.set(Data("Zürich".utf8), forKey: "Notch.weather.home")
        store.set(["calendar-1"], forKey: "Notch.calendar.chosenCalendars")
        store.set(10, forKey: "Notch.calendar.warningLeadMinutes")
        store.set(["a"], forKey: "NotchNetworkAccess.weather")
        return store
    }

    private static let neverStored = ["NotchSuiteEnabled", "home", "Zürich", "chosenCalendars", "calendar-1", "NotchNetworkAccess"]

    @Test("Capture takes the listed suite keys and each module's declared keys, and nothing else")
    func captureTakesOnlyWhatAProfileMayCarry() {
        let store = store()
        defer { store.removePersistentDomain(forName: suiteName) }
        let part = NotchProfilePart.capture(from: store, moduleKeys: moduleKeys)

        #expect(part.suite["NotchModuleOrder"] == .strings(["weather", "nowPlaying"]))
        #expect(part.suite["NotchEnabledModules"] == .strings(["nowPlaying"]))
        #expect(part.suite["NotchHoverDelay"] == .number(0.5))
        #expect(part.suite["NotchTrayLeadingWidget"] == .table(["widget": .string("nowPlaying.music"), "gradient": .bool(false)]))
        #expect(part.suite["NotchSuiteEnabled"] == nil, "Use the notch is the user's switch alone")
        #expect(part.modules["nowPlaying"] == ["tintsFromArtwork": .bool(true)])
        #expect(part.modules["weather"] == ["unit": .string("fahrenheit")], "never a place")
        #expect(part.modules["calendar"] == ["warningLeadMinutes": .number(10)], "never which calendars")
    }

    @Test("An older profile and an older manifest have no notch part")
    func olderProfiles() throws {
        let profile = try JSONDecoder().decode(Profile.self, from: Data("{}".utf8))
        #expect(profile.notch == nil)
        #expect(profile.metadata.includesNotch == nil)
        let meta = try JSONDecoder().decode(ProfileMetadata.self, from: Data(#"{"id":"\#(UUID().uuidString)","name":"Old","createdAt":0,"modifiedAt":0}"#.utf8))
        #expect(meta.includesNotch == nil)
    }

    @Test("An export round-trips the notch part and carries only the keys a profile may hold")
    func exportRoundTrip() throws {
        let store = store()
        defer { store.removePersistentDomain(forName: suiteName) }
        var profile = try JSONDecoder().decode(Profile.self, from: Data("{}".utf8))
        // As from a hand-edited file imported earlier: keys a profile may never carry.
        var part = NotchProfilePart.capture(from: store, moduleKeys: moduleKeys)
        part.suite["NotchSuiteEnabled"] = .bool(true)
        part.modules["weather", default: [:]]["home"] = .string("Zürich")
        part.modules["calendar", default: [:]]["chosenCalendars"] = .strings(["calendar-1"])
        profile.notch = part
        #expect(profile.metadata.includesNotch == true)

        let entry = ProfileExportBuilder.entry(for: profile, meta: nil)
        let data = try JSONEncoder().encode(ProfileExportBundle(entries: [entry]))
        let json = try #require(String(data: data, encoding: .utf8))
        for key in Self.neverStored {
            #expect(!json.contains(key), "the export carries \(key)")
        }
        let read = try JSONDecoder().decode(ProfileExportBundle.self, from: data)
        let notch = try #require(read.entries.first?.profile.notch)
        #expect(notch.suite["NotchModuleOrder"] == .strings(["weather", "nowPlaying"]))
        #expect(notch.suite["NotchTrayLeadingWidget"] == part.suite["NotchTrayLeadingWidget"])
        #expect(notch.modules["nowPlaying"] == ["tintsFromArtwork": .bool(true)])
        #expect(notch == entry.profile.notch, "what was written is what is read")
    }

    @Test("Values keep their kind through a profile file")
    func valuesRoundTrip() throws {
        let values: [NotchProfileValue] = [.bool(true), .number(0.3), .string("glass"), .strings(["a", "b"]), .table(["k": .bool(false)])]
        for value in values {
            let read = try JSONDecoder().decode(NotchProfileValue.self, from: JSONEncoder().encode(value))
            #expect(read == value)
            #expect(NotchProfileValue(plist: value.plist) == value)
        }
        #expect(NotchProfileValue(plist: Data()) == nil, "a kind the notch never stores")
    }
}
