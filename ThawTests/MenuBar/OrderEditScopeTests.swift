//
//  OrderEditScopeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

private func barItem(_ bundle: String, _ title: String, pid: pid_t = 200) -> MenuBarItem {
    MenuBarItem(
        tag: MenuBarItemTag(namespace: .string(bundle), title: title, instanceIndex: 0),
        windowID: 7, ownerPID: pid, sourcePID: pid, bounds: CGRect(x: 1000, y: 0, width: 24, height: 24),
        title: title, isOnScreen: true
    )
}

/// Records what each step of an edit ran as.
@MainActor
private final class Steps {
    var seen: [(step: String, explicit: Bool, moved: Set<String>, apple: AppleScope?)] = []

    func note(_ step: String) {
        seen.append((step, ExplicitLayoutEdit.isActive, EditScope.moved, ProfileOrderScope.apple))
    }
}

// MARK: - The pending Visible apply (S4)

@MainActor
@Suite("The pending authored-order apply")
struct AuthoredOrderApplySlotTests {
    @Test("An explicit request's apply runs as the edit, carrying what it moved; an automatic one doesn't")
    func carriesTheEdit() async {
        let slot = AuthoredOrderApplySlot()
        let steps = Steps()
        let explicit = ExplicitLayoutEdit.perform {
            EditScope.carrying(["com.a:A"]) { slot.start(explicit: true) { steps.note("explicit") } }
        }
        await explicit.value
        slot.finish()
        await slot.start(explicit: false) { steps.note("automatic") }.value
        #expect(steps.seen.map(\.step) == ["explicit", "automatic"])
        #expect(steps.seen[0].explicit && steps.seen[0].moved == ["com.a:A"])
        #expect(!steps.seen[1].explicit && steps.seen[1].moved.isEmpty)
    }

    @Test("An automatic request never replaces a pending explicit apply; an explicit one does, keeping what both moved")
    func explicitIsNeverReplacedByAutomatic() async {
        let slot = AuthoredOrderApplySlot()
        let steps = Steps()
        EditScope.carrying(["com.a:A"]) { _ = slot.start(explicit: true) { try? await Task.sleep(for: .seconds(5)) } }
        #expect(!slot.mayReplace(explicit: false), "an arrival restore or the New Items slot waits")
        #expect(slot.mayReplace(explicit: true))
        let next = EditScope.carrying(["com.b:B"]) { slot.start(explicit: true) { steps.note("second") } }
        await next.value
        #expect(steps.seen.first?.moved == ["com.a:A", "com.b:B"])
        slot.finish()
        #expect(slot.mayReplace(explicit: false))
    }
}

// MARK: - A profile switch (S4, S12)

/// Each test's manager writes a store of its own (the saved order, the failure ledger), so the suite doesn't hold the
/// scratch gate (#217).
@MainActor
@Suite("A profile switch runs as the user's edit")
struct ProfileEditWiringTests {
    /// A store of each test's own for its manager, so what it saves never reaches Rebrab's defaults or another
    /// test's (#217).
    private let suites = ScratchSuites(prefix: "ProfileEditWiring")

    @Test("Each step of a profile switch runs explicit, with its moved items and Apple keys")
    func stepsRunAsTheEdit() async {
        let wifi = AppleScope(owned: ["module:WiFi"], listed: ["module:WiFi"])
        let edit = ProfileEdit(moved: ["com.a:A"], apple: wifi)
        let steps = Steps()
        await edit.apply(
            concealed: ProfileEdit.concealedSections(in: ["visible": ["com.a:A"], "hidden": ["com.h:H"]]),
            commit: { steps.note("commit") },
            applyVisible: { steps.note("visible") },
            writeConcealed: { steps.note("write \($0.rawValue)") }
        )
        #expect(steps.seen.map(\.step) == ["commit", "visible", "write hidden"])
        #expect(steps.seen.allSatisfy { $0.explicit && $0.moved == ["com.a:A"] && $0.apple == wifi })
        #expect(!ExplicitLayoutEdit.isActive && EditScope.moved.isEmpty && ProfileOrderScope.apple == nil)
    }

    @Test("The swap's converging apply, started in the swap's task, is part of the same edit")
    func swapTaskCarriesTheEdit() async {
        let edit = ProfileEdit(moved: ["com.a:A"], apple: AppleScope(owned: [], listed: []))
        let steps = Steps()
        let slot = AuthoredOrderApplySlot()
        await edit.task {
            steps.note("swap")
            // What scheduleSectionOrderApply does inside the swap's task.
            await slot.start(explicit: ExplicitLayoutEdit.isActive) { steps.note("converge") }.value
        }.value
        #expect(steps.seen.map(\.step) == ["swap", "converge"])
        #expect(steps.seen.allSatisfy { $0.explicit && $0.moved == ["com.a:A"] && $0.apple == edit.apple })
    }

    @Test("applyProfileAsUserEdit commits explicit, inside the edit it runs in (the swap's)")
    func applyProfileAsUserEditCommitsExplicit() async {
        let defaults = suites.store()
        let manager = MenuBarItemManager(barSettling: BarSettling(), defaultsStore: defaults)
        let controller = RecordingSectionController()
        // A switch the user makes while a swap's edit runs: the commit carries the swap's items and Apple keys.
        await ProfileEdit(moved: ["com.a:A"], apple: AppleScope(owned: ["module:WiFi"], listed: ["module:WiFi"])).run {
            _ = await manager.applyProfileAsUserEdit(
                itemSectionMap: ["com.a:A": "visible"],
                itemOrder: ["visible": ["com.a:A"]],
                controller: controller,
                override: nil,
                groups: .leave,
                permit: TestWritePermit.make()
            )
        }
        let commit = controller.commitScopes.last
        #expect(commit?.explicit == true)
        #expect(commit?.moved.contains("com.a:A") == true)
        #expect(commit?.apple?.listed.contains("module:WiFi") == true)
    }

    /// Council round 4 on #33, 2: Rebuild's edit (LayoutBackups.rebuildEdit) is the one the apply commits, worked out
    /// once, with nothing of a surrounding edit unioned in.
    @Test("applyProfileAsUserEdit commits an override's edit as it is, inside a surrounding edit")
    func applyProfileAsUserEditCommitsTheOverride() async {
        let defaults = suites.store()
        let manager = MenuBarItemManager(barSettling: BarSettling(), defaultsStore: defaults)
        let controller = RecordingSectionController()
        let rebuilt = ProfileEdit(moved: ["com.b:B"], apple: AppleScope(owned: ["module:WiFi"], listed: []))
        await ProfileEdit(moved: ["com.a:A"], apple: AppleScope(owned: ["module:WiFi"], listed: ["module:WiFi"])).run {
            _ = await manager.applyProfileAsUserEdit(
                itemSectionMap: ["com.b:B": "visible"],
                itemOrder: ["visible": ["com.b:B"]],
                controller: controller,
                override: rebuilt,
                groups: .leave,
                permit: TestWritePermit.make()
            )
        }
        let commit = controller.commitScopes.first
        #expect(commit?.explicit == true)
        #expect(commit?.moved == rebuilt.moved, "nothing of the surrounding edit's moved items")
        #expect(commit?.apple?.listed.isEmpty == true, "nothing of the surrounding edit's Apple items")
        #expect(controller.sectionItemOrder[.visible] == ["com.b:B"])
    }

    /// Council round 5 on #33, 3 and 5: the override is called once, when the apply holds the lane, and its layout
    /// (edit, pins and record) is the one the apply goes on with; nil refuses the apply.
    @Test("An apply in the lane goes on with its override's layout, worked out once, and none when the override has none")
    func theLayoutInTheLane() {
        let requested = ProfileEdit.InLane(edit: nil, pinnedHidden: ["a"], pinnedAlwaysHidden: [], itemSectionMap: [:], itemOrder: ["visible": ["com.a:A"]])
        #expect(ProfileEdit.InLane.resolve(nil, requested: requested)?.itemOrder == requested.itemOrder)
        let calls = Counter()
        let newer = ProfileEdit.InLane(
            edit: ProfileEdit(moved: [], apple: AppleScope(owned: [], listed: [])), pinnedHidden: ["b"], pinnedAlwaysHidden: ["c"],
            itemSectionMap: [:], itemOrder: ["visible": ["com.b:B"]]
        )
        let resolved = ProfileEdit.InLane.resolve({ calls.value += 1; return newer }, requested: requested)
        #expect(calls.value == 1)
        #expect(resolved?.pinnedHidden == ["b"] && resolved?.itemOrder == newer.itemOrder && resolved?.edit != nil)
        #expect(ProfileEdit.InLane.resolve({ nil }, requested: requested) == nil, "an override that can't read the bar refuses")
    }

    @MainActor
    private final class Counter {
        var value = 0
    }

    @Test("A profile's Apple scope comes from the items: every Apple-owned live item's key, and the listed ones")
    func profileAppleScope() {
        let wifi = barItem("com.apple.MenuBarAgent", "WiFi"), user = barItem("com.example.a", "A")
        // An Apple app outside /Applications is keyed by its executable name, not by com.apple.
        let input = barItem("com.apple.TextInputMenuAgent", "Item-0"), clock = barItem("com.apple.MenuBarAgent", "Clock")
        let keys: [String: String] = [
            wifi.uniqueIdentifier: "module:WiFi", user.uniqueIdentifier: "status:com.example.a::A",
            input.uniqueIdentifier: "status:TextInputMenuAgent::Item-0", clock.uniqueIdentifier: "module:Clock",
        ]
        let listed: Set = [wifi.uniqueIdentifier, user.uniqueIdentifier]
        let scope = ProfileEdit.appleScope(listed: listed, items: [wifi, user, input, clock]) { keys[$0.uniqueIdentifier] }
        #expect(scope.owned == ["module:WiFi", "status:TextInputMenuAgent::Item-0", "module:Clock"])
        #expect(scope.listed == ["module:WiFi"])
        // The input menu's key has no com.apple in it, yet the switch leaves it alone: the profile doesn't list it.
        #expect(!OrderWriteOrigin.mayWrite("status:TextInputMenuAgent::Item-0", isExplicit: true, ownLocation: "com.rebrab", apple: scope))
        #expect(OrderWriteOrigin.mayWrite("module:WiFi", isExplicit: true, ownLocation: "com.rebrab", apple: scope))
        #expect(OrderWriteOrigin.mayWrite("status:com.example.a::A", isExplicit: true, ownLocation: "com.rebrab", apple: scope))
    }
}

// MARK: - Rules (S7, S10, S11, S5)

@MainActor
@Suite("Review rules under Rebrab's controller")
struct ReviewRuleTests {
    @Test("Apple-owned is decided from the item, and from the key's shape when only the key is known")
    func appleOwned() {
        #expect(OrderWriteOrigin.isAppleOwned(barItem("com.apple.TextInputMenuAgent", "Item-0")))
        #expect(OrderWriteOrigin.isAppleOwned(barItem("com.apple.MenuBarAgent", "Clock")))
        #expect(!OrderWriteOrigin.isAppleOwned(barItem("com.example.a", "A")))
        #expect(OrderWriteOrigin.isAppleOwned(ItemKey("module:Clock")))
        #expect(OrderWriteOrigin.isAppleOwned(ItemKey("status:com.apple.siri::Item-0")))
        #expect(!OrderWriteOrigin.isAppleOwned(ItemKey("status:Rebrab::Thaw.ControlItem.Visible")))
        #expect(OrderWriteOrigin.mayWrite("status:TextInputMenuAgent::Item-0", isExplicit: true, ownLocation: "com.rebrab"), "a Layout edit writes any")
    }

    @Test("Rebrab's own location follows ItemLocation's rule on the standardized path")
    func ownLocationStandardized() {
        let own = { MechanismPositionStore.ownLocation(bundleID: "com.example.rebrab", bundlePath: $0, executableName: "Rebrab") }
        #expect(own("/Applications/../Applications/Rebrab.app") == "com.example.rebrab")
        #expect(own("/Applications//Rebrab.app") == "com.example.rebrab")
        #expect(own("/Users/me/Applications/Rebrab.app") == "Rebrab")
    }

    @Test("An automatic pass plans with Rebrab's own items only; an explicit edit with any")
    func planOwnOnly() {
        let own = barItem("com.example.rebrab", "Thaw.ControlItem.Visible", pid: 42)
        let user = barItem("com.example.a", "A", pid: 200)
        #expect(OrderWriteOrigin.mayPlan(own, isExplicit: false, ownPID: 42))
        #expect(!OrderWriteOrigin.mayPlan(user, isExplicit: false, ownPID: 42))
        #expect(OrderWriteOrigin.mayPlan(user, isExplicit: true, ownPID: 42))
    }

    @Test("No ThawHUD. call is left in the app: every HUD is RebrabHUD")
    func noThawHUDLeft() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Thaw")
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var offenders: [String] = []
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            if text.contains("ThawHUD.") { offenders.append(url.lastPathComponent) }
        }
        #expect(offenders.isEmpty, "\(offenders)")
    }
}

// MARK: - The bar and the store (S6, S8, S9)

@MainActor
@Suite("Bar reads that fail closed", .serialized)
struct FailClosedReadTests {
    private struct NoBar: BarReading {
        struct Unreadable: Error {}
        func snapshot() throws -> MenuBarSnapshot { throw Unreadable() }
        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot { throw Unreadable() }
    }

    @Test("Without a bar read every item counts as overflowed: only what the user moved is writable")
    func overflowFailsClosed() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "FailClosedReadTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let table = ["module:Clock": 0.0, "status:com.example.a::A": 100]
        let preferences = InMemoryPreferences([
            .menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(table.mapValues(PlistValue.real))],
        ])
        let control = MenuBarController(
            stateDirectory: directory, preferences: preferences, home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: NoBar(), requiresGrants: false
        )
        let store = MechanismPositionStore(mechanism: MenuBarMechanism(testing: control))
        let a = barItem("com.example.a", "A")
        let positions = try #require(store.readTable())
        #expect(store.overflowedIdentifiers(among: [a], in: positions, peers: [a]) == [a.uniqueIdentifier])
    }

    @Test("Rebrab's icon is recognised by its identifier, on the snapshot's own bar")
    func ownIconByIdentifier() {
        let icon = DrawnItem(kind: .statusItem, frame: CGRect(x: 1200, y: 0, width: 33, height: 24), ownerPID: 42, identifier: "Thaw.ControlItem.Visible")
        let divider = DrawnItem(kind: .statusItem, frame: CGRect(x: 1100, y: 0, width: 33, height: 24), ownerPID: 42, identifier: "Thaw.ControlItem.Hidden")
        #expect(MechanismPositionStore.isOwnIcon(icon, pid: 42))
        #expect(!MechanismPositionStore.isOwnIcon(divider, pid: 42), "a divider of its own is not the icon")
        #expect(!MechanismPositionStore.isOwnIcon(icon, pid: 43))
        let other = DrawnItem(kind: .overflowIndicator, frame: CGRect(x: 2900, y: 0, width: 18, height: 24), ownerPID: 1)
        let snapshot = MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [icon, divider, other])
        #expect(MechanismPositionStore.barItems(of: snapshot).count == 2, "an item off this display's bar is left out")
        #expect(MechanismPositionStore.overflowEdge(of: snapshot) == nil)
    }

    @Test("An unreadable order table at baseline proves no icon new; the baseline is taken once it reads")
    func unreadableBaselinePlacesNothing() {
        #expect(NewIconArrivals.baselineKeys(readable: false, keys: ["status:a::A"]) == nil)
        #expect(NewIconArrivals.baselineKeys(readable: true, keys: []) == nil)
        #expect(NewIconArrivals.baselineKeys(readable: true, keys: ["status:a::A"]) == ["status:a::A"])
        let late = NewIconArrivals.Placement(identifier: "com.example.late:Item-0", section: .hidden, isNewApp: true)
        let unread = NewIconArrivals.dropPreexisting([late], keysAtBaseline: nil) { _, _ in false }
        #expect(unread.new.isEmpty && unread.preexisting == [late.identifier])
        let read = NewIconArrivals.dropPreexisting([late], keysAtBaseline: ["status:x::X"]) { _, _ in false }
        #expect(read.new.map(\.identifier) == [late.identifier])
    }
}

// MARK: - The items a Layout step moved (S1)

/// On a scratch store: its AppState writes Defaults (the hidden sidebar panes).
@MainActor
@Suite("A Layout step names what it moved", .serialized, .scratchDefaults)
struct LayoutStepMovedTests {
    @Test("A left step next to an overflowed neighbour moves only the stepped item; so do the reverse step and the undo")
    func keyboardStepNamesTheItem() {
        let appState = AppState()
        let controller = RecordingSectionController()
        appState.menuBarManager.sectionController = controller
        let neighbour = barItem("com.user.n", "N"), stepped = barItem("com.gate.x", "X")
        let undo = UndoManager()
        undo.groupsByEvent = false
        let onlyX = Set(OverflowOrderPolicy.canonical([stepped]))
        // ⌥← steps X past N, the way the keyboard handler names the focused item.
        undo.beginUndoGrouping()
        LayoutBarKeyboard.applySectionOrder([stepped, neighbour], previousOrder: [neighbour, stepped], moved: [stepped], section: .visible, appState: appState, undoManager: undo, actionName: "Move X")
        undo.endUndoGrouping()
        #expect(controller.commitScopes.last?.explicit == true)
        #expect(controller.commitScopes.last?.moved == onlyX)
        // ⌥→ back.
        undo.beginUndoGrouping()
        LayoutBarKeyboard.applySectionOrder([neighbour, stepped], previousOrder: [stepped, neighbour], moved: [stepped], section: .visible, appState: appState, undoManager: undo, actionName: "Move X")
        undo.endUndoGrouping()
        #expect(controller.commitScopes.last?.moved == onlyX)
        // Undo moves X back, and names X too.
        undo.undo()
        #expect(controller.commitScopes.last?.moved == onlyX)
        // Unnamed, the same step would move neither.
        #expect(OverflowOrderPolicy.paneMoved(previous: ["n", "x"], order: ["x", "n"], reassigned: []).isEmpty)
    }

    @Test("A reorder undo registered for a drop names the dropped item")
    func reorderUndoNamesTheItem() {
        let appState = AppState()
        let controller = RecordingSectionController()
        appState.menuBarManager.sectionController = controller
        let neighbour = barItem("com.user.n", "N"), dropped = barItem("com.gate.x", "X")
        appState.layoutUndo.groupsByEvent = false
        appState.layoutUndo.beginUndoGrouping()
        LayoutReorderUndo.register([dropped, neighbour], previous: [neighbour, dropped], of: dropped, section: .visible, appState: appState)
        appState.layoutUndo.endUndoGrouping()
        appState.layoutUndo.undo()
        #expect(controller.commitScopes.last?.moved == Set(OverflowOrderPolicy.canonical([dropped])))
    }
}
