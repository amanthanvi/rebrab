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
        guard request.url?.scheme?.lowercased() == "https", let host, hosts.map({ $0.lowercased() }).contains(host) else {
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
        perform: (@Sendable (URLRequest) async throws -> (Data, URLResponse))? = nil
    ) -> NotchNetworkGate {
        nonisolated(unsafe) let store = store
        let check = RedirectCheck(module: module, hosts: hosts, isAllowed: { isAllowed($0, store: store) })
        let perform = perform ?? { try await transport.data(for: $0, delegate: check) }
        return NotchNetworkGate { request in
            if let refusal = check.refusal(for: request) {
                throw refusal
            }
            return try await perform(request)
        }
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

    /// Checks every redirect as it checks the first request, so a declared host can't hand a
    /// module's request on to one it didn't declare. A refused redirect isn't followed: the
    /// module gets the redirect response itself.
    final class RedirectCheck: NSObject, URLSessionTaskDelegate, Sendable {
        let module: ModuleID
        let hosts: [String]
        let isAllowed: @Sendable (ModuleID) -> Bool

        init(module: ModuleID, hosts: [String], isAllowed: @escaping @Sendable (ModuleID) -> Bool) {
            self.module = module
            self.hosts = hosts
            self.isAllowed = isAllowed
        }

        func refusal(for request: URLRequest) -> Refusal? {
            check(request, module: module, hosts: hosts, isAllowed: isAllowed)
        }

        /// The redirect to follow, or nil to stop at the redirect response.
        func follow(_ request: URLRequest) -> URLRequest? {
            refusal(for: request) == nil ? request : nil
        }

        // The completion-handler form: Swift 6.4.2 crashes emitting the async form's thunk.
        func urlSession(
            _: URLSession,
            task _: URLSessionTask,
            willPerformHTTPRedirection _: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(follow(request))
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
