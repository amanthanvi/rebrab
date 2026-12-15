//
//  OwnerlessOrderWriteTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// #262, item 6: no write that keeps the saved order takes an ownerless snapshot (#231). The concealed order write leaves
/// it out of what it pairs with table keys, so its entry keeps its value. The saved-order mirror and a profile capture
/// leave it out too, except a host's item listed with no process (#283): a hidden module is never walked, so after a host
/// restart or a reboot that copy is all that names it, and the mirror, a profile capture and a backup keep its section.
/// The concealed order write still leaves it out.
///
/// A write with the copy couldn't be shown to match one with the live snapshot. Over a fake order table, the app's
/// concealed write (`writeConcealedOrder`) of two Hidden apps the bar doesn't draw wrote nothing, with the live snapshot
/// or the copy. So the closure's safer rule is taken: the copy isn't paired at all.
@MainActor
@Suite("An ownerless snapshot in the writes that keep the saved order")
struct OwnerlessOrderWriteTests {
    private static func item(_ name: String, pid: Int32) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.\(name)"), title: name.uppercased(), instanceIndex: 0),
            windowID: 7, ownerPID: pid, sourcePID: pid,
            bounds: CGRect(x: 300, y: 0, width: 24, height: 24), title: name.uppercased(), isOnScreen: true
        )
    }

    @Test("The concealed order write pairs the live items and leaves the ownerless copy out")
    func concealedWriteLeavesTheCopyOut() throws {
        let live = Self.item("h1", pid: 502), other = Self.item("h2", pid: 503)
        let copy = try #require(RebrabSectionController.ownerless(for: live, runningPIDs: [602], concealed: ["com.example.h1"]))
        #expect(MenuBarItemManager.concealedOrderPairing([copy, other]) == [other])
        #expect(MenuBarItemManager.concealedOrderPairing([live, other]) == [live, other], "a live snapshot is paired as before")
    }

    @Test("The saved-order mirror and a profile capture leave the ownerless copy out")
    func mirrorLeavesTheCopyOut() throws {
        let live = Self.item("h1", pid: 502)
        let copy = try #require(RebrabSectionController.ownerless(for: live, runningPIDs: [602], concealed: ["com.example.h1"]))
        #expect(AuthoredLayout.isPersistable(live))
        #expect(!AuthoredLayout.isPersistable(copy), "it names no source process")
    }

    @Test("A host's copy with no process is kept by the mirror and a capture, and still left out of the concealed order write (#283)")
    func hostCopyIsPersistable() {
        let module = MenuBarItem(
            tag: MenuBarItemTag(namespace: .menuBarAgent, title: "Sound", instanceIndex: 0), windowID: 9, ownerPID: 502, sourcePID: 502,
            bounds: CGRect(x: 300, y: 0, width: 24, height: 24), title: "Sound", isOnScreen: true
        )
        let copy = RebrabSectionController.withoutProcess(module)
        #expect(AuthoredLayout.isPersistable(copy))
        #expect(MenuBarItemManager.concealedOrderPairing([copy]).isEmpty)
        let own = RebrabSectionController.withoutProcess(MenuBarItem(
            tag: MenuBarItemTag(namespace: .thaw, title: "Spacer", instanceIndex: 0), windowID: 10, ownerPID: 502, sourcePID: 502,
            bounds: CGRect(x: 330, y: 0, width: 24, height: 24), title: "Spacer", isOnScreen: true
        ))
        #expect(!AuthoredLayout.isPersistable(own), "Rebrab's own isn't a host's")
        let generic = RebrabSectionController.withoutProcess(MenuBarItem(
            tag: MenuBarItemTag(namespace: .menuBarAgent, title: "Item-0", instanceIndex: 0), windowID: 11, ownerPID: 502, sourcePID: 502,
            bounds: CGRect(x: 360, y: 0, width: 24, height: 24), title: "Item-0", isOnScreen: true
        ))
        #expect(!AuthoredLayout.isPersistable(generic), "a generic title's identifier churns")
    }
}
