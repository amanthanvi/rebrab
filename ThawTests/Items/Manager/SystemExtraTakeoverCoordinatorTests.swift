//
//  SystemExtraTakeoverCoordinatorTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import os
import Testing
@testable import Thaw

/// The coordinator driven through in-memory sections and stand-ins.
@MainActor
final class TakeoverRig {
    let fake = FakeStandInSystem()
    let sections = FakeStandInSections()
    let settings = LayoutSettings()
    let launcher: SystemExtraStandInLauncher
    var shownInControlCenter: Set<String> = []
    private(set) var known: [String] = []
    private(set) lazy var coordinator = SystemExtraTakeoverCoordinator(
        launcher: launcher,
        isShownInMenuBar: { [unowned self] in shownInControlCenter.contains($0) }
    )

    init() {
        launcher = SystemExtraStandInLauncher(system: fake.system)
    }

    func start() {
        coordinator.start(controller: sections, settings: settings) { [unowned self] in known.append($0) }
    }

    /// Lets the stand-in launches the coordinator started finish.
    func drain() async {
        try? await Task.sleep(for: .milliseconds(30))
    }

    static func standInID(_ standIn: SystemExtraStandIn) -> String {
        MenuBarItemTag.canonicalPersistentIdentifier(standIn.itemIdentifier)
    }

    /// The module's original as Control Center reports it, before canonicalising.
    static func moduleTag(_ title: String) -> String {
        MenuBarItemTag(namespace: .menuBarAgent, title: title).tagIdentifier
    }

    static func moduleID(_ title: String) -> String {
        MenuBarItemTag.canonicalPersistentIdentifier(moduleTag(title))
    }

    static let focus = "com.apple.menuextra.focusmode"
    static let airDrop = "com.apple.menuextra.airdrop"
}

@MainActor
@Suite("System extra takeover coordinator", .serialized, .scratchDefaults)
struct SystemExtraTakeoverCoordinatorTests {
    @Test("With module stand-ins off nothing is launched or moved")
    func allOffDoesNothing() async {
        let rig = TakeoverRig()
        rig.settings.enableModuleStandIns = false

        rig.start()
        await rig.drain()

        #expect(rig.fake.opens.isEmpty)
        #expect(rig.sections.writes.isEmpty)
    }

    @Test("Without a Control Center module catalog no module reads as shown")
    func unknownModuleIsNotShown() {
        #expect(!SystemExtraTakeoverCoordinator.isShownInMenuBar("com.example.thaw.tests:Nothing"))
        #expect(!SystemExtraTakeoverCoordinator.isShownInMenuBar(TakeoverRig.moduleTag(TakeoverRig.focus)))
    }
}

@MainActor
@Suite("Control Center module stand-ins", .serialized, .scratchDefaults)
struct ModuleStandInCoordinatorTests {
    private func rig(enabled: Bool = true) -> TakeoverRig {
        let rig = TakeoverRig()
        rig.settings.enableModuleStandIns = enabled
        rig.settings.skippedModuleStandIns = []
        return rig
    }

    @Test("A module whose original is in Hidden gets a stand-in there; modules left visible and off get none")
    func hiddenOriginalGetsStandIn() async {
        let rig = rig()
        rig.sections.sectionAssignment[TakeoverRig.moduleID(TakeoverRig.focus)] = .hidden

        rig.start()
        await settle { rig.fake.opens.count == 1 }
        await rig.drain()

        #expect(rig.fake.opened(.focus) == 1)
        #expect(rig.fake.opens.count == 1)
        #expect(rig.sections.writes == [.section(.hidden, TakeoverRig.standInID(.focus))])
        #expect(rig.launcher.placed == [.focus])
    }

    @Test("A module shown by Control Center in Visible gets a stand-in, and its original is moved to Hidden")
    func shownModuleHandsOverOriginal() async {
        let rig = rig()
        rig.shownInControlCenter = [TakeoverRig.moduleTag(TakeoverRig.airDrop)]
        let original = TakeoverRig.moduleID(TakeoverRig.airDrop)

        rig.start()
        await settle { rig.sections.sectionAssignment[original] == .hidden }
        await rig.drain()

        #expect(rig.fake.opened(.airDrop) == 1)
        #expect(rig.fake.opens.count == 1)
        #expect(rig.sections.writes == [.section(.hidden, original)])
    }

    @Test("An original the user brings back to Visible is moved to Hidden again on the next layout change")
    func layoutChangeRehidesOriginal() async {
        let rig = rig()
        rig.shownInControlCenter = [TakeoverRig.moduleTag(TakeoverRig.airDrop)]
        let original = TakeoverRig.moduleID(TakeoverRig.airDrop)
        rig.start()
        await settle { rig.sections.sectionAssignment[original] == .hidden }

        rig.sections.setSection(.visible, identifier: original)
        rig.sections.announce()
        await settle { rig.sections.sectionAssignment[original] == .hidden }
        await rig.drain()

        #expect(rig.sections.writes.last == .section(.hidden, original))
        #expect(rig.fake.opened(.airDrop) == 1)
    }

    @Test("A stand-in placed in an earlier session keeps its section")
    func savedStandInKeepsSection() async {
        let rig = rig()
        let standIn = TakeoverRig.standInID(.focus)
        rig.sections.sectionAssignment[TakeoverRig.moduleID(TakeoverRig.focus)] = .hidden
        rig.sections.sectionAssignment[standIn] = .alwaysHidden
        rig.sections.sectionItemOrder[.alwaysHidden] = [standIn]

        rig.start()
        await settle { rig.fake.opens.count == 1 }
        await rig.drain()

        #expect(rig.fake.opened(.focus) == 1)
        #expect(rig.sections.writes.isEmpty)
        #expect(rig.sections.sectionAssignment[standIn] == .alwaysHidden)
    }

    @Test("A skipped module launches nothing and hands a saved stand-in's place back to its original")
    func skippedModuleRetiresStandIn() async {
        let rig = rig()
        rig.settings.skippedModuleStandIns = [SystemExtraStandIn.focus.rawValue]
        let standIn = TakeoverRig.standInID(.focus)
        let original = TakeoverRig.moduleID(TakeoverRig.focus)
        rig.sections.sectionAssignment[original] = .hidden
        rig.sections.sectionAssignment[standIn] = .alwaysHidden
        rig.sections.sectionItemOrder[.alwaysHidden] = ["a", standIn, "b"]

        rig.start()
        await rig.drain()

        #expect(rig.fake.opens.isEmpty)
        #expect(rig.sections.writes == [
            .section(.alwaysHidden, original),
            .order(["a", "b"], .alwaysHidden),
        ])
    }

    @Test("Turning module stand-ins off quits a running one and returns its place to the original")
    func disablingStopsAndRetires() async throws {
        let rig = rig()
        let standIn = TakeoverRig.standInID(.focus)
        let original = TakeoverRig.moduleID(TakeoverRig.focus)
        rig.sections.sectionAssignment[original] = .hidden
        rig.sections.sectionItemOrder[.hidden] = [original]
        rig.start()
        await settle { rig.fake.startedProcesses.count == 1 }
        await rig.drain()
        let process = try #require(rig.fake.startedProcesses.only)
        #expect(rig.sections.sectionItemOrder[.hidden] == [original, standIn])

        rig.settings.enableModuleStandIns = false
        await settle { process.terminateCalls > 0 }
        await rig.drain()

        #expect(process.terminateCalls == 1)
        #expect(rig.launcher.placed.isEmpty)
        #expect(rig.sections.writes.suffix(2) == [.section(.hidden, original), .order([original], .hidden)])
    }

    @Test("Per-app leaves originals alone even with replacement choices saved")
    func perAppStopsStandInsAndDoesNotReplaceOriginals() async throws {
        let rig = rig()
        rig.settings.enableNativeAppHiding = true
        let original = TakeoverRig.moduleID(TakeoverRig.focus)
        rig.sections.sectionAssignment[original] = .hidden
        rig.start()
        await rig.drain()
        #expect(rig.fake.opens.isEmpty)
        #expect(rig.sections.writes.isEmpty)

        rig.settings.enableNativeAppHiding = false
        await settle { rig.fake.startedProcesses.count == 1 }
        let process = try #require(rig.fake.startedProcesses.only)
        rig.settings.enableNativeAppHiding = true
        await settle { process.terminateCalls > 0 }
        #expect(rig.settings.enableModuleStandIns)
        #expect(rig.launcher.placed.isEmpty)
        #expect(rig.coordinator.replacedOriginalIdentifiers.isEmpty)
    }

    @Test("A running module stand-in names its original as replaced, and a stopped one does not")
    func runningStandInReplacesItsOriginal() async throws {
        let rig = rig()
        let original = TakeoverRig.moduleID(TakeoverRig.airDrop)
        rig.sections.sectionAssignment[original] = .hidden
        #expect(rig.coordinator.replacedOriginalIdentifiers.isEmpty, "Nothing is replaced before a stand-in runs")
        let changes = ObservedChanges()
        changes.watch { _ = rig.coordinator.replacedOriginalIdentifiers }

        rig.start()
        await settle { rig.fake.startedProcesses.count == 1 }
        await rig.drain()
        #expect(rig.coordinator.replacedOriginalIdentifiers == [original])
        #expect(changes.count == 1, "whoever reads it hears the stand-in start")
        changes.watch { _ = rig.coordinator.replacedOriginalIdentifiers }

        let process = try #require(rig.fake.startedProcesses.only)
        rig.settings.enableModuleStandIns = false
        await settle { process.terminateCalls > 0 }
        await rig.drain()
        #expect(rig.coordinator.replacedOriginalIdentifiers.isEmpty)
        #expect(changes.count == 2, "and hears it stop")
    }

    @Test("Turning off a stand-in that never joined a saved order returns its original to Visible")
    func disablingUnorderedStandInReturnsOriginal() async throws {
        let rig = rig()
        rig.shownInControlCenter = [TakeoverRig.moduleTag(TakeoverRig.focus)]
        let original = TakeoverRig.moduleID(TakeoverRig.focus)
        rig.start()
        await settle { rig.sections.sectionAssignment[original] == .hidden }
        await rig.drain()
        let process = try #require(rig.fake.startedProcesses.only)
        #expect(rig.sections.sectionItemOrder.values.joined().isEmpty)

        rig.settings.enableModuleStandIns = false
        await settle { process.terminateCalls > 0 }
        await rig.drain()

        #expect(rig.sections.authoredSection(for: original) == .visible)
    }

    @Test("The Input menu never gets a stand-in, whatever its old setting, its section or the bar say (L2)")
    func inputMenuGetsNoStandIn() async {
        let rig = rig()
        rig.settings.enableTextInputTakeover = true
        let inputTag = TakeoverRig.moduleTag("com.apple.menuextra.textinput")
        rig.sections.sectionAssignment[TakeoverRig.moduleID("com.apple.menuextra.textinput")] = .hidden
        rig.shownInControlCenter = [inputTag]

        rig.start()
        await rig.drain()
        rig.sections.announce()
        await rig.drain()

        #expect(rig.fake.opened(.textInput) == 0)
        #expect(rig.fake.opens.isEmpty)
        #expect(rig.launcher.placed.isEmpty)
        #expect(rig.coordinator.replacedOriginalIdentifiers.isEmpty, "no original reads as replaced, so none is concealed")
        #expect(rig.sections.writes.isEmpty)
    }

    @Test("A stand-in that failed to launch is tried again on the next layout change")
    func failedLaunchIsRetried() async {
        let rig = rig()
        rig.sections.sectionAssignment[TakeoverRig.moduleID(TakeoverRig.focus)] = .hidden
        rig.fake.missingBundles = [SystemExtraStandIn.focus.bundleURL]
        rig.start()
        await rig.drain()
        #expect(rig.fake.opens.isEmpty)

        rig.fake.missingBundles = []
        rig.sections.announce()
        await settle { rig.fake.opens.count == 1 }

        #expect(rig.fake.opened(.focus) == 1)
    }
}

/// Counts what withObservationTracking reports, one change for each watch.
private final class ObservedChanges: Sendable {
    private let changes = OSAllocatedUnfairLock(initialState: 0)

    var count: Int {
        changes.withLock { $0 }
    }

    func watch(_ read: () -> Void) {
        withObservationTracking(read) { [changes] in changes.withLock { $0 += 1 } }
    }
}
