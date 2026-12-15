//
//  ActiveSpaceReportTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleKit

@Suite("The Space report Rebrab sends to modules")
struct ActiveSpaceReportTests {
    private let report = ActiveSpaceReport(displays: [
        .init(id: "DISPLAY-A", name: "Built-in Display", desktops: [1, 2, 3], currentDesktop: 2),
        .init(id: "DISPLAY-B", name: "Studio Display", desktops: [1], currentDesktop: nil),
    ])

    @Test("A report survives the trip as strings, with each display's desktops and the one it shows")
    func roundTrips() throws {
        let info = report.userInfo
        #expect(info["version"] == "1")
        let decoded = try #require(ActiveSpaceReport(userInfo: info))
        #expect(decoded == report)
        #expect(decoded.displays.map(\.currentDesktop) == [2, nil])
    }

    @Test("The report holds numbers and names only: no Space ID, label, kind or owner")
    func carriesNothingMore() throws {
        let json = try #require(report.userInfo["report"])
        let object = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let display = try #require((object["displays"] as? [[String: Any]])?.first)
        #expect(Set(display.keys) == ["id", "name", "desktops", "currentDesktop"])
    }

    @Test("Nothing, a missing part or garbage is no report")
    func rejectsMalformedInfo() {
        #expect(ActiveSpaceReport(userInfo: nil) == nil)
        #expect(ActiveSpaceReport(userInfo: [:]) == nil)
        #expect(ActiveSpaceReport(userInfo: ["version": "1"]) == nil)
        #expect(ActiveSpaceReport(userInfo: ["version": "1", "report": "{not json"]) == nil)
        #expect(ActiveSpaceReport(userInfo: ["version": "one", "report": report.userInfo["report"] ?? ""]) == nil)
    }

    @Test("A report from another version is not read, even when it would decode")
    func rejectsOtherVersions() {
        var newer = report
        newer.version = ActiveSpaceReport.currentVersion + 1
        #expect(ActiveSpaceReport(userInfo: newer.userInfo) == nil)
        // The version in the user info and the one inside the report have to agree.
        var mixed = report.userInfo
        mixed["version"] = String(ActiveSpaceReport.currentVersion + 1)
        #expect(ActiveSpaceReport(userInfo: mixed) == nil)
        var forged = report.userInfo
        forged["report"] = newer.userInfo["report"]
        #expect(ActiveSpaceReport(userInfo: forged) == nil)
    }

    @Test("The notification is scoped to its host")
    func notificationName() {
        let name = ActiveSpaceReport.reportNotificationName(hostBundleIdentifier: "com.amanthanvi.rebrab.dev")
        #expect(name.rawValue == "com.amanthanvi.rebrab.dev.module.spaces.report")
        #expect(name != ActiveSpaceReport.reportNotificationName(hostBundleIdentifier: "com.amanthanvi.rebrab"))
    }
}
