//
//  NotchModule.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

@_exported import NotchCore
import SwiftUI

/// One notch module, such as Now Playing or Weather (ADR 0016 §7).
///
/// Nothing runs before `start(context:)`: creating a module must not read the system,
/// ask for a permission or open a connection. Modules never import one another, the
/// app or MenuBarModel; everything they need comes through the context.
///
/// What the app shows before a module is on (its ID, network hosts, acknowledgement and
/// whether it takes drops) is static, so reading it never makes a module.
@MainActor
public protocol NotchModule: AnyObject {
    /// The module's stable ID. Settings, safe mode and network access are keyed by it.
    static var moduleID: ModuleID { get }
    /// The hosts the module calls. A module with any gets a switch in Privacy › Network
    /// access, off until the user turns it on; without one, its context has no network.
    static var networkHosts: [String] { get }
    /// A line in About › Acknowledgements for code or data the module uses. Listed
    /// whether the module is on or off, since the code ships either way.
    static var acknowledgement: NotchAcknowledgement? { get }
    /// Whether the module takes files or URLs dropped on the notch.
    static var acceptsDrops: Bool { get }
    /// The keys of the module's own defaults that are presentation, which a profile's notch
    /// part may carry: never content, places, identifiers or anything a permission guards.
    static var profileKeys: [String] { get }

    /// The instance's ID, which is `moduleID` unless a module has a reason to differ.
    var id: ModuleID { get }
    /// The permissions the module may ask for once on. Shown in Settings and Privacy.
    var permissions: [NotchPermission] { get }
    /// A fixed upper bound on what the module may ever ask for, for a module whose `permissions`
    /// changes while it runs. The suite allows a request only inside this bound and the live
    /// declaration both. Nil, the default, means the declaration at start is the bound.
    static var mayRequest: [NotchPermission]? { get }

    /// Starts the module. A throw turns it off and tells the user.
    func start(context: NotchModuleContext) throws
    /// Stops everything `start` began. Called on switch-off, safe mode and quit.
    func stop()

    /// The view for one of the module's activities in an ear or the pill.
    func compactView(for activity: ActivityID, lane: ActivityLane) -> AnyView?
    /// The view for one of the module's banners.
    func bannerView(for activity: ActivityID) -> AnyView?
    /// The preview of one of its live activities, shown below the notch while the pointer
    /// rests on it (NS-SURF-018). Nil shows the compact view, larger.
    func previewView(for activity: ActivityID) -> AnyView?
    /// The module's page in the expanded tray, if it has one.
    var trayPage: NotchTrayPage? { get }
    /// The widgets the module offers for the sides of the tray's Widgets page, while it runs.
    var trayWidgets: [NotchTrayWidget] { get }
    /// The module's settings, shown under its switch in the Notch pane.
    func settingsView() -> AnyView?

    // MARK: Extension points

    /// Actions the user can bind to a shortcut.
    var hotkeyActions: [NotchHotkeyAction] { get }
    /// Commands in Rebrab's menu.
    var menuCommands: [NotchMenuCommand] { get }
    /// Quick Search scopes, searched only when the user picks them.
    var searchProviders: [any NotchSearchProvider] { get }
}

public extension NotchModule {
    static var networkHosts: [String] { [] }
    static var acknowledgement: NotchAcknowledgement? { nil }
    static var acceptsDrops: Bool { false }
    static var profileKeys: [String] { [] }
    var id: ModuleID { Self.moduleID }
    var permissions: [NotchPermission] { [] }
    static var mayRequest: [NotchPermission]? { nil }
    func compactView(for _: ActivityID, lane _: ActivityLane) -> AnyView? { nil }
    func bannerView(for _: ActivityID) -> AnyView? { nil }
    func previewView(for _: ActivityID) -> AnyView? { nil }
    var trayPage: NotchTrayPage? { nil }
    var trayWidgets: [NotchTrayWidget] { [] }
    func settingsView() -> AnyView? { nil }
    var hotkeyActions: [NotchHotkeyAction] { [] }
    var menuCommands: [NotchMenuCommand] { [] }
    var searchProviders: [any NotchSearchProvider] { [] }
}

/// A page of the expanded tray. Pages are in the user's order, not arbitrated.
public struct NotchTrayPage: Identifiable {
    public var id: ModuleID
    public var title: String
    public var systemImage: String
    public var content: () -> AnyView
    /// Whether an Island on this surface and display offers the page. Every page is offered
    /// everywhere unless it says otherwise.
    public var isAvailable: (NotchSurfaceKind, CGDirectDisplayID?) -> Bool

    public init(
        id: ModuleID,
        title: String,
        systemImage: String,
        isAvailable: @escaping (NotchSurfaceKind, CGDirectDisplayID?) -> Bool = { _, _ in true },
        content: @escaping () -> AnyView
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.isAvailable = isAvailable
        self.content = content
    }

    /// The pages an Island on this surface and display offers, in their order.
    public static func available(
        _ pages: [NotchTrayPage],
        surface: NotchSurfaceKind,
        displayID: CGDirectDisplayID?
    ) -> [NotchTrayPage] {
        pages.filter { $0.isAvailable(surface, displayID) }
    }
}

/// A Quick Search scope a module offers. Searched only when the user picks the scope;
/// its results never mix into the menu bar item results.
@MainActor
public protocol NotchSearchProvider: AnyObject {
    var scopeID: String { get }
    var scopeTitle: String { get }
    func results(for query: String) async -> [NotchSearchResult]
    func activate(_ result: NotchSearchResult)
    /// The scope closed; drop anything decrypted or cached for it.
    func scopeDidClose()
}

public extension NotchSearchProvider {
    func scopeDidClose() {
        // Most scopes keep nothing.
    }
}
