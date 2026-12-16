//
//  RevealLockFoldedTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056 with #76's folded items (#108's settlement item 13, #76's item 10): Hidden's list in the Rebrab Bar and its
/// Settings preview, and Layout's out-of-room warning, follow the reveal lock with macOS's folded Visible items in them.
/// Ten minutes: a time limit counts the wait at the scratch store's gate, which a full run makes minutes long.
@MainActor
@Suite("Reveal lock with macOS's folded items", .serialized, .scratchDefaults, .timeLimit(.minutes(10)))
struct RevealLockFoldedTests {
    private let script = RevealLockScript()
    private let clock = RevealLockClock()
    private let defaults: UserDefaults
    private let appState = AppState()
    private let gate: RevealGate
    private let display = CGMainDisplayID()
    private let hidden = RevealGateTests.item("com.example.hid", "Hid")
    private let folded = RevealGateTests.item("com.example.folded", "Folded")

    init() throws {
        defaults = try RevealLockFixture.defaults()
        gate = RevealLockFixture.gate(script, clock, defaults, locking: [.hidden])
        appState.menuBarManager.sectionController = RecordingSectionController()
        appState.menuBarManager.revealGate = gate
        gate.attach(appState.menuBarManager)
        var cache = MenuBarItemCache(displayID: display)
        cache[.hidden] = [hidden]
        cache[.visible] = [folded]
        appState.itemManager.itemCache = cache
        RevealLockFixture.assign([hidden.uniqueIdentifier: .hidden, folded.uniqueIdentifier: .visible], in: defaults)
        appState.nativeOverflowPresence.refresh(displays: [display]) { _ in true }
        appState.nativeOverflowPresence.setFoldedForTesting([folded.canonicalIdentifier], on: display)
    }

    private func barItems() -> [MenuBarItem] {
        // The presence is given: a bare AppState's manager has no app until setup.
        ThawBarItems.items(in: .hidden, itemManager: appState.itemManager, menuBarManager: appState.menuBarManager, presence: appState.nativeOverflowPresence, on: display).all
    }

    private func previewItems() -> [MenuBarItem] {
        ThawBarPreview.items(in: .hidden, itemManager: appState.itemManager, appState: appState)
    }

    @Test("A locked Hidden lists neither its item nor a folded Visible one; a grant lists both, Hidden's first; a relock empties it", arguments: [true, false])
    func hiddenListFollowsTheLock(automatic: Bool) async {
        appState.settings.thawBar.useThawBarOnNativeOverflow = automatic
        #expect(barItems().isEmpty, "nothing while Hidden is locked, the folded Visible item included")
        #expect(previewItems().isEmpty)

        #expect(await gate.unlocking([.hidden], origin: .request))
        #expect(barItems() == [hidden, folded], "Hidden's own first, then macOS's folded Visible item")
        #expect(previewItems() == [hidden, folded])

        gate.relock()
        #expect(gate.isLocked(.hidden))
        #expect(barItems().isEmpty)
        #expect(previewItems().isEmpty)
    }

    @Test("Layout's out-of-room warning neither names nor moves an item behind the lock")
    func outOfRoomScreens() async {
        // Drawn in Visible's bucket but assigned to the locked Hidden, as an item can be while a reveal is pending.
        let screened = RevealGateTests.item("com.example.screened", "Screened")
        appState.itemManager.itemCache[.visible] = [folded, screened]
        RevealLockFixture.assign([hidden.uniqueIdentifier: .hidden, folded.uniqueIdentifier: .visible, screened.uniqueIdentifier: .hidden], in: defaults)
        let both: Set = [folded.canonicalIdentifier, screened.canonicalIdentifier]
        let visible = appState.itemManager.managedItems(for: .visible)

        #expect(OutOfRoomSync.names(true, visibleItems: visible, folded: both, appState: appState) == [folded.displayName])
        appState.nativeOverflowPresence.setFoldedForTesting([screened.canonicalIdentifier], on: display)
        #expect(OutOfRoomWarning.moveNotDrawnItemsToHidden(appState: appState) { _ in Issue.record("moved a screened item") } == nil)

        #expect(await gate.unlocking([.hidden], origin: .request))
        #expect(Set(OutOfRoomSync.names(true, visibleItems: visible, folded: both, appState: appState)) == [folded.displayName, screened.displayName])
    }
}
