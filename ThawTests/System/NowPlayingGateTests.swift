//
//  NowPlayingGateTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawModuleKit

/// The gate for the two Now Playing routes, the first check in `SettingsURIHandler.admit`: only the Widgets module, by its
/// exact bundle ID and a built-in trusted signature, runs them, and no one is asked.
@MainActor
@Suite("The gate for the Now Playing routes")
struct NowPlayingGateTests {
    private static let own = "com.example.rebrab.test"
    private static let widgets = "com.example.rebrab.test.module.widgets"
    private static let watch = SettingsURIRequest(route: .watchNowPlaying(fields: ["title"]))
    private static let unwatch = SettingsURIRequest(route: .unwatchNowPlaying)

    private final class Prompts {
        var asked = 0
        func ask(_: SettingsURISender) -> Bool { asked += 1; return true }
    }

    private func sender(_ bundle: String, team: String? = "TEAM") -> SettingsURISender {
        SettingsURIApprovalGateTests.sender(bundle, team: team)
    }

    private func admit(
        _ request: SettingsURIRequest, _ who: SettingsURISender, trusted: Bool = true, prompts: Prompts, own: String? = own
    ) -> SettingsURIHandler.Admission {
        SettingsURIHandler.admit(request, identity: who, builtInTrust: { _ in trusted }, ownBundleID: own, prompt: prompts.ask)
    }

    @Test("Both routes need authorization", .scratchDefaults)
    func bothRoutesNeedAuthorization() {
        #expect(Self.watch.requiresAuthorization && Self.unwatch.requiresAuthorization)
        #expect(Self.watch.isNowPlayingRoute && Self.unwatch.isNowPlayingRoute)
        #expect(!SettingsURIRequest(route: .watchSpaces).isNowPlayingRoute)
    }

    @Test("The Widgets module is admitted by both routes, without a prompt and whatever the Settings URI switch says", .scratchDefaults)
    func widgetsModuleIsAdmittedWithoutAPrompt() {
        let prompts = Prompts()
        #expect(!SettingsURIHandler.isEnabled(), "The switch is off here, and the module still runs")
        #expect(admit(Self.watch, sender(Self.widgets), prompts: prompts) == .run)
        #expect(admit(Self.unwatch, sender(Self.widgets), prompts: prompts) == .run)
        #expect(prompts.asked == 0)
    }

    @Test("The Widgets bundle ID with another team, or none, is refused with no prompt", .scratchDefaults)
    func widgetsBundleIDWithoutTheTeamIsRefused() {
        let prompts = Prompts()
        for team in ["OTHER", nil] as [String?] {
            expectRefused(admit(Self.watch, sender(Self.widgets, team: team), trusted: false, prompts: prompts))
            expectRefused(admit(Self.unwatch, sender(Self.widgets, team: team), trusted: false, prompts: prompts))
        }
        #expect(prompts.asked == 0)
    }

    @Test("An approved third-party sender, the Triggers module and any other bundle ID are refused with no prompt", .scratchDefaults)
    func everyoneElseIsRefused() {
        let prompts = Prompts()
        let approved = "com.example.approved.\(UUID().uuidString)"
        SettingsURIHandler.addToWhitelist(bundleId: approved, teamIdentifier: "TEAM")
        for who in [approved, "\(Self.own).module.triggers", "\(Self.own).module.widgets.evil", "\(Self.own).module.Widgets", Self.own, "com.thaw.floe"] {
            for request in [Self.watch, Self.unwatch] {
                expectRefused(admit(request, sender(who), trusted: true, prompts: prompts), "\(who)")
            }
        }
        #expect(prompts.asked == 0, "No dialog and no whitelist for a Now Playing route")
        #expect(!SettingsURIHandler.isWhitelisted(sender: sender("com.example.never"), builtInTrust: { _ in false }))
    }

    @Test("Without an own bundle ID nothing is the Widgets module", .scratchDefaults)
    func noOwnBundleID() {
        let prompts = Prompts()
        expectRefused(admit(Self.watch, sender(Self.widgets), prompts: prompts, own: nil))
    }

    @Test("A malformed watch from anyone is dropped before anyone is asked", .scratchDefaults)
    func malformedWatchIsNotPrompted() {
        let prompts = Prompts()
        let request = SettingsURIRequest(route: .malformed(host: "watch-now-playing"))
        expectRefused(admit(request, sender("com.example.third.\(UUID().uuidString)", team: nil), trusted: false, prompts: prompts))
        #expect(prompts.asked == 0)
    }

    @Test("Every other route keeps its admission order: an approved sender still runs, an unknown one is still asked, authorize still only authorizes", .scratchDefaults)
    func otherRoutesAreUnchanged() {
        let prompts = Prompts()
        let approved = "com.example.approved.\(UUID().uuidString)"
        SettingsURIHandler.addToWhitelist(bundleId: approved, teamIdentifier: "TEAM")
        #expect(admit(SettingsURIRequest(route: .watchSpaces), sender(approved), trusted: false, prompts: prompts) == .run)
        #expect(prompts.asked == 0)
        let stranger = sender("com.example.stranger.\(UUID().uuidString)")
        #expect(admit(SettingsURIRequest(route: .watchSpaces), stranger, trusted: false, prompts: prompts) == .run, "Asked, and the stand-in said yes")
        #expect(prompts.asked == 1)
        #expect(admit(SettingsURIRequest(route: .authorize), sender("com.example.auth.\(UUID().uuidString)"), trusted: false, prompts: prompts) == .authorizedOnly)
        #expect(admit(SettingsURIRequest(route: .watchSpaces), sender(Self.widgets), trusted: true, prompts: prompts) == .run, "The Widgets module keeps its own routes")
    }

    @Test("The Widgets module's ID in the gate is the one the build gives the module: wrap-modules.sh's `ThawWidgets widgets Widgets`")
    func widgetsIDMatchesTheBuild() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appending(path: "scripts/wrap-modules.sh"), encoding: .utf8)
        let spec = try #require(script.range(of: #"ThawWidgets [a-z]+ Widgets"#, options: .regularExpression), "wrap-modules.sh no longer names the Widgets module")
        let segment = script[spec].split(separator: " ")[1]
        let id = try #require(SettingsURIHandler.widgetsModuleBundleID(ownBundleID: Self.own))
        #expect(id == "\(Self.own)\(ModuleLaunchEnvironment.moduleBundleSeparator)\(segment)", "A mismatch would turn the feature off with every other test green")
    }

    @Test("The route's bundle ID is the host's own with the module separator, and the gate runs before anything else in admit")
    func gateIsFirstInAdmit() throws {
        #expect(SettingsURIHandler.widgetsModuleBundleID(ownBundleID: Self.own) == Self.widgets)
        #expect(SettingsURIHandler.widgetsModuleBundleID(ownBundleID: nil) == nil)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Thaw/System/SettingsURIHandler+ApprovalDialog.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "static func admit("))
        let body = String(source[start.lowerBound...])
        let gate = try #require(body.range(of: "request.isNowPlayingRoute"))
        let invalid = try #require(body.range(of: "invalidReason(for:"))
        #expect(gate.lowerBound < invalid.lowerBound, "The gate comes before invalidReason")
        #expect(body.components(separatedBy: "isWhitelisted(sender: identity, builtInTrust: builtInTrust)").count == 3, "The signature check is passed to every whitelist check")
    }
}

private func expectRefused(_ admission: SettingsURIHandler.Admission, _ note: String = "", sourceLocation: SourceLocation = #_sourceLocation) {
    if case .stop = admission { return }
    Issue.record("\(admission) was not a refusal \(note)", sourceLocation: sourceLocation)
}
