//
//  LayoutBarRebuildTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// What a Layout bar asks macOS for as it rebuilds, which it does with every changed scan and every app that starts or
/// quits, and what its tiles still say afterwards.
@MainActor
@Suite("Layout bar rebuild", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct LayoutBarRebuildTests {
    private typealias World = LayoutEditorWorld

    private func bar(_ section: MenuBarSection.Name, _ appState: AppState) throws -> (LayoutBarScrollView, LayoutBarContainer) {
        let scrollView = LayoutBarScrollView(appState: appState, section: section)
        scrollView.translatesAutoresizingMaskIntoConstraints = true
        scrollView.frame = CGRect(x: 0, y: 0, width: 600, height: 48)
        let container = try #require(scrollView.documentView?.subviews.lazy.compactMap { $0 as? LayoutBarContainer }.first)
        return (scrollView, container)
    }

    private func tiles(_ container: LayoutBarContainer) -> [LayoutBarItemView] {
        container.arrangedViews.compactMap { $0 as? LayoutBarItemView }
    }

    private func item(app: String, _ title: String, tag: String? = nil, pid: pid_t = ProcessInfo.processInfo.processIdentifier) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.\(app)"), title: tag ?? title, instanceIndex: 0),
            windowID: 9100,
            ownerPID: pid,
            sourcePID: pid,
            bounds: CGRect(x: 0, y: 0, width: 24, height: 24),
            title: title,
            isOnScreen: true
        )
    }

    @Test("A bar with no stand-in slot never asks which apps are running", arguments: [MenuBarSection.Name.visible, .hidden, .alwaysHidden])
    func rebuildAsksForNoRunningApps(section: MenuBarSection.Name) throws {
        let items = [World.item("Alpha"), World.item("Beta")]
        let lists = try RevealLockListsWorld(locking: [])
        lists.appState.settings.layout.enableAlwaysHiddenSection = true
        // The saved layout decides which bar lists an item, not where it was seated.
        lists.installLive(items.map { ($0.uniqueIdentifier, section) })
        lists.world.seat(items, in: section)
        let (scrollView, container) = try bar(section, lists.appState)
        var reads = 0
        container.liveApplications = {
            reads += 1
            return []
        }
        for _ in 0 ..< 3 { container.rebuildViews() }
        #expect(tiles(container).count == 2)
        #expect(reads == 0, "each read is a LaunchServices call per running app")
        withExtendedLifetime(scrollView) {}
    }

    @Test("A tile's name is worked out when VoiceOver asks, so a rename shows at once, as in the tooltip")
    func nameFollowsRenameWithoutRebuild() throws {
        let world = World()
        var alpha = World.item("Alpha")
        world.seat([alpha], in: .visible)
        let (scrollView, container) = try bar(.visible, world.appState)
        container.rebuildViews()
        let tile = try #require(tiles(container).first)
        let automatic = alpha.displayName
        #expect(tile.accessibilityLabel() == automatic)

        alpha.customName = "Renamed"
        #expect(tile.accessibilityLabel() == "Renamed")
        #expect(tile.tooltipText == "Renamed")
        container.rebuildViews()
        #expect(tile.accessibilityLabel() == "Renamed")

        alpha.customName = nil
        #expect(tile.accessibilityLabel() == automatic)
        withExtendedLifetime(scrollView) {}
    }

    /// The memo in MenuBarItemDisplayName keeps a name by the item's identifier and process, so it would keep both of these.
    @Test("A rebuild names a tile from its item as it is now: a new title, and an app that has quit")
    func nameFollowsItsItem() throws {
        let world = World()
        let tag = "com.example.module"
        func module(_ title: String) -> MenuBarItem {
            MenuBarItem(
                tag: MenuBarItemTag(namespace: .menuBarAgent, title: tag, instanceIndex: 0),
                windowID: 9200, ownerPID: 1, sourcePID: nil,
                bounds: CGRect(x: 0, y: 0, width: 24, height: 24), title: title, isOnScreen: true
            )
        }
        MenuBarItemDisplayName.clear()
        defer { MenuBarItemDisplayName.clear() }
        let view = LayoutBarItemView(appState: world.appState, item: module("First Title"))
        let first = MenuBarItemDisplayName.displayName(for: module("First Title"))
        #expect(view.accessibilityLabel() == first)
        view.adopt(item: module("Second Title"), appState: world.appState)
        #expect(view.accessibilityLabel() == module("Second Title").displayName)
        #expect(view.accessibilityLabel() != first)

        let running = item(app: "Quits", "Status")
        view.adopt(item: running, appState: world.appState)
        #expect(view.accessibilityLabel() == NSRunningApplication.current.localizedName)
        let gone = item(app: "Quits", "Status", pid: 999_995)
        view.adopt(item: gone, appState: world.appState)
        #expect(view.accessibilityLabel() == gone.displayName)
    }

    @Test("A folder's tile stops naming a member the moment it is locked, before the bar rebuilds")
    func folderNameFollowsTheLock() throws {
        let alpha = RevealLockListsWorld.item(app: "Alpha", "Alpha"), beta = RevealLockListsWorld.item(app: "Beta", "Beta")
        let lists = try RevealLockListsWorld()
        lists.name([alpha, beta])
        lists.world.seat([alpha, beta], in: .visible)
        lists.assign([:])
        let group = try #require(lists.appState.itemGroupManager.createGroup(name: nil, items: [alpha, beta]))
        let folder = World.item(MenuBarItemTag(namespace: .thaw, title: GroupFolders.autosaveName(for: group.id), instanceIndex: 0))
        let tile = LayoutBarItemView(appState: lists.appState, item: folder)
        #expect(tile.accessibilityLabel() == ListFormatter.localizedString(byJoining: ["Alpha", "Beta"]))

        lists.assign([alpha.uniqueIdentifier: .hidden])
        #expect(tile.accessibilityLabel() == "Beta")
        #expect(tile.tooltipText == "Beta")
        lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
        #expect(tile.accessibilityLabel() == ListFormatter.localizedString(byJoining: ["Alpha", "Beta"]))
    }

    @Test("Only the item its own app hides is dimmed and explained, though another app has the same name")
    func splitAppIsMarkedAmongApps() throws {
        // Every item here belongs to the test process, so both apps have its name; their identifiers differ.
        let split = item(app: "Split", "Shown"), sibling = item(app: "Split", "Buried")
        let same = item(app: "SameName", "Shown"), lone = item(app: "Lone", "Lone")
        #expect(split.displayName == same.displayName)
        let lists = try RevealLockListsWorld(locking: [])
        lists.installLive([(sibling.uniqueIdentifier, .hidden)])
        lists.world.seat([split, same, lone], in: .visible)
        lists.world.seat([sibling], in: .hidden)
        let (scrollView, container) = try bar(.visible, lists.appState)
        container.rebuildViews()

        let shown = tiles(container)
        #expect(Set(shown.map(\.item.uniqueIdentifier)) == Set([split, same, lone].map(\.uniqueIdentifier)))
        for tile in shown {
            let whole = lists.appState.itemManager.appWideOverride(for: tile.item, appState: lists.appState)
            let isSplit = tile.item.uniqueIdentifier == split.uniqueIdentifier
            #expect(whole == (isSplit ? .hiddenWithApp(.hidden) : nil))
            #expect(tile.appWideOverride == whole)
            #expect(tile.alphaValue == (isSplit ? 0.4 : 1))
            #expect(tile.accessibilityHelp() == whole?.tooltip(itemName: tile.item.displayName))
        }
        withExtendedLifetime(scrollView) {}
    }
}
