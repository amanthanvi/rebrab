//
//  ItemHintsSessionEndTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// HK-016: Item Hints, the keyboard way along the real bar, closes on sleep, the displays sleeping, a session switch and
/// the screen locking, the events the reveal lock relocks on (SystemSessionEnd), and none of them opens an item. The
/// panel is kept off the screen; each test posts on its own centers.
@MainActor
@Suite("Item hints end with the session", .serialized, .scratchDefaults)
struct ItemHintsSessionEndTests {
    private final class Opened {
        var items: [String] = []
    }

    private func makeHints() throws -> (hints: ItemHints, opened: Opened, workspace: NotificationCenter, distributed: NotificationCenter, list: [ItemHints.Hint]) {
        let workspace = NotificationCenter()
        let distributed = NotificationCenter()
        let opened = Opened()
        let hints = ItemHints(workspaceCenter: workspace, distributedCenter: distributed) { item, _ in
            opened.items.append(item.uniqueIdentifier)
        }
        let list = ["Wi-Fi", "Battery"].enumerated().map { index, title in
            ItemHints.Hint(letter: Array("as")[index], item: LayoutEditorWorld.item(title), bounds: CGRect(x: 40 + CGFloat(index) * 70, y: 0, width: 34, height: 24))
        }
        return (hints, opened, workspace, distributed, list)
    }

    private func screen() throws -> NSScreen {
        try #require(NSScreen.main ?? NSScreen.screens.first)
    }

    @Test("Each of sleep, the displays sleeping, a session switch and the screen locking closes the hints and opens nothing",
          arguments: SystemSessionEnd.workspaceNotifications.map(\.rawValue) + [SystemSessionEnd.screenLocked.rawValue])
    func eachEventCloses(name: String) throws {
        let (hints, opened, workspace, distributed, list) = try makeHints()
        hints.present(list, on: try screen(), ordersFront: false)
        #expect(hints.isShowing)
        let isLock = name == SystemSessionEnd.screenLocked.rawValue
        (isLock ? distributed : workspace).post(name: Notification.Name(name), object: nil)
        #expect(!hints.isShowing, "\(name) closes the hints")
        #expect(opened.items.isEmpty, "and opens nothing")
        // Once closed, nothing is listening: a second post opens nothing and puts nothing up.
        (isLock ? distributed : workspace).post(name: Notification.Name(name), object: nil)
        #expect(!hints.isShowing && opened.items.isEmpty)
    }

    @Test("The list is the reveal lock's: sleep, the displays sleeping, a session switch, and the screen locking")
    func theSharedList() {
        #expect(SystemSessionEnd.workspaceNotifications == [
            NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
        ])
        #expect(SystemSessionEnd.screenLocked.rawValue == "com.apple.screenIsLocked")
    }

    @Test("Return on a focused hint opens its item once, through the same opener, and closes the hints")
    func returnOpensOnce() throws {
        let (hints, opened, _, _, list) = try makeHints()
        hints.present(list, on: try screen(), ordersFront: false)
        let view = try #require(hints.hintViewForTesting)
        for code: UInt16 in [124, 36] {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code
            ))
            view.keyDown(with: event)
        }
        #expect(opened.items == [list[0].item.uniqueIdentifier])
        #expect(!hints.isShowing)
    }

    @Test("Closing the hints by hand stops listening too")
    func closeStopsListening() throws {
        let (hints, opened, workspace, _, list) = try makeHints()
        hints.present(list, on: try screen(), ordersFront: false)
        hints.close()
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(!hints.isShowing && opened.items.isEmpty)
    }
}
