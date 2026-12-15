//
//  DisplaysPreviewMirrorTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// #289: the Displays preview runs in the settings process, whose section controller is the inert stub. Its item manager is
/// never set up there (only the app's bootstrap does that), so `rulesController` is nil and the listing keeps the sections
/// the app's controller gave the mirrored cache at publication. Before the app's first cache arrives the preview says it is
/// waiting, not that a section is empty.
@MainActor
@Suite("The Displays preview in the settings process", .serialized)
struct DisplaysPreviewMirrorTests {
    /// Its own defaults store, so the app state's records never reach Rebrab's defaults or another test's (#217).
    private let suites = ScratchSuites(prefix: "DisplaysPreviewMirror")

    private static func tile(_ name: String, x: CGFloat, pid: pid_t) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.\(name)"), title: name.uppercased(), instanceIndex: 0),
            windowID: CGWindowID(x) + 1, ownerPID: pid, sourcePID: pid,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: name.uppercased(), isOnScreen: true
        )
    }

    private static let visible = tile("v", x: 100, pid: 401)
    private static let hidden = tile("h", x: 140, pid: 402)
    private static let alwaysHidden = tile("a", x: 180, pid: 403)

    /// A settings-process app state: built as `SettingsProcessApp` builds it, never launched, so its section controller is
    /// the inert stub and its item manager was never set up.
    private func settingsProcessAppState() -> AppState {
        AppState(defaultsStore: suites.store())
    }

    private func mirror(_ appState: AppState) -> SettingsItemsMirror {
        SettingsItemsMirror(appState: appState, pictureFile: nil) { _ in /* Nothing reported. */ }
    }

    private func preview(_ section: MenuBarSection.Name, _ appState: AppState) -> [String] {
        ThawBarPreview.items(in: section, itemManager: appState.itemManager, appState: appState).map(\.uniqueIdentifier)
    }

    @Test("Each mirrored item is previewed in the section the app published it in, though the controller here is inert")
    func mirroredSectionsStand() {
        let appState = settingsProcessAppState()
        #expect(appState.menuBarManager.sectionController is InertSectionController)
        var cache = MenuBarItemCache(displayID: nil)
        cache[.visible] = [Self.visible]
        cache[.hidden] = [Self.hidden]
        cache[.alwaysHidden] = [Self.alwaysHidden]
        mirror(appState).show(cache)
        #expect(preview(.hidden, appState) == [Self.hidden.uniqueIdentifier])
        #expect(preview(.alwaysHidden, appState) == [Self.alwaysHidden.uniqueIdentifier])
        #expect(preview(.visible, appState) == [Self.visible.uniqueIdentifier])
    }

    @Test("With Always Hidden off, the app publishes its items in Hidden, and the preview lists them there")
    func alwaysHiddenOffFoldsIntoHidden() {
        let appState = settingsProcessAppState()
        var cache = MenuBarItemCache(displayID: nil)
        cache[.visible] = [Self.visible]
        cache[.hidden] = [Self.hidden, Self.alwaysHidden]
        mirror(appState).show(cache)
        #expect(preview(.hidden, appState) == [Self.hidden.uniqueIdentifier, Self.alwaysHidden.uniqueIdentifier])
        #expect(preview(.alwaysHidden, appState).isEmpty)
    }

    @Test("Before the app's first item cache the preview says it is waiting; after it, an empty section says so", arguments: [
        MenuBarSection.Name.hidden, .alwaysHidden,
    ])
    func emptyMessage(section: MenuBarSection.Name) {
        let empty: String = section == .alwaysHidden
            ? "Nothing in Always Hidden to preview. Drag items into Always Hidden in Layout to see them here."
            : "Nothing in Hidden to preview. Drag items into Hidden in Layout to see them here."
        let mirror = mirror(settingsProcessAppState())
        #expect(ThawBarPreview.emptyMessage(for: section, mirror: mirror).key == "Waiting for Rebrab…", "nothing mirrored yet")
        mirror.show(MenuBarItemCache(displayID: nil))
        #expect(ThawBarPreview.emptyMessage(for: section, mirror: mirror).key == empty, "the app's cache came, with nothing there")
        mirror.show(MenuBarItemCache(displayID: nil))
        #expect(ThawBarPreview.emptyMessage(for: section, mirror: mirror).key == empty, "a later empty cache is still empty, not waiting")
        #expect(ThawBarPreview.emptyMessage(for: section, mirror: nil).key == empty, "in the app, which has no mirror, never waiting")
    }
}
