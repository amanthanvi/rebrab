//
//  ArtworkConsentTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import NotchCoreUI
import NotchNowPlaying
import Testing
@testable import Thaw

@MainActor
struct ArtworkConsentTests {
    private let name = "ArtworkConsentTests.\(UUID().uuidString)"
    private let player = "org.example.Player"
    private let module = NowPlayingModule.moduleID

    @Test("No built-in has consent. A player only gains access after three deliberate choices.")
    func independentChoices() throws {
        let store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        for app in ArtworkConsent.players { #expect(!ArtworkConsent.allows(app.id, in: store)) }
        #expect(ArtworkConsent.selected(in: store).isEmpty)
        #expect(!ArtworkConsent.enabled(in: store))
        let own = NotchDefaults(store: store, module: module)
        own.set(true, forKey: ArtworkConsent.lookupKey)
        own.set([player: true], forKey: ArtworkConsent.playersKey)
        NotchNetworkAccess.setAllowed(true, for: module, store: store)
        #expect(!ArtworkConsent.allows(player, in: store))
        ArtworkConsent.set(true, for: player, in: store)
        #expect(!ArtworkConsent.allows(player, in: store))
        store.set(true, forKey: ArtworkConsent.lookupKey)
        #expect(store.notchArtworkLookup)
        #expect(store.notchArtworkLookupApps == [player: true])
        #expect(ArtworkConsent.allows(player, in: store))
        #expect(!ArtworkConsent.allows("org.example.Other", in: store))
        NotchNetworkAccess.setAllowed(false, for: module, store: store)
        #expect(!ArtworkConsent.allows(player, in: store))
        NotchNetworkAccess.setAllowed(true, for: module, store: store)
        ArtworkConsent.set(false, for: player, in: store)
        #expect(!ArtworkConsent.allows(player, in: store))
        ArtworkConsent.set(true, for: player, in: store)
        NotchSettings.reset(in: store)
        #expect(!ArtworkConsent.allows(player, in: store))
        #expect(!store.notchArtworkLookup)
        #expect(store.notchArtworkLookupApps == nil)
        #expect(!NotchNetworkAccess.isAllowed(module, store: store))
    }

    @Test("Never opt in a local-library player or accept a string, numeric switch or malformed identifier")
    func refuseDefaults() throws {
        let store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        NotchNetworkAccess.setAllowed(true, for: module, store: store)
        ArtworkConsent.set(true, for: player, in: store)
        store.set("yes", forKey: ArtworkConsent.lookupKey)
        #expect(!ArtworkConsent.allows(player, in: store))
        store.set(1, forKey: ArtworkConsent.lookupKey)
        #expect(!ArtworkConsent.allows(player, in: store))
        store.set(true, forKey: ArtworkConsent.lookupKey)
        store.set([player: 1], forKey: ArtworkConsent.playersKey)
        #expect(!ArtworkConsent.allows(player, in: store))
        for id in Array(ArtworkConsent.excluded) + ["com.apple.music", "", "one", "org..app", ".org", "a/b.c", "a.😎"] {
            store.set([id: true], forKey: ArtworkConsent.playersKey)
            #expect(!ArtworkConsent.allows(id, in: store))
            #expect(!ArtworkConsent.selected(in: store).contains(id))
        }
        #expect(ArtworkConsent.players.allSatisfy { ArtworkConsent.eligible($0.id) })
    }

    @Test("Offline profiles may start playback without requesting Automation or changing artwork consent")
    func profile() throws {
        let store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let controller = NotchSuiteController(settings: NotchSettings(store: store), usesSystemPermissions: false)
        controller.permissionStatus = { _ in .notAsked }
        #expect(controller.profileMayNotTurnOn(module) == nil)
        #expect(controller.profileMayNotTurnOn("weather") != nil)
        let grant: [String: NotchProfileValue] = [
            ArtworkConsent.lookupKey: .bool(true), ArtworkConsent.playersKey: .table([player: .bool(true)]),
            NotchNetworkAccess.allowedModulesKey: .strings(["nowPlaying"]),
        ]
        let part = NotchProfilePart(suite: grant, modules: ["nowPlaying": grant])
        let safe = part.restricted(toModuleKeys: controller.profileModuleKeys)
        #expect(safe.suite.isEmpty)
        #expect(safe.modules.isEmpty)
        #expect(!ArtworkConsent.allows(player, in: store))
    }

    @Test("Unknown login, absent console and malformed lock data fail closed")
    func session() {
        let console = kCGSessionOnConsoleKey as String
        #expect(!ArtworkConsent.unlocked(session: nil))
        #expect(!ArtworkConsent.unlocked(session: [:]))
        #expect(!ArtworkConsent.unlocked(session: [console: false]))
        #expect(!ArtworkConsent.unlocked(session: [console: true, ScreenLock.sessionKey: "false"]))
        #expect(!ArtworkConsent.unlocked(session: [console: true, ScreenLock.sessionKey: true]))
        #expect(ArtworkConsent.unlocked(session: [console: true]))
        #expect(ArtworkConsent.unlocked(session: [console: true, ScreenLock.sessionKey: false]))
    }

    @Test("A player's missing-cover request has no generic module gate and cannot be reused after consent changes")
    func boundGrant() async throws {
        let store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        store.set(true, forKey: ArtworkConsent.lookupKey)
        ArtworkConsent.set(true, for: player, in: store)
        NotchNetworkAccess.setAllowed(true, for: module, store: store)
        let origin = try #require(AlbumQuery(artist: "Example", album: "One")?.searchURL)
        let other = try #require(AlbumQuery(artist: "Example", album: "Two")?.searchURL)
        let body: @Sendable (URLRequest) async throws -> (Data, URLResponse) = {
            (Data(), HTTPURLResponse(url: $0.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let request = ArtworkRoute.request(for: origin)
        let hosts = NowPlayingModule.networkHosts
        let generic = NotchNetworkAccess.gate(for: module, hosts: hosts, store: store, perform: body)
        await #expect(throws: NotchNetworkAccess.Refusal.accessOff) { try await generic.data(request) }
        let lease = NotchModuleAccess()
        let permit = NotchNetworkAccess.ArtworkPermit(player: player, origin: origin, current: { lease.isActive })
        let gate = NotchNetworkAccess.gate(for: module, hosts: hosts, store: store, artwork: permit, perform: body)
        _ = try await gate.data(request)
        await #expect(throws: NotchNetworkAccess.Refusal.accessOff) { try await gate.data(ArtworkRoute.request(for: other)) }
        ArtworkConsent.set(false, for: player, in: store)
        await #expect(throws: NotchNetworkAccess.Refusal.accessOff) { try await gate.data(request) }
        ArtworkConsent.set(true, for: player, in: store)
        lease.retire()
        await #expect(throws: NotchNetworkAccess.Refusal.accessOff) { try await gate.data(request) }
    }

    @Test("No module can send a first request to archive storage. Approved redirects discard proposed headers.")
    func redirects() throws {
        let release = "mbid-33333333-cccc-4111-8444-333333333333"
        let archive = try #require(URL(string: "https://archive.org/download/\(release)/\(release)-45_thumb250.jpg"))
        let origin = try #require(ArtworkRoute.imageURL(group: UUID(), size: 250))
        let permit = NotchModuleAccess()
        let check = NotchNetworkAccess.RedirectCheck(module: module, hosts: NowPlayingModule.networkHosts, artwork: origin) { _ in permit.isActive }
        var proposed = URLRequest(url: archive)
        proposed.setValue("discard", forHTTPHeaderField: "Cookie")
        proposed.setValue("discard", forHTTPHeaderField: "Referer")
        #expect(check.refusal(for: proposed) != nil)
        #expect(check.follow(proposed, from: nil) == nil)
        let redirect = try #require(check.follow(proposed, from: origin))
        #expect(redirect.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(redirect.value(forHTTPHeaderField: "Referer") == nil)
        #expect(redirect.value(forHTTPHeaderField: "Accept") == "image/jpeg")
        #expect(check.limit == 256 * 1024)
        permit.retire()
        #expect(check.follow(proposed, from: origin) == nil)
        for host in ["archive.org", "ia1.us.archive.org"] {
            let request = URLRequest(url: URL(string: "https://\(host)/")!)
            #expect(NotchNetworkAccess.check(request, module: "weather", hosts: [host], isAllowed: { _ in true }) != nil)
        }
    }
}
