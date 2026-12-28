//
//  RevealLockListsWorld.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// An app state whose gate locks Hidden and reads the saved layout record of its own scratch defaults, as the settings
/// process's gate does (MB-SEC-056; wringer 01#5, 06#1, 06#3, 02#2). Nothing is drawn and no window is made.
@MainActor
final class RevealLockListsWorld {
    let world = LayoutEditorWorld()
    let defaults: UserDefaults
    let gate: RevealGate
    let script = RevealLockScript()
    let clock = RevealLockClock()

    var appState: AppState {
        world.appState
    }

    init(locking sections: [MenuBarSectionName] = [.hidden]) throws {
        defaults = try RevealLockFixture.defaults()
        gate = RevealLockFixture.gate(script, clock, defaults, locking: sections)
        world.appState.menuBarManager.revealGate = gate
        gate.attach(world.appState.menuBarManager)
    }

    /// Saves the record and has the gate's lists read it again, as the settings process does on the app's word.
    func assign(_ assignment: [String: MenuBarSectionName]) {
        RevealLockFixture.assign(assignment, in: defaults)
        gate.noteSettingsChanged()
    }

    /// Saves the record, in the order given, then installs a live section controller on it, so the published listing
    /// buckets and orders items by it, as the app's does. A later move goes through the controller.
    @discardableResult
    func installLive(_ assignment: [(key: String, section: MenuBarSectionName)]) -> RebrabSectionController {
        var record = SectionLayoutRecord()
        for (key, section) in assignment {
            _ = record.setSection(section, identifier: key)
        }
        record.save(to: defaults)
        gate.noteSettingsChanged()
        let controller = RebrabSectionController(context: nil, hider: RevealLockListsNoopHider(), defaults: defaults, ownBundleIDs: [])
        appState.menuBarManager.sectionController = controller
        return controller
    }

    /// Names each item by its title: items owned by the test process all take its name otherwise.
    func name(_ items: [MenuBarItem]) {
        let names = Dictionary(items.map { ($0.uniqueIdentifier, $0.title ?? "") }, uniquingKeysWith: { first, _ in first })
        Defaults.set(names, forKey: .menuBarItemCustomNames)
    }

    /// A Layout bar for section over this app state, never put in a window. Keep the scroll view alive while using the container.
    func bar(
        _ section: MenuBarSectionName, selection: LayoutSelectionModel = LayoutSelectionModel { _ in }
    ) throws -> (LayoutBarScrollView, LayoutBarContainer) {
        let scrollView = LayoutBarScrollView(appState: appState, section: section, selection: selection)
        scrollView.translatesAutoresizingMaskIntoConstraints = true
        scrollView.frame = CGRect(x: 0, y: 0, width: 600, height: 48)
        let container = try #require(scrollView.documentView?.subviews.lazy.compactMap { $0 as? LayoutBarContainer }.first)
        container.rebuildViews()
        return (scrollView, container)
    }

    /// An item of app (its tag's namespace), which is what the lock's owner rule groups by.
    static func item(app: String, _ title: String) -> MenuBarItem {
        LayoutEditorWorld.item(MenuBarItemTag(namespace: .string("com.example.\(app)"), title: title, instanceIndex: 0))
    }
}

/// A hider that hides nothing, for a live section controller with no menu bar under it.
@MainActor
final class RevealLockListsNoopHider: SectionHiding {
    var unavailableReason: String?
    var isPerApp = false
    var perAppHidden: Set<String> = []
    var perAppUntracked: Set<String> = []
    var perAppChangedExternally: Set<String> = []

    func userWantsHidden(_: Set<String>) {
        // Hides nothing: no menu bar under it.
    }

    func apply(_ plan: HidingPlan, presenting _: Set<String>) async -> HidingApplyOutcome {
        .applied(plan)
    }
}
