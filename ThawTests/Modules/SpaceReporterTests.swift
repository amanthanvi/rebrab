//
//  SpaceReporterTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarModel
import Testing
@testable import Thaw
import ThawModuleKit

@Suite("The Space report Rebrab builds for modules")
struct ActiveSpaceReportBuilderTests {
    private func spaces(firstID: Int, display: String = "DISPLAY-A") -> [Bridging.ManagedSpace] {
        [
            .init(spaceID: firstID, persistentKey: "A-1", displayIdentifier: display, ordinal: 1),
            .init(spaceID: firstID + 1, persistentKey: "FULL", displayIdentifier: display, ordinal: 2, kind: .fullscreen, ownerPID: 42),
            .init(spaceID: firstID + 2, persistentKey: "A-2", displayIdentifier: display, ordinal: 3),
            .init(spaceID: firstID + 3, persistentKey: "B-1", displayIdentifier: "DISPLAY-B", ordinal: 1),
        ]
    }

    @Test("Desktops are numbered per display without counting full screen Spaces, and each display's shown desktop is current")
    func numbersAndCurrent() {
        let report = ActiveSpaceReportBuilder.make(
            spaces: spaces(firstID: 10), shown: [12, 13], displayNames: ["DISPLAY-A": "Built-in"], mainDisplayID: "DISPLAY-A"
        )
        #expect(report.version == ActiveSpaceReport.currentVersion)
        #expect(report.displays.map(\.id) == ["DISPLAY-A", "DISPLAY-B"])
        #expect(report.displays[0].name == "Built-in")
        #expect(report.displays[0].desktops == [1, 2])
        #expect(report.displays[0].currentDesktop == 2)
        #expect(report.displays[1].desktops == [1])
        #expect(report.displays[1].currentDesktop == 1)
        #expect(report.displays[1].name == String(localized: "Display"), "A display without a known name gets a plain one")
    }

    @Test("A display showing a full screen Space has no current desktop")
    func fullScreenIsNoDesktop() {
        let report = ActiveSpaceReportBuilder.make(spaces: spaces(firstID: 10), shown: [11], displayNames: [:], mainDisplayID: nil)
        #expect(report.displays[0].currentDesktop == nil)
        #expect(report.displays[0].desktops == [1, 2])
    }

    @Test("A new login renumbers every Space ID, and the report comes out the same")
    func reloginKeepsNumbers() {
        let before = ActiveSpaceReportBuilder.make(spaces: spaces(firstID: 10), shown: [12, 13], displayNames: [:], mainDisplayID: nil)
        let after = ActiveSpaceReportBuilder.make(spaces: spaces(firstID: 700), shown: [702, 703], displayNames: [:], mainDisplayID: nil)
        #expect(before == after, "No ID is in it, so a login changes nothing a module sees")
    }

    @Test("The report holds no ID, label or app name")
    func carriesNothingMore() throws {
        let report = ActiveSpaceReportBuilder.make(spaces: spaces(firstID: 10), shown: [12], displayNames: [:], mainDisplayID: nil)
        let json = try #require(report.userInfo["report"])
        #expect(!json.contains("Safari") && !json.contains("label") && !json.contains("\"id\":10") && !json.contains("kind"))
    }

    @Test("With displays sharing their Spaces the window server's \"Main\" is the main screen's UUID, so triggers keep matching when the setting changes")
    func sharedDisplayIsMapped() {
        let name = ["MAIN-UUID": "Built-in Retina Display"]
        let separate = ActiveSpaceReportBuilder.make(
            spaces: spaces(firstID: 10, display: "MAIN-UUID"), shown: [12], displayNames: name, mainDisplayID: "MAIN-UUID"
        )
        let shared = ActiveSpaceReportBuilder.make(
            spaces: spaces(firstID: 10, display: ActiveSpaceReportBuilder.sharedDisplayIdentifier), shown: [12], displayNames: name, mainDisplayID: "MAIN-UUID"
        )
        #expect(shared.displays[0].id == "MAIN-UUID")
        #expect(shared.displays[0].name == "Built-in Retina Display", "The name is found under the real UUID")
        #expect(shared == separate)
        // Without a main screen to map to, the identifier stays as the window server gave it.
        let unmapped = ActiveSpaceReportBuilder.make(
            spaces: spaces(firstID: 10, display: ActiveSpaceReportBuilder.sharedDisplayIdentifier), shown: [12], displayNames: name, mainDisplayID: nil
        )
        #expect(unmapped.displays[0].id == "Main")
    }
}

@MainActor
@Suite("The Space report, routed to the Triggers module")
struct SpaceReporterTests {
    private static let host = "com.example.rebrab.test"
    private static let triggers = "\(host).module.triggers"

    private final class Sent {
        var notices: [(name: String, info: [String: String])] = []
    }

    private func report(current: Int) -> ActiveSpaceReport {
        ActiveSpaceReport(displays: [.init(id: "A", name: "Built-in", desktops: [1, 2], currentDesktop: current)])
    }

    private func make(current: @escaping () -> Int, host: String? = host) -> (SpaceReporter, Sent) {
        let sent = Sent()
        let reporter = SpaceReporter(
            hostBundleIdentifier: host,
            snapshot: { [self] in report(current: current()) },
            deliver: { sent.notices.append(($0.rawValue, $1)) }
        )
        return (reporter, sent)
    }

    private func currentDesktops(_ sent: Sent) -> [Int?] {
        sent.notices.map { ActiveSpaceReport(userInfo: $0.info)?.displays.first?.currentDesktop }
    }

    @Test("Nothing is posted until a sender watches, then the report goes out once, and on each change after that")
    func connectAndChange() {
        var desktop = 1
        let (reporter, sent) = make { desktop }
        reporter.spacesChanged()
        #expect(sent.notices.isEmpty, "Nobody is watching")
        reporter.watch(sender: Self.triggers)
        #expect(sent.notices.map(\.name) == ["com.example.rebrab.test.module.spaces.report"])
        desktop = 2
        reporter.spacesChanged()
        desktop = 1
        reporter.spacesChanged()
        #expect(currentDesktops(sent) == [1, 2, 1])
    }

    @Test("Each watcher is its own: one letting go doesn't stop the reports for another")
    func watchersAreSeparate() {
        let (reporter, sent) = make { 1 }
        reporter.watch(sender: Self.triggers)
        reporter.watch(sender: "com.example.other")
        reporter.unwatch(sender: "com.example.other")
        reporter.unwatch(sender: "com.example.never.watched")
        reporter.spacesChanged()
        #expect(sent.notices.count == 3)
        reporter.unwatch(sender: Self.triggers)
        reporter.spacesChanged()
        #expect(sent.notices.count == 3)
        reporter.watch(sender: Self.triggers)
        #expect(sent.notices.count == 4, "Asking again starts it again")
    }

    @Test("A module quitting ends its reports, and another module quitting changes nothing")
    func quitEndsTheWatch() {
        let (reporter, sent) = make { 1 }
        reporter.watch(sender: Self.triggers)
        reporter.moduleQuit(bundleIdentifier: "\(Self.host).module.automation")
        reporter.spacesChanged()
        #expect(sent.notices.count == 2)
        reporter.moduleQuit(bundleIdentifier: Self.triggers)
        reporter.spacesChanged()
        #expect(sent.notices.count == 2)
    }

    @Test("With no bundle ID there is no scope to post under, so nothing is posted")
    func noHost() {
        let (reporter, sent) = make(current: { 1 }, host: nil)
        reporter.watch(sender: Self.triggers)
        #expect(sent.notices.isEmpty)
    }

    @Test("A request that arrives before the reporter starts is answered and kept, and a switch afterwards sends one")
    func requestBeforeStart() async {
        var desktop = 1
        let (reporter, sent) = make { desktop }
        reporter.watch(sender: Self.triggers)
        #expect(sent.notices.count == 1)
        #expect(!reporter.isListening)
        let clock = ContinuousClock.now
        let changes = SpaceChanges(activeSpaceID: { 1 }, shownSpaceIDs: { [] }, now: { clock })
        let (feed, input) = AsyncStream<SpaceSignal>.makeStream()
        changes.start(feed: feed)
        reporter.start(changes: changes)
        defer {
            reporter.stop()
            changes.stop()
        }
        #expect(reporter.isListening)
        desktop = 2
        input.yield(.activeSpace)
        #expect(await wait { sent.notices.count == 2 })
        #expect(currentDesktops(sent) == [1, 2])
        input.yield(.spaceList)
        #expect(await wait { sent.notices.count == 3 }, "A Space made or removed reports too")
        reporter.stop()
        #expect(!reporter.isListening)
    }

    private func wait(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0 ..< 300 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}

@MainActor
@Suite("The Spaces reporter is started with the modules")
struct SpaceReporterStartupTests {
    private func changes() -> SpaceChanges {
        SpaceChanges(activeSpaceID: { 1 }, shownSpaceIDs: { [] })
    }

    @Test("Starting the host's observers starts the reporter, so it listens before any module launches")
    func hostStartsTheReporter() {
        let system = ModuleHostTests.FakeSystem()
        _ = system.addModule("triggers")
        system.savedEnabled = [ModuleIdentifier.scripts.rawValue]
        let host = ModuleHost(environment: system.environment())
        let reporter = SpaceReporter(hostBundleIdentifier: "com.example.rebrab.test", snapshot: { ActiveSpaceReport(displays: []) }, deliver: { _, _ in })
        #expect(!reporter.isListening)
        host.startObservingTerminations(spaceChanges: changes(), reporter: reporter)
        #expect(reporter.isListening)
        #expect(system.scriptsBacklogEnabled == [true], "The saved enable choice applies before the first scan")
        #expect(system.launched.isEmpty, "Before any module is launched")
        reporter.stop()
    }

    @Test("A host that only mirrors the app's modules, as the settings process does, starts no reporter")
    func mirroringHostStartsNothing() {
        let system = ModuleHostTests.FakeSystem()
        let host = ModuleHost(environment: system.environment())
        let remote = SettingsRemote { _ in }
        host.remote = { remote }
        let reporter = SpaceReporter(hostBundleIdentifier: "com.example.rebrab.test", snapshot: { ActiveSpaceReport(displays: []) }, deliver: { _, _ in })
        host.startObservingTerminations(spaceChanges: changes(), reporter: reporter)
        #expect(!reporter.isListening)
    }

    @Test("The app's setup starts the host's observers before it launches the modules")
    func startupOrder() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Thaw/App/AppState.swift"), encoding: .utf8)
        // The setup starts the modules through one helper (AppState+Modules.swift), called once.
        #expect(source.components(separatedBy: "startModules()").count == 2)
        let helper = try String(contentsOf: root.appendingPathComponent("Thaw/App/AppState+Modules.swift"), encoding: .utf8)
        let body = try #require(helper.components(separatedBy: "func startModules() {").dropFirst().first)
        let observing = try #require(body.range(of: "moduleHost.startObservingTerminations(spaceChanges: spaceChanges)"))
        let launching = try #require(body.range(of: "await moduleHost.startAll()"))
        #expect(observing.lowerBound < launching.lowerBound)
    }

    @Test("Any sender that quits, launched by Rebrab or not, loses its Spaces watch along with its holds")
    func quitEndsReports() {
        let reporter = SpaceReporter(hostBundleIdentifier: "com.example.rebrab.test", snapshot: { ActiveSpaceReport(displays: []) }, deliver: { _, _ in })
        let items = HeldItemReveals(reveal: { _ in }, conceal: { _ in })
        let section = HeldSectionReveals(isRevealed: { false }, reveal: {}, conceal: {})
        let module = "com.example.rebrab.test.module.triggers"
        let thirdParty = "com.example.approved.app"
        reporter.watch(sender: module)
        reporter.watch(sender: thirdParty)
        section.hold(for: thirdParty)
        AppDelegate.releaseHolds(for: thirdParty, items: items, section: section, spaces: reporter, nowPlaying: NowPlayingReporter(writer: nil))
        #expect(reporter.watchers == [module], "Only the sender that quit is forgotten")
        #expect(!section.isHeld, "Its other holds go the same way")
        AppDelegate.releaseHolds(for: module, items: items, section: section, spaces: reporter, nowPlaying: NowPlayingReporter(writer: nil))
        #expect(reporter.watchers.isEmpty)
    }

    @Test("A holder's quit, read from the running list, ends its watch even while the quitting process is still listed")
    func terminationPath() throws {
        let reporter = SpaceReporter(hostBundleIdentifier: "com.example.rebrab.test", snapshot: { ActiveSpaceReport(displays: []) }, deliver: { _, _ in })
        let items = HeldItemReveals(reveal: { _ in }, conceal: { _ in })
        let section = HeldSectionReveals(isRevealed: { false }, reveal: {}, conceal: {})
        let quit = [RunningApplicationsWatcher.Process(pid: 4242, bundleIdentifier: "com.example.holder"), .init(pid: 4243, bundleIdentifier: nil)]
        let holders = AppDelegate.quitHolders(quit)
        #expect(holders.count == 1, "a process without a bundle ID holds nothing")
        let holder = try #require(holders.first)
        #expect(holder.pid == 4242 && holder.bundle == "com.example.holder")
        reporter.watch(sender: holder.bundle)
        section.hold(for: holder.bundle)
        // Another process of the same app is still running, so the holder lives on.
        AppDelegate.releaseHolds(ofTerminated: holder, running: [holder.pid, holder.pid + 1], items: items, section: section, spaces: reporter, nowPlaying: NowPlayingReporter(writer: nil))
        #expect(reporter.watchers == [holder.bundle] && section.isHeld)
        // NSWorkspace still lists the process that quit as its notice arrives: it is the last one.
        AppDelegate.releaseHolds(ofTerminated: holder, running: [holder.pid], items: items, section: section, spaces: reporter, nowPlaying: NowPlayingReporter(writer: nil))
        #expect(reporter.watchers.isEmpty && !section.isHeld)
    }

    @Test("The hook every holder's quit reaches releases the Spaces watch, and ModuleHost doesn't do it a second way")
    func quitHookReleasesWatches() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let holds = try String(contentsOf: root.appendingPathComponent("Thaw/App/AppDelegate+ModuleHolds.swift"), encoding: .utf8)
        let hook = try #require(holds.range(of: "func releaseModuleHolds(for module: String) {"))
        #expect(holds[hook.upperBound...].prefix(300).contains("spaces: SpaceReporter.shared"))
        let host = try String(contentsOf: root.appendingPathComponent("Thaw/Modules/ModuleHost.swift"), encoding: .utf8)
        #expect(!host.contains("SpaceReporter.shared"), "ModuleHost's quit reaches the hook through onModuleQuit")
    }
}
