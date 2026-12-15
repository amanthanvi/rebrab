//
//  TableListedItemsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Synchronization
import Testing
@testable import Thaw

/// Items behind macOS's overflow, and apps Control Center's list switched off, are listed from the order table
/// even though their apps' own trees don't list them (ADR 0014, Decision 3), only with the user's grants, and
/// only as listings.
struct TableListedItemsTests {
    typealias Provider = MenuBarItemAXProvider

    static let meters = Provider.App(pid: 40, bundleID: "eu.example.meters", localizedName: "Meters", locations: ["eu.example.meters", "Meters"])
    static let sleeper = Provider.App(pid: 41, bundleID: "com.example.sleeper", localizedName: "Sleeper", locations: ["com.example.sleeper", "Sleeper"])
    static let lone = Provider.App(pid: 42, bundleID: "com.example.lone", localizedName: "Lone", locations: ["com.example.lone"])
    static let keyless = Provider.App(pid: 43, bundleID: "com.example.keyless", localizedName: "Keyless", locations: ["com.example.keyless"])

    static let table = PositionTable(raw: [
        "module:Clock": .real(0), "status:eu.example.meters::CPU_mini": .real(200), "status:eu.example.meters::GPU_mini": .real(294),
        "status:eu.example.meters::Disk_mini": .real(341), "status:com.example.sleeper::Item-0": .real(500),
        "status:com.example.sleeper::Item-1": .real(520), "status:com.example.lone::Item-0": .real(600),
    ])

    static func overflowed(_ pid: Int32, _ key: String, x: CGFloat, appDrawnCount: Int = 3) -> OverflowedItems.Listed {
        OverflowedItems.Listed(ownerPID: pid, key: ItemKey(key), frame: CGRect(x: x, y: 0, width: 47, height: 37), appDrawnCount: appDrawnCount)
    }

    static func raw(_ pid: pid_t, _ title: String, x: CGFloat) -> Provider.RawItem {
        Provider.RawItem(namespace: .string("eu.example.meters"), identityTitle: title, displayTitle: title,
                         bounds: CGRect(x: x, y: 4, width: 33, height: 24), ownerPID: pid)
    }

    static let twoOverflowed = [
        overflowed(40, "status:eu.example.meters::GPU_mini", x: 1052), overflowed(40, "status:eu.example.meters::Disk_mini", x: 1057),
    ]

    @Test("An app's overflowed items are listed under the keys its visible ones leave, at their overflow frames")
    func overflowedItemsOfAnAppThatListsItsVisibleOnes() {
        let read = Provider.TableListedRead(overflowed: Self.twoOverflowed, table: Self.table, switchedOff: nil)
        let items = Provider.tableListedItems(besides: [Self.raw(40, "CPU_mini", x: 1300)], read: read, apps: [Self.meters])
        #expect(items.map(\.identityTitle) == ["GPU_mini", "Disk_mini"])
        #expect(items.map(\.bounds.minX) == [1052, 1057])
        #expect(items.allSatisfy { $0.namespace == .string("eu.example.meters") && $0.displayTitle == "Meters" })
    }

    @Test("An overflowed item the app's tree already lists isn't listed twice")
    func listedOnce() {
        let read = Provider.TableListedRead(overflowed: [Self.overflowed(40, "status:eu.example.meters::GPU_mini", x: 1052, appDrawnCount: 1)],
                                            table: Self.table, switchedOff: nil)
        #expect(Provider.tableListedItems(besides: [Self.raw(40, "GPU_mini", x: 1052)], read: read, apps: [Self.meters]).isEmpty)
    }

    /// Council round 1, 6: while an item leaves the overflow the app's tree can already list it under its own
    /// title, and the stale overflow entry listed it a second time.
    @Test("An overflowed entry the app's own items account for, by frame or by count, isn't listed")
    func leavingTheOverflowIsntDuplicated() {
        let apart = [
            Self.overflowed(40, "status:eu.example.meters::GPU_mini", x: 1052), Self.overflowed(40, "status:eu.example.meters::Disk_mini", x: 1110),
        ]
        let read = Provider.TableListedRead(overflowed: apart, table: Self.table, switchedOff: nil)
        // The app draws 3 and its tree lists 2 (one of them over the GPU entry's frame): room for one, and not that one.
        let own = [Self.raw(40, "CPU_mini", x: 1300), Self.raw(40, "Item-1", x: 1054)]
        #expect(Provider.tableListedItems(besides: own, read: read, apps: [Self.meters]).map(\.identityTitle) == ["Disk_mini"])
        // Its tree lists all 3 it draws: nothing is left to list.
        let all = own + [Self.raw(40, "Item-2", x: 1200)]
        #expect(Provider.tableListedItems(besides: all, read: read, apps: [Self.meters]).isEmpty)
    }

    @Test("An app with one overflowed item and nothing listed is left to DrawnOnlyItems")
    func aLoneOverflowedItemIsDrawnOnlyItems() {
        let read = Provider.TableListedRead(overflowed: [Self.overflowed(42, "status:com.example.lone::Item-0", x: 1060, appDrawnCount: 1)],
                                            table: Self.table, switchedOff: nil)
        #expect(Provider.tableListedItems(besides: [], read: read, apps: [Self.lone]).isEmpty)
    }

    /// Council round 1, 6: an app with no key was listed as an invented Item-0, and every key, stale or not, was listed.
    @Test("A switched-off app is listed under its one key, or the keys Rebrab has seen it under, never an invented one")
    func switchedOffAppsAreListedUnderRealKeys() {
        let read = Provider.TableListedRead(overflowed: [], table: Self.table, switchedOff: ["com.example.sleeper", "com.example.lone", "com.example.keyless"])
        let items = Provider.tableListedItems(besides: [], read: read, apps: [Self.sleeper, Self.lone, Self.keyless])
        #expect(items.map(\.identityTitle) == ["Item-0"])
        #expect(items.allSatisfy { $0.ownerPID == 42 && $0.bounds.minX == MenuBarItemGeometry.transientSentinelX })
        var seen = read
        seen.savedTitles = ["com.example.sleeper": ["Item-1"]]
        #expect(Provider.tableListedItems(besides: [], read: seen, apps: [Self.sleeper]).map(\.identityTitle) == ["Item-1"])
    }

    @Test("Without the Control Center grant, a switched-off app can't be told and isn't listed")
    func withoutTheGrantNothingIsParked() {
        let read = Provider.TableListedRead(overflowed: [], table: Self.table, switchedOff: nil)
        #expect(Provider.tableListedItems(besides: [], read: read, apps: [Self.sleeper, Self.lone]).isEmpty)
    }

    /// Council round 1, 1: the source read both files with no grant check at all.
    @Test("Each file is read only with its grant: nothing without the table's, no switched-off apps without Control Center's")
    func readsOnlyWithConsent() async {
        let reads = Mutex<[String]>([])
        func source(table: Bool, tracked: Bool) -> Provider.TableListedSource {
            Provider.TableListedSource(
                consent: { (table, tracked) },
                readTable: { reads.withLock { $0.append("table") }; return Self.table },
                readBar: { reads.withLock { $0.append("bar") }; return MenuBarSnapshot(agentPID: 1, barFrame: nil, items: []) },
                readSwitchedOff: { reads.withLock { $0.append("tracked") }; return ["com.example.lone"] }
            )
        }
        #expect(await Provider.read(from: source(table: false, tracked: true)) == nil)
        #expect(reads.withLock { $0 }.isEmpty)
        let tableOnly = await Provider.read(from: source(table: true, tracked: false))
        #expect(tableOnly != nil && tableOnly?.switchedOff == nil)
        #expect(!reads.withLock { $0 }.contains("tracked"))
        #expect(await Provider.read(from: source(table: true, tracked: true))?.switchedOff == ["com.example.lone"])
    }

    /// Council round 2, 2: the source read through MenuBarController.withAccess, which neither reports a lapsed
    /// grant nor stops reading after one.
    @MainActor
    @Test("A container that refuses marks the grant lapsed, and the next read asks nothing")
    func aRefusedReadLapsesTheGrant() async throws {
        struct Refusing: PreferenceStore {
            func read(_: String, in container: PreferenceContainer) throws -> PlistValue? {
                throw PreferenceError.accessDenied(path: container.plistPath)
            }

            func write(_: PlistValue?, forKey _: String, in container: PreferenceContainer) throws {
                throw PreferenceError.accessDenied(path: container.plistPath)
            }
        }
        let directory = FileManager.default.temporaryDirectory.appending(path: "TableListedItemsTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let control = MenuBarController(
            stateDirectory: directory, preferences: Refusing(), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: EmptyBar(), requiresGrants: false
        )
        let mechanism = MenuBarMechanism(testing: control)
        #expect(mechanism.canReadTable)
        #expect(await Provider.read(from: .live(mechanism)) == nil)
        #expect(mechanism.lapsedGrants.contains(.table))
        #expect(!mechanism.canReadTable)
    }

    private struct EmptyBar: BarReading {
        func snapshot() throws -> MenuBarSnapshot { MenuBarSnapshot(agentPID: 1, barFrame: nil, items: []) }
        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot { try snapshot() }
    }

    /// Council round 1, 6, and round 2, 1: a switched-off app placed in Hidden kept the assertion up; dropping every
    /// listed-only item from the plan then hid an app that one of them kept shown.
    @Test("Only a switched-off app's item in a concealed section leaves the hiding plan; new-item placement skips every listed item")
    func listedOnlyItemsAndTheHidingPlan() {
        let concealed = HidingPlan.concealedSections(revealed: nil)
        // A split app: a drawn Hidden item and an overflowed Visible one, listed from the table. It stays shown.
        let split: [String: MenuBarSectionName] = ["com.example.split:Drawn": .hidden, "com.example.split:Over": .visible]
        let splitPlan = HidingPlan.make(assignment: Provider.hidingAssignment(split, switchedOff: [], concealed: concealed), revealed: nil)
        #expect(splitPlan.hiddenApps.isEmpty && splitPlan.shownApps == ["com.example.split"])
        // An overflowed app the user put in Hidden, its items all listed from the table, still hides.
        let overflowed: [String: MenuBarSectionName] = ["com.example.over:A": .hidden, "com.example.over:B": .hidden]
        let overflowedPlan = HidingPlan.make(assignment: Provider.hidingAssignment(overflowed, switchedOff: [], concealed: concealed), revealed: nil)
        #expect(overflowedPlan.hiddenApps == ["com.example.over"])
        // A switched-off app whose only item is in Hidden hides nothing: macOS doesn't draw it anyway.
        let off: [String: MenuBarSectionName] = ["com.example.off:Item-0": .hidden]
        let offPlan = HidingPlan.make(assignment: Provider.hidingAssignment(off, switchedOff: ["com.example.off:Item-0"], concealed: concealed), revealed: nil)
        #expect(offPlan.hiddenApps.isEmpty)
        // In Visible it stays, so it keeps nothing else hidden.
        #expect(Provider.hidingAssignment(["com.example.off:Item-0": .visible], switchedOff: ["com.example.off:Item-0"], concealed: concealed).count == 1)

        let listed = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.lone"), title: "Item-0", instanceIndex: 0),
            windowID: 9, ownerPID: 42, sourcePID: 42, bounds: CGRect(x: -1, y: 0, width: 22, height: 24), title: "Lone", isOnScreen: true
        )
        let drawn = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("eu.example.meters"), title: "CPU_mini", instanceIndex: 0),
            windowID: 10, ownerPID: 40, sourcePID: 40, bounds: CGRect(x: 1300, y: 0, width: 33, height: 24), title: "Meters", isOnScreen: true
        )
        #expect(Provider.placeable([listed, drawn], listedOnly: [listed.canonicalIdentifier]).map(\.canonicalIdentifier) == [drawn.canonicalIdentifier])
    }

    /// Council round 3, 8: an item that left the overflow kept its synthetic window ID, so it still counted as
    /// listed only, and the cache signature left it out.
    @Test("An item listed from the table that draws again counts as drawn; one renamed by identity adoption is still listed")
    @MainActor
    func listedItemsAreKnownByWindowAndFrame() {
        // A store of its own: a real walk in another test writes the process's when it finishes (#448).
        TableListedIDs.$scoped.withValue(TableListedIDs()) {
            let overflowFrame = CGRect(x: 610, y: 0, width: 30, height: 24)
            let listed = MenuBarItem(
                tag: MenuBarItemTag(namespace: .string("com.microsoft.OneDrive"), title: "Item-1", instanceIndex: 0),
                windowID: 51, ownerPID: 44, sourcePID: 44, bounds: overflowFrame, title: "OneDrive", isOnScreen: true
            )
            Provider.tableListedWindowIDs.withLock { $0 = ([51: overflowFrame], []) }
            #expect(Provider.listedOnly(in: [listed]).listed == [listed.canonicalIdentifier])
            // Identity adoption gives it a saved title and keeps its window and frame.
            let adopted = PlaceholderIdentityAdoption.adopting([listed], savedTitles: ["com.microsoft.OneDrive": ["Personal"]]).items
            #expect(adopted.first?.tag.title == "Personal")
            #expect(Provider.listedOnly(in: adopted).listed == Set(adopted.map(\.canonicalIdentifier)))
            // Drawn again from the app's tree: the same synthetic window ID, at its place on the bar.
            let drawnAgain = MenuBarItem(tag: listed.tag, windowID: 51, ownerPID: 44, sourcePID: 44, bounds: CGRect(x: 1200, y: 0, width: 30, height: 24),
                                         title: "OneDrive", isOnScreen: true)
            #expect(Provider.listedOnly(in: [drawnAgain]).listed.isEmpty)
            #expect(RebrabMenuBarBackend().itemCacheSignature([drawnAgain]) == [drawnAgain.uniqueIdentifier])
            #expect(RebrabMenuBarBackend().itemCacheSignature([listed]) == [])
        }
    }
}
