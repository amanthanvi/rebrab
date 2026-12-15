//
//  LayoutTileMenuScopeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import Testing
@testable import Thaw
import ThawUI

/// MB-SEC-056, wringer 06#8: a Layout tile's menu runs each chosen action in the tile's host, and nothing else. The menu
/// tracks in a nested run loop where timers, other events and tasks run too, so `RevealLockPresentationScope.track`
/// binds the host inside each item's action and tracks with none, even under a tile key that bound one. The menu is
/// never shown: a stub stands in for `popUp` and chooses items as AppKit does (B-W).
@MainActor
@Suite("A Layout tile's menu runs its actions in the tile's host, and tracks in none", .timeLimit(.minutes(1)))
struct LayoutTileMenuScopeTests {
    /// What AppKit does when the person chooses item: validate it, then send its action to its target.
    private func choose(_ item: NSMenuItem) -> Bool {
        guard (item.target as? NSMenuItemValidation)?.validateMenuItem(item) ?? true, let action = item.action else { return false }
        return NSApp.sendAction(action, to: item.target, from: item)
    }

    @Test("Each chosen action, a submenu's too, runs in the host; the tracking, and a task started during it, run in none")
    func actionsCarryTheHostAndTrackingDoesNot() async throws {
        let host = UUID()
        let keyHost = UUID()
        var ranIn: [String: UUID?] = [:]
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: "Rename…") { ranIn["top"] = RevealLockPresentationScope.activeID })
        let submenu = NSMenu()
        submenu.addItem(ClosureMenuItem(title: "Hidden") { ranIn["submenu"] = RevealLockPresentationScope.activeID })
        let moveTo = NSMenuItem(title: "Move to", action: nil, keyEquivalent: "")
        moveTo.submenu = submenu
        menu.addItem(moveTo)
        let moveToAction = moveTo.action
        let moveToTarget = moveTo.target
        menu.addItem(ClosureMenuItem(title: "Unavailable", isEnabled: false) { ranIn["off"] = RevealLockPresentationScope.activeID })

        var trackedIn: UUID?? = .none
        var startedDuringTracking: Task<UUID?, Never>?
        var chosen: [Bool] = []
        // A tile key that bound its host shows the menu, as LayoutBarKeyboard's keyDown does.
        RevealLockPresentationScope.$activeID.withValue(keyHost) {
            RevealLockPresentationScope.track(menu, for: host) { shown in
                trackedIn = .some(RevealLockPresentationScope.activeID)
                startedDuringTracking = Task { RevealLockPresentationScope.activeID }
                chosen = [choose(shown.items[0]), choose(submenu.items[0]), choose(shown.items[2])]
            }
        }

        #expect(trackedIn == .some(nil), "the menu tracks in no host, not the tile key's")
        #expect(await startedDuringTracking?.value == .some(nil), "a task started while the menu tracks carries no host")
        #expect(ranIn["top"] == .some(host), "a chosen item runs in the tile's host")
        #expect(ranIn["submenu"] == .some(host), "and a submenu's item too")
        #expect(chosen == [true, true, false], "an item that was off stays off")
        #expect(ranIn["off"] == nil)
        #expect(moveTo.action == moveToAction && moveTo.target === moveToTarget, "an item that holds a submenu keeps AppKit's own action")
        #expect(RevealLockPresentationScope.activeID == nil)
    }

    @Test("An action AppKit sends after popUp returns still runs in the host: the menu keeps its stand-ins")
    func actionAfterTrackingRunsInTheHost() {
        let host = UUID()
        var ranIn: UUID?? = .none
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: "Rename…") { ranIn = .some(RevealLockPresentationScope.activeID) })
        // Tracking ends without a choice; anything the tracking made and let go is gone before the late action.
        autoreleasepool {
            RevealLockPresentationScope.track(menu, for: host) { _ in /* The person chooses after the menu closes. */ }
        }

        #expect(choose(menu.items[0]), "the item still reaches its own action")
        #expect(ranIn == .some(host), "and runs it in the tile's host")
    }

    @Test("Without a host, the chosen action runs in none")
    func noHostRunsInNone() throws {
        var ranIn: UUID?? = .none
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: "Rename…") { ranIn = .some(RevealLockPresentationScope.activeID) })
        RevealLockPresentationScope.$activeID.withValue(UUID()) {
            RevealLockPresentationScope.track(menu, for: nil) { shown in _ = choose(shown.items[0]) }
        }
        #expect(ranIn == .some(nil))
    }
}
