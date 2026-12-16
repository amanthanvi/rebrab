//
//  FolderPanelRevealLockTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 06#10: the Rebrab Bar's folder panel lists Hidden's items, yet isn't Hidden's presentation. A relock
/// closes it while a member is behind a lock, and a press from it closes the folder, not Hidden. Both decisions are pure
/// and witnessed with no panel. One check of the press's and the relock's calls keeps a real panel, the hold suites'
/// `OffScreenBar`, off every screen: only it shows that `closeBeforePress` and `hideLockedPresentations` act on the
/// decisions. Nothing takes the keys.
@MainActor
@Suite("Reveal lock: the Rebrab Bar's folder panel", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct FolderPanelRevealLockTests {
    @Test("A folder's click and its pop-up anchor agree on mirrored and stacked displays")
    func mirroredAnchor() {
        let main = CGRect(x: 0, y: 0, width: 1500, height: 900)
        let other = CGRect(x: -400, y: -1200, width: 1800, height: 1200)
        let icon = CGRect(x: 1300, y: 4, width: 24, height: 20)
        #expect(ThawBarPanel.iconAnchor(icon, on: main, displays: [main, other]) == icon)
        let copy = ThawBarPanel.iconAnchor(icon, on: other, displays: [main, other])
        #expect(copy == CGRect(x: 1200, y: -1196, width: 24, height: 20))
        #expect(ThawBarPanel.iconAnchor(CGRect(x: -1, y: 3, width: 24, height: 20), on: other, displays: [main, other]) == nil)
        #expect(ThawBarPanel.iconAnchor(icon, on: other, displays: [main]) == nil)
        #expect(ThawBarPanel.iconAnchor(icon.offsetBy(dx: 0, dy: 300), on: other, displays: [main, other]) == nil)
    }

    @Test("A current folder tile opens its own members and never posts an item click")
    func folderOpensFromBar() throws {
        let lists = try RevealLockListsWorld()
        let first = RevealLockListsWorld.item(app: "Alpha", "Alpha")
        let second = RevealLockListsWorld.item(app: "Beta", "Beta")
        lists.name([first, second])
        lists.world.seat([first, second], in: .hidden)
        lists.assign([first.uniqueIdentifier: .hidden, second.uniqueIdentifier: .hidden])
        let app = lists.appState
        let group = try #require(app.itemGroupManager.createGroup(name: "Work", items: [first, second]))
        try #require(app.groupFolders.appState == nil, "The fixture must never install a real status item")
        app.groupFolders.markFolder(group.id, true)
        defer { app.groupFolders.markFolder(group.id, false) }
        app.groupFolders.setStyle(.init(text: "WK"), for: group.id)
        let folder = LayoutEditorWorld.item(MenuBarItemTag(namespace: .thaw, title: GroupFolders.autosaveName(for: group.id)))
        #expect(ThawBarItems.currentFolderNames(in: app).contains(folder.tag.title))
        #expect(ThawBarItems.folderImage(for: folder, appState: app)?.accessibilityDescription == "WK")
        let panel = try OffScreenBar.install(in: app)
        defer { OffScreenBar.remove(panel) }
        let screen = try #require(NSScreen.main)
        try #require(ThawBarItems.openFolder(folder, appState: app, on: screen))
        #expect(panel.isVisible && panel.presentation == .folder)
        #expect(panel.folderMemberIdentifiers == group.memberIdentifiers)
        panel.close()
        app.groupFolders.markFolder(group.id, false)
        #expect(!ThawBarItems.currentFolderNames(in: app).contains(folder.tag.title))
        #expect(ThawBarItems.folderImage(for: folder, appState: app) == nil)
        #expect(!ThawBarItems.openFolder(folder, appState: app, on: screen))
        #expect(!panel.isVisible)
    }

    @Test("A relock closes the panel only as a folder up with a member behind a lock")
    func relockDecision() {
        let screened: (String) -> Bool = { $0 == "locked" }
        #expect(RevealGate.closesFolder(.folder, isVisible: true, members: ["open", "locked"], isScreened: screened))
        #expect(!RevealGate.closesFolder(.folder, isVisible: true, members: ["open"], isScreened: screened), "nothing it lists is locked")
        #expect(!RevealGate.closesFolder(.folder, isVisible: true, members: nil, isScreened: screened), "members not set yet: adoption")
        #expect(!RevealGate.closesFolder(.folder, isVisible: false, members: ["locked"], isScreened: screened), "not up")
        #expect(!RevealGate.closesFolder(.section, isVisible: true, members: ["locked"], isScreened: screened), "a section's own rule")
    }

    @Test("A press, by pointer, keyboard or Accessibility, closes a folder that's up and hides a section otherwise")
    func pressDecision() {
        #expect(ThawBarItemView.pressClosesFolder(.folder, isVisible: true))
        #expect(!ThawBarItemView.pressClosesFolder(.folder, isVisible: false))
        #expect(!ThawBarItemView.pressClosesFolder(.section, isVisible: true))
    }

    @Test("A press closes a real folder panel and ends no grant; a relock closes it with a member behind Always Hidden's lock")
    func pressAndRelockCloseARealFolder() throws {
        let lists = try RevealLockListsWorld(locking: [.alwaysHidden])
        let member = "com.example.Pal:Pal"
        lists.assign([member: .alwaysHidden])
        let panel = try OffScreenBar.install(in: lists.appState)
        defer { OffScreenBar.remove(panel) }
        let screen = try #require(NSScreen.main)
        try #require(panel.show(section: .hidden, on: screen, presentation: .folder, folderMembers: [member]))
        lists.gate.installSectionGrants(lists.gate.grant(), for: [.alwaysHidden])
        let hidden: MenuBarSection = try #require(lists.appState.menuBarManager.section(withName: .hidden))
        ThawBarItemView.closeBeforePress(panel: panel, section: hidden)
        #expect(!panel.isVisible && !lists.gate.isLocked(.alwaysHidden), "a press closes the folder, not Hidden, and ends no grant")

        try #require(panel.show(section: .hidden, on: screen, presentation: .folder, folderMembers: [member]))
        lists.gate.relockAndHide(because: "a test relocks")
        #expect(!panel.isVisible)
    }
}
