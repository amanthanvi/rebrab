//
//  NotchNetworkAccess.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCore

/// The one way a notch module reaches the network (ADR 0016 §7). Each module's access has its
/// own switch in Privacy › Network access, stored outside the module's own defaults so a module
/// can't turn it on itself. The gate checks the switch again on every request and refuses any
/// host the module didn't declare. NetworkAccessInventoryTests keeps network clients out of the
/// module packages, so this gate stays the only path.
nonisolated enum NotchNetworkAccess {
    /// The modules whose network access is on, by ID. An app key, not a module's.
    static let allowedModulesKey = "NotchNetworkModules"

    /// Why the gate refused a request.
    enum Refusal: Error, Equatable {
        /// The module's switch is off.
        case accessOff
        /// The host isn't one the module declared.
        case undeclaredHost(String?)
    }

    /// Read on every use, so a switch flipped in the settings process applies at once.
    static func isAllowed(_ module: ModuleID, store: UserDefaults = Defaults.store) -> Bool {
        (store.array(forKey: allowedModulesKey) as? [String] ?? []).contains(module.rawValue)
    }

    /// Calls the handler on the main actor each time the modules' switches may have changed, whichever process changed them: block
    /// KVO on the defaults key delivers a change another process (Settings) made, which `UserDefaults.didChangeNotification`
    /// doesn't. Returns a closure that stops it. The defaults object is held until then: a released one is sent no change from
    /// another process.
    @MainActor
    static func observe(store: UserDefaults = Defaults.store, handler: @escaping @MainActor @Sendable () -> Void) -> () -> Void {
        let watch = SwitchObservation(store: store, handler: handler)
        // Called from the main actor, like the module's stop.
        return { MainActor.assumeIsolated { watch.stop() } }
    }

    /// Holds the defaults object and its key-value observation for as long as the watch runs.
    @MainActor
    private final class SwitchObservation {
        private var store: UserDefaults?
        private var observation: NSKeyValueObservation?

        init(store: UserDefaults, handler: @escaping @MainActor @Sendable () -> Void) {
            self.store = store
            observation = store.observe(\.notchNetworkModules, options: []) { _, _ in
                Task { @MainActor in handler() }
            }
        }

        func stop() {
            observation?.invalidate()
            observation = nil
            store = nil
        }
    }

    static func setAllowed(_ allowed: Bool, for module: ModuleID, store: UserDefaults = Defaults.store) {
        var modules = Set(store.array(forKey: allowedModulesKey) as? [String] ?? [])
        if allowed {
            modules.insert(module.rawValue)
        } else {
            modules.remove(module.rawValue)
        }
        store.set(modules.sorted(), forKey: allowedModulesKey)
    }

    /// Whether a request may go out: the switch is on and its host is declared, compared
    /// without case. Only https is allowed.
    static func check(_ request: URLRequest, module: ModuleID, hosts: [String], isAllowed: (ModuleID) -> Bool) -> Refusal? {
        guard isAllowed(module) else { return .accessOff }
        let host = request.url?.host()?.lowercased()
        guard let url = request.url, url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, request.httpMethod == "GET", request.httpBody == nil, request.httpBodyStream == nil,
              let host, !ArtworkRoute.isArchiveHost(host), hosts.contains(where: { $0.lowercased() == host })
        else {
            return .undeclaredHost(host)
        }
        return nil
    }

    /// The gate a running module with its switch on gets. `perform` is the transport, real in the
    /// app and a stand-in in tests.
    static func gate(
        for module: ModuleID,
        hosts: [String],
        store: UserDefaults = Defaults.store,
        transport: URLSession = NotchNetworkAccess.session,
        access: NotchModuleAccess = NotchModuleAccess(),
        artwork: ArtworkPermit? = nil,
        perform: (@Sendable (URLRequest) async throws -> (Data, URLResponse))? = nil
    ) -> NotchNetworkGate {
        nonisolated(unsafe) let store = store
        let check = RedirectCheck(module: module, hosts: hosts, artwork: artwork?.origin) { id in
            guard access.isActive, isAllowed(id, store: store) else { return false }
            guard id == ArtworkConsent.module else { return true }
            guard let artwork else { return false }
            return artwork.current() && ArtworkConsent.allows(artwork.player, in: store)
        }
        let perform = perform ?? { try await boundedResponse(for: $0, transport: transport, check: check) }
        return NotchNetworkGate { request in
            if let refusal = check.refusal(for: request) {
                throw refusal
            }
            let result = try await perform(request)
            if let refusal = check.refusal(for: request) { throw refusal }
            guard result.0.count <= check.limit else { throw URLError(.dataLengthExceedsMaximum) }
            return result
        }
    }

    /// The host grants a single origin for one track, only while the playing session and its player remain approved.
    struct ArtworkPermit: Sendable {
        let player: String
        let origin: URL
        let current: @Sendable () -> Bool
    }

    /// Match the Weather client's maximum even for a compressed or chunked response.
    static let responseLimit = 512 * 1024

    private static func boundedResponse(
        for request: URLRequest,
        transport: URLSession,
        check: RedirectCheck
    ) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await transport.bytes(for: request, delegate: check)
        defer { bytes.task.cancel() }
        if check.artwork != nil, let http = response as? HTTPURLResponse, http.statusCode != 200 {
            // Misses and rate limits need headers only. Never download an error page.
            return (Data(), response)
        }
        let limit = check.limit
        guard response.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            if data.count.isMultiple(of: 8192) {
                try Task.checkCancellation()
                if let refusal = check.refusal(for: request) { throw refusal }
            }
            data.append(byte)
        }
        return (data, response)
    }

    /// No cookies, cache or credentials kept between requests or shared with the rest of the app.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }()

    /// Weather is restricted to declared hosts. Artwork permits only the two predefined
    /// thumbnail redirects and rebuilds their headers. A refused redirect returns the 3xx.
    final class RedirectCheck: NSObject, URLSessionTaskDelegate, Sendable {
        let module: ModuleID
        let hosts: [String]
        let isAllowed: @Sendable (ModuleID) -> Bool
        let artwork: URL?

        var limit: Int {
            artwork?.host(percentEncoded: true)?.lowercased() == "coverartarchive.org" ? 256 * 1024 : responseLimit
        }

        init(module: ModuleID, hosts: [String], artwork: URL? = nil, isAllowed: @escaping @Sendable (ModuleID) -> Bool) {
            self.artwork = artwork
            self.module = module
            self.hosts = hosts
            self.isAllowed = isAllowed
        }

        func refusal(for request: URLRequest) -> Refusal? {
            if let refusal = check(request, module: module, hosts: hosts, isAllowed: isAllowed) { return refusal }
            if module == ArtworkConsent.module {
                guard let artwork, artwork == request.url, ArtworkRoute.acceptsOrigin(request) else { return .accessOff }
            }
            return nil
        }

        /// The redirect to follow, or nil to stop at the redirect response.
        func follow(_ request: URLRequest, from previous: URL? = nil) -> URLRequest? {
            if module == ArtworkConsent.module {
                guard artwork?.host(percentEncoded: true)?.lowercased() == "coverartarchive.org", isAllowed(module), let url = request.url,
                      ArtworkRoute.allowsRedirect(from: previous, to: request) else { return nil }
                return ArtworkRoute.request(for: url)
            }
            return refusal(for: request) == nil ? request : nil
        }

        // The completion-handler form: Swift 6.4.2 crashes emitting the async form's thunk.
        func urlSession(
            _: URLSession,
            task _: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(follow(request, from: response.url))
        }
    }
}

extension UserDefaults {
    /// The modules' network switches as a key path, so they can be observed with the block based API. The Objective-C name is the
    /// key itself (`NotchNetworkAccess.allowedModulesKey`), which a test pins.
    @objc(NotchNetworkModules) dynamic var notchNetworkModules: [String]? {
        array(forKey: "NotchNetworkModules") as? [String]
    }
}
