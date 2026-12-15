//
//  ActiveSpaceReport.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The desktops on each display and the one each shows, as Rebrab tells a module that asked. Rebrab reads Spaces
/// through private window server calls, so the module never makes them: it gets this report instead.
///
/// A module asks with the `rebrab://watch-spaces` request, which Rebrab checks like its other requests, and says it is
/// done with `rebrab://unwatch-spaces`. Rebrab answers by posting the report on `DistributedNotificationCenter`, at
/// once and then each time the active Space changes or a Space is made or removed, until the module lets go or quits.
/// Nothing polls. Only the report is a broadcast, so any process can read it, and it holds no more than desktop numbers.
///
/// A Space's ID changes at every login and is not in the report. A desktop's number on its display, as Mission
/// Control counts it, survives a restart as long as the desktops keep their order.
public struct ActiveSpaceReport: Codable, Equatable, Sendable {
    /// The shape this build writes and reads. A change that older modules could misread raises it, and a
    /// reader treats a report with another version as missing instead of guessing at it.
    public static let currentVersion = 1

    public struct Display: Codable, Equatable, Sendable {
        /// The display's UUID, which survives restarts.
        public var id: String
        public var name: String
        /// The numbers of its desktops, counting desktops only, in Mission Control's order.
        public var desktops: [Int]
        /// The number of the desktop it shows now, or nil while it shows a full screen Space or another kind.
        public var currentDesktop: Int?

        public init(id: String, name: String, desktops: [Int], currentDesktop: Int?) {
            self.id = id
            self.name = name
            self.desktops = desktops
            self.currentDesktop = currentDesktop
        }
    }

    public var version: Int
    public var displays: [Display]

    public init(version: Int = ActiveSpaceReport.currentVersion, displays: [Display]) {
        self.version = version
        self.displays = displays
    }

    /// Posted by Rebrab with the report. Like the profile notifications it starts with the bundle ID of the Rebrab
    /// that posts it, so a debug build and a release build don't hear each other.
    public static func reportNotificationName(hostBundleIdentifier: String) -> Notification.Name {
        Notification.Name("\(hostBundleIdentifier).module.spaces.report")
    }

    private enum Key {
        static let version = "version"
        static let report = "report"
    }

    /// The notification's user info: strings only, so it survives the trip between processes.
    public var userInfo: [String: String] {
        let json = (try? JSONEncoder().encode(self)).flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
        return [Key.version: String(version), Key.report: json]
    }

    /// The report in a notification's user info, or nil when there is none, it is malformed, or its version
    /// isn't the one this build reads.
    public init?(userInfo: [AnyHashable: Any]?) {
        guard let userInfo,
              let version = (userInfo[Key.version] as? String).flatMap(Int.init), version == Self.currentVersion,
              let json = userInfo[Key.report] as? String,
              let report = try? JSONDecoder().decode(Self.self, from: Data(json.utf8)),
              report.version == version
        else {
            return nil
        }
        self = report
    }
}
