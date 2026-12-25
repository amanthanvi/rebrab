//
//  ContextRecorder.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI

/// A module context over a scratch defaults suite that records what a module does with it.
///
/// The permission status, the answer to a permission request and the network gate are
/// read each time the module asks, so a test can change them after `start(context:)`.
/// Call `tearDown()` when the test ends to remove the scratch suite.
@MainActor
public final class ContextRecorder {
    /// One line the module logged.
    public struct LogLine: Equatable, Sendable {
        public var level: NotchLogLevel
        public var message: String

        public init(level: NotchLogLevel, message: String) {
            self.level = level
            self.message = message
        }
    }

    /// The scratch suite could not be made.
    public struct SuiteUnavailable: Error {}

    public let module: ModuleID
    /// The scratch suite behind the context's defaults.
    public let store: UserDefaults

    /// What the module reads for a permission. Every permission is not asked by default.
    public var permissionStatus: (NotchPermission) -> NotchPermissionStatus
    /// What a permission request returns.
    public var requestResult: Bool
    /// The network the module gets, nil while access is off.
    public var networkGate: NotchNetworkGate?
    /// What the context reports as now.
    public var now: Date

    public private(set) var published: [Activity] = []
    public private(set) var ended: [ActivityID] = []
    public private(set) var permissionRequests: [NotchPermission] = []
    public private(set) var networkReads = 0
    /// How many times the module asked to open or close the tray on its own page.
    public private(set) var ownPageToggles = 0
    private var networkHandlers: [UUID: @MainActor () -> Void] = [:]
    private var routeHandlers: [UUID: @MainActor (Bool) -> Void] = [:]
    public private(set) var logs: [LogLine] = []
    /// Every call marker the module set and cleared.
    public let markers = NotchMarkerLog()

    private let suiteName: String

    public init(
        module: ModuleID,
        permissionStatus: @escaping (NotchPermission) -> NotchPermissionStatus = { _ in .notAsked },
        requestResult: Bool = false,
        networkGate: NotchNetworkGate? = nil,
        now: Date = Date(timeIntervalSinceReferenceDate: 800_000_000)
    ) throws {
        let suiteName = "NotchModuleTestSupport.\(UUID().uuidString)"
        guard let store = UserDefaults(suiteName: suiteName) else { throw SuiteUnavailable() }
        self.suiteName = suiteName
        self.module = module
        self.store = store
        self.permissionStatus = permissionStatus
        self.requestResult = requestResult
        self.networkGate = networkGate
        self.now = now
    }

    /// A context that records into this recorder. Every context made here shares it.
    public var context: NotchModuleContext {
        NotchModuleContext(
            module: module,
            defaults: NotchDefaults(store: store, module: module),
            publish: { self.published.append($0) },
            end: { self.ended.append($0) },
            permissionStatus: { self.permissionStatus($0) },
            requestPermission: { permission in
                self.permissionRequests.append(permission)
                return self.requestResult
            },
            network: {
                self.networkReads += 1
                return self.networkGate
            },
            networkChanges: { handler in
                let id = UUID()
                self.networkHandlers[id] = handler
                return { self.networkHandlers[id] = nil }
            },
            networkRoute: { handler in
                let id = UUID()
                self.routeHandlers[id] = handler
                return { self.routeHandlers[id] = nil }
            },
            now: { self.now },
            log: { self.logs.append(LogLine(level: $0, message: $1)) },
            toggleOwnPage: { self.ownPageToggles += 1 },
            callMarker: { [markers] name in
                NotchCallMarker(begin: { markers.record(.began(name)) }, end: { markers.record(.ended(name)) })
            }
        )
    }

    /// Sets the network the module gets, and tells whoever watches the switch, as a change made in Settings would.
    public func setNetwork(_ gate: NotchNetworkGate?) {
        networkGate = gate
        for handler in networkHandlers.values { handler() }
    }

    /// How many watchers of the network switch are live.
    public var networkWatchers: Int { networkHandlers.count }

    /// Tells whoever listens that this Mac lost its network, or has one again.
    public func networkRouteChanged(hasNetwork: Bool) {
        for handler in routeHandlers.values { handler(hasNetwork) }
    }

    /// How many listeners for the Mac's network route are live.
    public var routeWatchers: Int { routeHandlers.count }

    /// Removes the scratch defaults suite.
    public func tearDown() {
        store.removePersistentDomain(forName: suiteName)
    }
}

/// The call markers a module set and cleared, in order, from any thread.
public final class NotchMarkerLog: @unchecked Sendable {
    public enum Event: Equatable, Sendable {
        case began(String)
        case ended(String)
    }

    private let lock = NSLock()
    private var stored: [Event] = []

    public var events: [Event] {
        lock.withLock { stored }
    }

    /// The markers set and not yet cleared.
    public var open: [String] {
        lock.withLock {
            var open: [String] = []
            for event in stored {
                switch event {
                case let .began(name): open.append(name)
                case let .ended(name): if let index = open.lastIndex(of: name) { open.remove(at: index) }
                }
            }
            return open
        }
    }

    func record(_ event: Event) {
        lock.withLock { stored.append(event) }
    }
}
