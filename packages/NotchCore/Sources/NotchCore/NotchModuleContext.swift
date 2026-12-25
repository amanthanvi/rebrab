//
//  NotchModuleContext.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A permission a notch module may ask for. Each is asked only when a module that needs
/// it is switched on (ADR 0016 §3).
public enum NotchPermission: Hashable, Sendable {
    /// Held by Rebrab already; used for paste and the menu frame.
    case accessibility
    /// For the menu bar under the notch (NS-SURF-019).
    case screenRecording
    /// Apple Events to one app, such as Music or Spotify, asked at the first command.
    case automation(bundleIdentifier: String)
    /// Only for "use my location" in Weather.
    case location
    case calendars
    /// Only when AirPods are switched on.
    case bluetooth
    /// For the media key tap.
    case inputMonitoring
    /// Paste from Other Apps, which only System Settings can allow.
    case pasteboard
}

/// Where a permission stands. Reading it never prompts.
public enum NotchPermissionStatus: Sendable, Equatable {
    case notAsked
    case granted
    case denied
    /// macOS has no way to report it without asking, as for Automation per app.
    case unknown
}

/// The network, through Rebrab's switch for the module. Nil while network access is off.
public struct NotchNetworkGate: Sendable {
    public var data: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public init(data: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) {
        self.data = data
    }
}

/// A module's defaults, namespaced as `Notch.<module>.<key>` so modules can't read or
/// clobber each other's settings or the app's.
@MainActor
public struct NotchDefaults {
    private let store: UserDefaults
    public let prefix: String

    public init(store: UserDefaults, module: ModuleID) {
        self.store = store
        self.prefix = "Notch.\(module.rawValue)."
    }

    public func key(_ name: String) -> String {
        prefix + name
    }

    public func object(forKey name: String) -> Any? {
        store.object(forKey: key(name))
    }

    public func bool(forKey name: String, default value: Bool = false) -> Bool {
        store.object(forKey: key(name)) as? Bool ?? value
    }

    public func double(forKey name: String, default value: Double = 0) -> Double {
        store.object(forKey: key(name)) as? Double ?? value
    }

    public func string(forKey name: String) -> String? {
        store.string(forKey: key(name))
    }

    public func data(forKey name: String) -> Data? {
        store.data(forKey: key(name))
    }

    public func set(_ value: Any?, forKey name: String) {
        store.set(value, forKey: key(name))
    }

    public func removeObject(forKey name: String) {
        store.removeObject(forKey: key(name))
    }
}

/// Everything a module gets from the app (ADR 0016 §7).
@MainActor
public struct NotchModuleContext {
    public let module: ModuleID
    public let defaults: NotchDefaults
    private let upsert: (Activity) -> Void
    private let endActivity: (ActivityID) -> Void
    private let status: (NotchPermission) -> NotchPermissionStatus
    private let request: (NotchPermission) async -> Bool
    private let networkGate: () -> NotchNetworkGate?
    private let networkChanges: (@escaping @MainActor () -> Void) -> () -> Void
    private let networkRoute: (@escaping @MainActor (Bool) -> Void) -> () -> Void
    private let clock: () -> Date
    private let logger: (NotchLogLevel, String) -> Void
    private let pageToggle: () -> Void
    private let makeCallMarker: (String) -> NotchCallMarker

    public init(
        module: ModuleID,
        defaults: NotchDefaults,
        publish: @escaping (Activity) -> Void,
        end: @escaping (ActivityID) -> Void,
        permissionStatus: @escaping (NotchPermission) -> NotchPermissionStatus,
        requestPermission: @escaping (NotchPermission) async -> Bool,
        network: @escaping () -> NotchNetworkGate?,
        networkChanges: @escaping (@escaping @MainActor () -> Void) -> () -> Void = { _ in { /* Nothing to stop. */ } },
        networkRoute: @escaping (@escaping @MainActor (Bool) -> Void) -> () -> Void = { _ in { /* Nothing to stop. */ } },
        now: @escaping () -> Date = Date.init,
        log: @escaping (NotchLogLevel, String) -> Void,
        toggleOwnPage: @escaping () -> Void = { /* No tray to open. */ },
        callMarker: @escaping (String) -> NotchCallMarker = { _ in .none }
    ) {
        self.module = module
        self.defaults = defaults
        self.upsert = publish
        self.endActivity = end
        self.status = permissionStatus
        self.request = requestPermission
        self.networkGate = network
        self.networkChanges = networkChanges
        self.networkRoute = networkRoute
        self.clock = now
        self.logger = log
        self.pageToggle = toggleOwnPage
        self.makeCallMarker = callMarker
    }

    /// Opens the tray on this module's own page, or closes the tray if it is open, as the tray
    /// shortcut does, for a module's own shortcut (such as the Shelf's "Open Files"). It goes
    /// through the tray shortcut's own path, so it opens only where that would, and closes after
    /// the same hold. It does nothing while this module isn't running or offers no page.
    public func toggleOwnPage() {
        pageToggle()
    }

    /// Adds or replaces one of this module's activities. Another module's ID is refused.
    public func publish(_ activity: Activity) {
        guard activity.id.module == module else {
            log(.error, "refused an activity for \(activity.id.module)")
            return
        }
        upsert(activity)
    }

    /// Ends one of this module's activities, by its key.
    public func end(key: String) {
        endActivity(ActivityID(module: module, key: key))
    }

    /// An ID for one of this module's activities.
    public func activityID(_ key: String) -> ActivityID {
        ActivityID(module: module, key: key)
    }

    public func permissionStatus(_ permission: NotchPermission) -> NotchPermissionStatus {
        status(permission)
    }

    /// Asks for a permission through Rebrab's permission code. Call it only from a user
    /// action or when the feature that needs it is switched on.
    public func requestPermission(_ permission: NotchPermission) async -> Bool {
        await request(permission)
    }

    /// The network, or nil while Rebrab's network access for this module is off.
    public var network: NotchNetworkGate? {
        networkGate()
    }

    /// Calls the handler each time Rebrab's network switch for this module may have changed, including a change made in another
    /// process (Settings), and returns a closure that stops it. The handler reads `network` to see which way it went.
    public func observeNetwork(_ handler: @escaping @MainActor () -> Void) -> () -> Void {
        networkChanges(handler)
    }

    /// Calls the handler with whether this Mac has a network each time that changes, and returns a closure that stops it. A
    /// network found at the start isn't told; having none is. macOS reports the Mac's own route; nothing is sent.
    public func observeNetworkRoute(_ handler: @escaping @MainActor (Bool) -> Void) -> () -> Void {
        networkRoute(handler)
    }

    public var now: Date {
        clock()
    }

    public func log(_ level: NotchLogLevel, _ message: String) {
        logger(level, message)
    }

    /// A safe-mode marker for one risky call of this module's, named `name` (letters and digits),
    /// such as its first private write. A crash inside the call strikes this module at the next
    /// launch, even after its startup marker has cleared. See `NotchCallMarker`.
    public func callMarker(_ name: String) -> NotchCallMarker {
        makeCallMarker(name)
    }
}

public enum NotchLogLevel: Sendable {
    case debug
    /// Kept only while it is being watched; `log show` doesn't find it later.
    case info
    /// Persisted, so `log show` finds it afterwards. For lifecycle events worth checking
    /// after the fact, such as a helper process starting or stopping.
    case notice
    case warning
    case error
}
