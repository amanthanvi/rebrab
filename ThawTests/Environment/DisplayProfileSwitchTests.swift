//
//  DisplayProfileSwitchTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// The display change's resolveProfile step, which replaced ProfileManager's own screen observer.
@MainActor
@Suite("Display profile switch", .serialized, .scratchDefaults)
struct DisplayProfileSwitchTests {
    private let suites = ScratchSuites(prefix: "DisplayProfileSwitchTests")

    @Test("Docking applies the docked display's profile once")
    func appliesResolvedProfileOnce() {
        let target = RecordingTarget()
        let docked = target.addProfile(display: "DOCK")
        let profileSwitch = DisplayProfileSwitch(displayUUID: "BUILTIN")

        profileSwitch.settle(displayUUID: "DOCK", activeSpaceKey: nil, on: target)
        profileSwitch.settle(displayUUID: "DOCK", activeSpaceKey: nil, on: target)

        #expect(target.applied == [docked])
    }

    @Test("A change that leaves the bar where it was applies nothing")
    func sameDisplayAppliesNothing() {
        let target = RecordingTarget()
        target.addProfile(display: "DOCK")
        let profileSwitch = DisplayProfileSwitch(displayUUID: "DOCK")

        profileSwitch.settle(displayUUID: "DOCK", activeSpaceKey: nil, on: target)

        #expect(target.applied.isEmpty)
    }

    @Test("A change with no display owning the bar keeps the last one to compare against")
    func missingDisplayKeepsTheLastOne() {
        let target = RecordingTarget()
        target.addProfile(display: "BUILTIN")
        let profileSwitch = DisplayProfileSwitch(displayUUID: "BUILTIN")

        profileSwitch.settle(displayUUID: nil, activeSpaceKey: nil, on: target)
        profileSwitch.settle(displayUUID: "BUILTIN", activeSpaceKey: nil, on: target)

        #expect(target.applied.isEmpty)
        #expect(profileSwitch.lastDisplayUUID == "BUILTIN")
    }

    @Test("Plugging in a second screen switches once, and unplugging it restores the single-display rule")
    func attachAndDetachWithoutMovingMenuBar() throws {
        let set = try #require(ProfileDisplaySet([.init(id: "A", name: "Studio"), .init(id: "B", name: "Laptop")]))
        let target = RecordingTarget()
        let laptop = target.addProfile(display: "B")
        let desk = target.addProfile(set: set)
        let changes = DisplayProfileSwitch(displayUUID: "B", connectedUUIDs: ["B"])
        changes.settle(displayUUID: "A", activeSpaceKey: nil, connectedUUIDs: nil, on: target)
        changes.settle(displayUUID: "OLD", activeSpaceKey: nil, connectedUUIDs: ["A", "B"], on: target)
        changes.settle(displayUUID: nil, activeSpaceKey: nil, connectedUUIDs: ["A", "B"], on: target)
        #expect(target.applied.isEmpty)
        #expect(changes.lastConnectedUUIDs == ["B"])
        changes.settle(displayUUID: "B", activeSpaceKey: nil, connectedUUIDs: ["B", "A"], on: target)
        #expect(target.applied == [desk])
        target.activeProfileID = UUID()
        changes.settle(displayUUID: "A", activeSpaceKey: nil, connectedUUIDs: ["A", "B"], on: target)
        changes.settle(displayUUID: "B", activeSpaceKey: nil, connectedUUIDs: ["B", "A"], on: target)
        #expect(target.applied == [desk], "A manual choice lasts while the combination remains connected")
        changes.settle(displayUUID: "B", activeSpaceKey: nil, connectedUUIDs: ["B"], on: target)
        #expect(target.applied == [desk, laptop])
        changes.settle(displayUUID: "B", activeSpaceKey: nil, connectedUUIDs: ["B", "A"], on: target)
        #expect(target.applied == [desk, laptop, desk])
        changes.settle(displayUUID: nil, activeSpaceKey: nil, connectedUUIDs: ["B"], on: target)
        target.activeProfileID = UUID()
        changes.settle(displayUUID: "B", activeSpaceKey: nil, connectedUUIDs: ["A", "B"], on: target)
        #expect(target.applied == [desk, laptop, desk, desk], "An unplug without a menu bar owner still ends the old episode")
    }

    @Test("A combination reached during a Focus does not switch on an unrelated resize")
    func yieldedSetStillCounts() throws {
        let target = RecordingTarget()
        let set = try #require(ProfileDisplaySet([.init(id: "A", name: nil)]))
        target.addProfile(set: set)
        let changes = DisplayProfileSwitch(displayUUID: "A", connectedUUIDs: ["A", "B"])
        target.focusFilterActive = true
        changes.settle(displayUUID: "A", activeSpaceKey: nil, connectedUUIDs: ["A"], on: target)
        target.focusFilterActive = false
        changes.settle(displayUUID: "A", activeSpaceKey: nil, connectedUUIDs: ["A"], on: target)
        #expect(target.applied.isEmpty)
    }

    @Test("An incomplete initial reading leaves the first confirmed combination eligible")
    func incompleteBaseline() throws {
        let target = RecordingTarget()
        let set = try #require(ProfileDisplaySet([.init(id: "A", name: nil)]))
        let laptop = target.addProfile(set: set)
        let changes = DisplayProfileSwitch(displayUUID: nil, connectedUUIDs: ["A"])
        changes.settle(displayUUID: "A", activeSpaceKey: nil, connectedUUIDs: ["A"], on: target)
        #expect(target.applied == [laptop])
    }

    @Test("A display reached while a Space's profile wins is not switched to on the next change")
    func yieldedDisplayStillCounts() {
        let target = RecordingTarget()
        target.addProfile(display: "DOCK")
        target.addProfile(space: "space-2")
        let profileSwitch = DisplayProfileSwitch(displayUUID: "BUILTIN")

        profileSwitch.settle(displayUUID: "DOCK", activeSpaceKey: "space-2", on: target)
        profileSwitch.settle(displayUUID: "DOCK", activeSpaceKey: nil, on: target)

        #expect(target.applied.isEmpty)
    }

    @Test("The effect step leaves the profile alone when no profile names a display")
    func effectWithoutProfilesAppliesNothing() async throws {
        let directory = try ProfileTestDirectory.make(seeding: ["Default"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let profiles = ProfileManager(profilesDirectory: directory)
        let manager = MenuBarItemManager()
        let effects = MenuBarDisplayChangeEffects(itemManager: manager, repairs: manager.repairs, imageCache: MenuBarItemImageCache(), displaySettings: DisplaySettingsManager(), profiles: profiles, presentationMonitor: PresentationMonitor(), menuBarManager: MenuBarManager())

        await effects.resolveDisplayProfile()

        #expect(profiles.activeProfileID == nil)
        #expect(profiles.layoutTask == nil)
    }

    @Test("A settle leaves the old profile in place until the pending switch is admitted")
    func settleTailLeavesTheSwitchToFinish() throws {
        let defaults = try #require(suites.make())
        let settled = ProfileSettleReapply.Record(defaults: defaults)
        try ProfileTestDirectory.withManager(seeding: ["Laptop", "Docked"]) { profiles, _ in
            let laptop = try #require(profiles.profiles.first { $0.name == "Laptop" })
            let docked = try #require(profiles.profiles.first { $0.name == "Docked" })
            profiles.activeProfileID = laptop.id
            settled.lastSettledProfileID = laptop.id

            profiles.switchAutomatically(to: docked, on: AppState(), trigger: "a test display")
            // Stop the apply before it reaches the settings, spacing or layout; it has only been scheduled.
            profiles.layoutTask?.cancel()

            #expect(profiles.activeProfileID == laptop.id)
            #expect(profiles.pendingApplyProfileID == docked.id)
            #expect(settled.settle(activeProfileID: profiles.activeProfileID, pendingApplyProfileID: profiles.pendingApplyProfileID) == .keep)
        }
    }

    @Test("After the dock disconnects and the person switches profiles, redocking applies the dock's profile again")
    func redockStartsANewDisplayEpisode() async throws {
        let directory = try ProfileTestDirectory.make(seeding: ["Laptop", "Desk"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = ProfileManager(profilesDirectory: directory)
        let appState = AppState()
        manager.appState = appState
        let desk = try #require(manager.profiles.first { $0.name == "Desk" })
        let laptop = try #require(manager.profiles.first { $0.name == "Laptop" })
        manager.setAssociatedDisplay(uuid: "DOCK", forProfileID: desk.id)
        manager.place = { ("Space", "DOCK") }
        let displays = DisplayProfileSwitch(displayUUID: "BUILTIN")
        try await ProfileManager.$spacingApplyForTesting.withValue({ .init(didRelaunch: false, recoveredBundleIDs: [], failedAppNames: []) }) {
            displays.settle(displayUUID: "DOCK", activeSpaceKey: nil, connectedUUIDs: ["DOCK", "BUILTIN"], on: manager)
            _ = await manager.layoutTask?.value
            #expect(manager.activeProfileID == desk.id)
            #expect(ProfileSettleReapply.Record().settle(activeProfileID: desk.id, pendingApplyProfileID: nil) == .keep)
            displays.settle(displayUUID: nil, activeSpaceKey: nil, connectedUUIDs: ["BUILTIN"], on: manager)
            let switched = try manager.switchToProfile(id: laptop.id, on: appState)
            _ = await switched.value
            #expect(manager.activeProfileID == laptop.id)
            displays.settle(displayUUID: "DOCK", activeSpaceKey: nil, connectedUUIDs: ["DOCK", "BUILTIN"], on: manager)
            _ = await manager.layoutTask?.value
            #expect(manager.activeProfileID == desk.id)
        }
    }

    @Test("The profile manager no longer observes screen-parameter changes itself")
    func profilesHaveNoScreenObserver() throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Thaw/Settings/Models/Profiles", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty, "the Profiles folder holds no Swift sources to scan")

        let observers = try files.filter { file in
            try String(contentsOf: file, encoding: .utf8).contains("didChangeScreenParametersNotification")
        }

        #expect(observers.map(\.lastPathComponent).isEmpty)
    }
}

@MainActor
private final class RecordingTarget: DisplayProfileTarget {
    private(set) var profiles: [ProfileMetadata] = []
    var activeProfileID: UUID?
    var focusFilterActive = false
    private(set) var applied: [UUID] = []

    @discardableResult
    func addProfile(display: String? = nil, set: ProfileDisplaySet? = nil, space: String? = nil) -> UUID {
        let meta = ProfileMetadata(id: UUID(), name: "Profile", createdAt: .now, modifiedAt: .now, associatedDisplayUUID: display, associatedDisplaySet: set, associatedSpaceKey: space)
        profiles.append(meta)
        return meta.id
    }

    func applyResolvedDisplayProfile(_ match: DisplayProfileResolution.Match) {
        applied.append(match.id)
        activeProfileID = match.id
    }

    func reconcileDisplayEpisode(displayUUID _: String?, connectedUUIDs _: Set<String>?) {}
}

@MainActor
@Suite("Active menu bar profile moves")
struct ActiveDisplayProfileMoveTests {
    @MainActor
    private final class Screens {
        let target = RecordingTarget()
        let changes = DisplayProfileSwitch(displayUUID: "A", connectedUUIDs: ["A", "B"])
        var displayID: UInt32? = 1
        var connected: Set<String>? = ["A", "B"]
        var space: String?
        var enabled = true
        var settling = false
        var reads = 0
        var presentationChanges = 0
        var presentationNeeded = false
        lazy var watcher = ActiveMenuBarDisplayWatcher(readDisplayID: { [unowned self] in
            reads += 1
            return displayID
        }, idleGate: IdleGate(center: NotificationCenter()))

        func start() {
            watcher.isNeeded = { [unowned self] in presentationNeeded }
            watcher.onChange = { [unowned self] in presentationChanges += 1 }
            changes.watchOwners(
                using: watcher,
                on: target,
                enabled: { [unowned self] in enabled },
                settling: { [unowned self] in settling },
                connected: { [unowned self] in connected },
                place: { [unowned self] in (space, displayID.map { $0 == 1 ? "A" : "B" }) }
            )
        }

        func move(_ id: UInt32?) {
            displayID = id
            watcher.check()
        }
    }

    @Test("1 to 2 to 2 to 1 needs no screen change notification or presentation rule")
    func ownerChanges() {
        let screens = Screens()
        let laptop = screens.target.addProfile(display: "A")
        let desk = screens.target.addProfile(display: "B")
        screens.start()
        #expect(screens.watcher.isTimerArmed)
        #expect(screens.target.applied.isEmpty, "Startup owns the first decision")
        screens.move(2)
        #expect(screens.target.applied == [desk])
        screens.target.activeProfileID = UUID()
        screens.move(2)
        screens.move(nil)
        screens.move(2)
        #expect(screens.target.applied == [desk], "Duplicate checks preserve a manual choice")
        screens.move(1)
        #expect(screens.target.applied == [desk, laptop])
        #expect(screens.presentationChanges == 0)
    }

    @Test("An exact set owns both screens even while the notch or Always Show follows the active display")
    func combinationTakesPriority() throws {
        let screens = Screens()
        screens.presentationNeeded = true
        screens.target.addProfile(display: "A")
        screens.target.addProfile(display: "B")
        let pair = try #require(ProfileDisplaySet([.init(id: "B", name: nil), .init(id: "A", name: nil)]))
        screens.target.addProfile(set: pair)
        screens.start()
        screens.move(2)
        screens.move(1)
        #expect(screens.target.applied.isEmpty)
        #expect(screens.presentationChanges == 2)
        screens.presentationNeeded = false
        screens.watcher.updateTimer()
        #expect(!screens.watcher.isTimerArmed)
    }

    @Test("Only connected display claims need checks, and enabling a rule seeds without replaying the old owner")
    func demand() {
        let screens = Screens()
        screens.target.addProfile(display: "disconnected")
        screens.start()
        #expect(!screens.watcher.isTimerArmed)
        screens.move(2)
        #expect(screens.reads == 0)
        let laptop = screens.target.addProfile(display: "A")
        screens.watcher.updateTimer()
        #expect(screens.target.applied.isEmpty)
        screens.move(1)
        #expect(screens.target.applied == [laptop])
        screens.enabled = false
        screens.watcher.updateTimer()
        #expect(!screens.watcher.isTimerArmed)
        screens.move(2)
        screens.target.activeProfileID = UUID()
        screens.enabled = true
        screens.watcher.updateTimer()
        #expect(screens.target.applied == [laptop])
        screens.move(1)
        #expect(screens.target.applied == [laptop, laptop])
        screens.connected = ["A"]
        screens.watcher.updateTimer()
        #expect(!screens.watcher.isTimerArmed)
    }

    @Test("A Space or Focus wins a move and a stale move never replays after the displays settle")
    func guardedMoves() {
        let screens = Screens()
        screens.target.addProfile(display: "A")
        let desk = screens.target.addProfile(display: "B")
        screens.target.addProfile(space: "office")
        screens.start()
        screens.target.focusFilterActive = true
        screens.move(2)
        screens.target.focusFilterActive = false
        screens.space = "office"
        screens.move(1)
        screens.space = nil
        screens.settling = true
        screens.move(2)
        screens.move(1)
        screens.settling = false
        screens.move(1)
        #expect(screens.target.applied.isEmpty)
        screens.connected = nil
        screens.move(2)
        screens.connected = ["A", "B", "C"]
        screens.move(2)
        #expect(screens.target.applied.isEmpty, "Only a topology settle may consume a changed or partial set")
        screens.connected = ["B", "A"]
        screens.move(2)
        #expect(screens.target.applied == [desk])
        screens.changes.settle(displayUUID: "B", activeSpaceKey: nil, connectedUUIDs: ["A", "B"], on: screens.target)
        #expect(screens.target.applied == [desk], "The same settle cannot apply the profile twice")
    }

    @Test("A screen settle that sees the other owner between samples still permits the return move")
    func settleBetweenSamples() {
        let screens = Screens()
        let laptop = screens.target.addProfile(display: "A")
        let desk = screens.target.addProfile(display: "B")
        screens.start()
        screens.displayID = 2
        screens.changes.settle(displayUUID: "B", activeSpaceKey: nil, connectedUUIDs: ["A", "B"], on: screens.target)
        screens.watcher.profileOwnerSettled()
        #expect(screens.target.applied == [desk])
        screens.move(1)
        #expect(screens.target.applied == [desk, laptop])
    }
}
