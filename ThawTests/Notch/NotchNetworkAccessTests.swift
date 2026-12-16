//
//  NotchNetworkAccessTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
import NotchNowPlaying
import NotchWeather
import Testing
@testable import Thaw

@MainActor
struct NotchNetworkAccessTests {
    private static func scratch() -> (UserDefaults, String) {
        let name = "NotchNetworkAccessTests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    @Test("A module's network switch is off until turned on, and lives outside the module's own defaults")
    func switchIsAppOwned() {
        let (store, name) = Self.scratch()
        defer { store.removePersistentDomain(forName: name) }
        #expect(!NotchNetworkAccess.isAllowed("weather", store: store))
        // A module writing under its own namespace can't turn its network on.
        NotchDefaults(store: store, module: "weather").set(["weather"], forKey: "NotchNetworkModules")
        #expect(!NotchNetworkAccess.isAllowed("weather", store: store))
        NotchNetworkAccess.setAllowed(true, for: "weather", store: store)
        #expect(NotchNetworkAccess.isAllowed("weather", store: store))
        #expect(!NotchNetworkAccess.isAllowed("agents", store: store))
        NotchNetworkAccess.setAllowed(false, for: "weather", store: store)
        #expect(!NotchNetworkAccess.isAllowed("weather", store: store))
    }

    @Test("The key path the watcher observes is the defaults key the switch is stored under")
    func observedKeyIsTheStoredKey() {
        #expect(NotchNetworkAccess.allowedModulesKey == "NotchNetworkModules")
        let (store, name) = Self.scratch()
        defer { store.removePersistentDomain(forName: name) }
        NotchNetworkAccess.setAllowed(true, for: "weather", store: store)
        #expect(store.notchNetworkModules == ["weather"])
    }

    @Test("A switch written through another UserDefaults instance of the suite, as the settings process writes it, is seen by the watcher")
    func watcherSeesAnotherInstance() async throws {
        let (store, name) = Self.scratch()
        defer { store.removePersistentDomain(forName: name) }
        let other = try #require(UserDefaults(suiteName: name))
        var calls = 0
        let stop = NotchNetworkAccess.observe(store: store) { calls += 1 }
        NotchNetworkAccess.setAllowed(true, for: "weather", store: other)
        for _ in 0 ..< 600 where calls == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(calls > 0, "the change made through the other instance reached the watcher")
        #expect(NotchNetworkAccess.isAllowed("weather", store: store))
        // Stopped, it isn't called again.
        stop()
        let seen = calls
        NotchNetworkAccess.setAllowed(false, for: "weather", store: other)
        try await Task.sleep(for: .milliseconds(200))
        #expect(calls == seen)
    }

    @Test("The gate checks the switch on every request, not only when it was handed out")
    func switchCheckedPerRequest() async throws {
        let (store, name) = Self.scratch()
        defer { store.removePersistentDomain(forName: name) }
        NotchNetworkAccess.setAllowed(true, for: "weather", store: store)
        let gate = NotchNetworkAccess.gate(for: "weather", hosts: ["api.open-meteo.com"], store: store) { request in
            (Data(), URLResponse(url: request.url!, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
        }
        let request = URLRequest(url: URL(string: "https://api.open-meteo.com/v1/forecast")!)
        _ = try await gate.data(request)
        NotchNetworkAccess.setAllowed(false, for: "weather", store: store)
        await #expect(throws: NotchNetworkAccess.Refusal.accessOff) { try await gate.data(request) }
    }

    @Test("The gate refuses hosts the module didn't declare, and plain http")
    func undeclaredHostsRefused() async throws {
        let (store, name) = Self.scratch()
        defer { store.removePersistentDomain(forName: name) }
        NotchNetworkAccess.setAllowed(true, for: "weather", store: store)
        let gate = NotchNetworkAccess.gate(for: "weather", hosts: ["api.open-meteo.com"], store: store) { request in
            (Data(), URLResponse(url: request.url!, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
        }
        await #expect(throws: NotchNetworkAccess.Refusal.undeclaredHost("example.com")) {
            try await gate.data(URLRequest(url: URL(string: "https://example.com/")!))
        }
        await #expect(throws: NotchNetworkAccess.Refusal.undeclaredHost("api.open-meteo.com")) {
            try await gate.data(URLRequest(url: URL(string: "http://api.open-meteo.com/")!))
        }
        _ = try await gate.data(URLRequest(url: URL(string: "https://API.open-meteo.com/v1")!))
    }

    @Test("A redirect is checked like the first request: an undeclared host, http or a switch turned off isn't followed")
    func redirectsRechecked() throws {
        let (store, name) = Self.scratch()
        defer { store.removePersistentDomain(forName: name) }
        NotchNetworkAccess.setAllowed(true, for: "weather", store: store)
        nonisolated(unsafe) let scratch = store
        let check = NotchNetworkAccess.RedirectCheck(module: "weather", hosts: ["api.open-meteo.com"]) {
            NotchNetworkAccess.isAllowed($0, store: scratch)
        }
        let origin = try #require(URL(string: "https://api.open-meteo.com/v1"))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: origin)
        let response = try #require(HTTPURLResponse(url: origin, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: nil))
        // The session's own call, as a redirect from the declared host would make it.
        func follow(_ target: String) throws -> URLRequest? {
            let next = try URLRequest(url: #require(URL(string: target)))
            nonisolated(unsafe) var followed: URLRequest?
            check.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: next) { followed = $0 }
            return followed
        }
        #expect(try follow("https://evil.example/collect") == nil)
        #expect(try follow("http://api.open-meteo.com/v2") == nil)
        #expect(try follow("https://api.open-meteo.com/v2")?.url?.path() == "/v2")
        NotchNetworkAccess.setAllowed(false, for: "weather", store: store)
        #expect(try follow("https://api.open-meteo.com/v2") == nil)
    }

    @Test("Stopping during a request also retires a gate held across a restart")
    func stoppedInFlight() async throws {
        let (store, name) = Self.scratch()
        defer { store.removePersistentDomain(forName: name) }
        NotchNetworkAccess.setAllowed(true, for: "weather", store: store)
        let access = NotchModuleAccess()
        let gate = NotchNetworkAccess.gate(for: "weather", hosts: ["api.open-meteo.com"], store: store, access: access) { request in
            access.retire()
            return (Data(), URLResponse(url: request.url!, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
        }
        let request = try URLRequest(url: #require(URL(string: "https://api.open-meteo.com/v1/forecast")))
        await #expect(throws: NotchNetworkAccess.Refusal.accessOff) { try await gate.data(request) }
        await #expect(throws: NotchNetworkAccess.Refusal.accessOff) { try await gate.data(request) }
    }

    @Test("Only ordinary HTTPS queries are admitted and large answers are rejected")
    func constrainedRequests() async throws {
        let (store, name) = Self.scratch()
        defer { store.removePersistentDomain(forName: name) }
        NotchNetworkAccess.setAllowed(true, for: "weather", store: store)
        let gate = NotchNetworkAccess.gate(for: "weather", hosts: ["api.open-meteo.com"], store: store) { request in
            (Data(count: NotchNetworkAccess.responseLimit + 1), URLResponse(url: request.url!, mimeType: nil, expectedContentLength: -1, textEncodingName: nil))
        }
        var endpoint = try #require(URLComponents(string: "https://api.open-meteo.com/v1/forecast"))
        let request = try URLRequest(url: #require(endpoint.url))
        await #expect(throws: URLError(.dataLengthExceedsMaximum)) { try await gate.data(request) }
        endpoint.port = 4433
        let alternatePort = try URLRequest(url: #require(endpoint.url))
        await #expect(throws: NotchNetworkAccess.Refusal.undeclaredHost("api.open-meteo.com")) { try await gate.data(alternatePort) }
    }

    @Test("The real transport is an ephemeral session")
    func ephemeralTransport() {
        let configuration = NotchNetworkAccess.session.configuration
        #expect(configuration.urlCache == nil, "no cache in memory either")
        #expect(configuration.httpCookieStorage == nil, "no cookie jar at all")
        #expect(configuration.httpShouldSetCookies == false)
        #expect(configuration.httpCookieAcceptPolicy == .never)
        #expect(configuration.urlCredentialStorage == nil, "no credentials kept")
    }

    @Test("The gate sends through the session it is given (by default the shared ephemeral one, pinned above)")
    func gateUsesItsTransport() async throws {
        final class Stub: URLProtocol {
            nonisolated(unsafe) static var seen: [URL] = []
            override class func canInit(with _: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                Self.seen.append(request.url ?? URL(fileURLWithPath: "/"))
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data("ok".utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() { /* Nothing to cancel. */ }
        }
        let (store, name) = Self.scratch()
        defer { store.removePersistentDomain(forName: name) }
        NotchNetworkAccess.setAllowed(true, for: "weather", store: store)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        let stubbed = URLSession(configuration: configuration)
        let gate = NotchNetworkAccess.gate(for: "weather", hosts: ["api.open-meteo.com"], store: store, transport: stubbed)
        let request = try URLRequest(url: #require(URL(string: "https://api.open-meteo.com/v1/forecast")))
        let (body, _) = try await gate.data(request)
        #expect(String(decoding: body, as: UTF8.self) == "ok", "the request went through the session the gate was given")
        #expect(Stub.seen.count == 1)
    }

    @Test("Privacy lists only Weather and optional missing artwork, with no archive storage origin")
    func serverInventory() {
        let withHosts = NotchModuleRegistry.all.filter { !$0.type.networkHosts.isEmpty }
        #expect(withHosts.map(\.id) == [NowPlayingModule.moduleID, WeatherModule.moduleID])
        #expect(withHosts.first?.type.networkHosts == ["musicbrainz.org", "coverartarchive.org"])
        #expect(withHosts.last?.type.networkHosts == ["api.open-meteo.com", "geocoding-api.open-meteo.com"])
        #expect(!WeatherModule.worksWithoutNetwork)
        #expect(NowPlayingModule.worksWithoutNetwork)
        #expect(!withHosts.flatMap { $0.type.networkHosts }.contains(where: ArtworkRoute.isArchiveHost))
    }
}
