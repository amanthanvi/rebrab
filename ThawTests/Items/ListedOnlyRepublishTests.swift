//
//  ListedOnlyRepublishTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarModel
import Testing
@testable import Thaw

/// Seen live on #33: with an overflowed Item-N item listed from the order table in Visible, every visible pass called
/// it never republished and started the left-out watch, which asked for a restore about every 3.7 s, writing nothing.
/// On a scratch store: its AppState writes Defaults (the hidden sidebar panes, the failure ledger).
@MainActor
@Suite(.scratchDefaults)
struct ListedOnlyRepublishTests {
    @Test("A member listed only from the order table isn't waited for or left out, whatever its identifier's form")
    func listedOnlyMembersAreNeitherAwaitedNorLeftOut() {
        let wanted: Set<String> = ["com.example.b:Item-1", "com.example.b:B0", "com.example.w:W", "com.example.gone:G"]
        let plan = RepublishAbsenceMemo.waitPlan(
            wanted: wanted, liveNamespaces: ["com.example.b", "com.example.w"], runningBundleIDs: ["com.example.b", "com.example.w"],
            listed: ["com.example.b:Item-1"]
        ) { $0 == "com.example.w:W" }
        #expect(plan.listedOnly == ["com.example.b:Item-1"])
        #expect(plan.knownAbsent == ["com.example.b:Item-1", "com.example.w:W", "com.example.gone:G"])
        #expect(plan.awaited == ["com.example.b:B0"])
        // The pass leaves out B0, which can still publish, and G, whose app is gone; never Item-1, which is in the
        // overflow, where no walk lists it.
        #expect(plan.leftOut(live: ["com.example.w:W"]) == ["com.example.b:B0", "com.example.gone:G"])
        #expect(RepublishAbsenceMemo.waitPlan(wanted: wanted, liveNamespaces: [], runningBundleIDs: [], listed: []) { _ in false }.listedOnly.isEmpty)
    }

    /// Council round 1 on #50, 4: the watch counted a listed-only item as live, so it asked for restores no pass
    /// could fulfil (three, bounded), and missed the one owed when a member left the overflow.
    @Test("The left-out watch counts as live only the Visible members a pass can place")
    func theWatchIgnoresListedOnlyItems() {
        let live = LeftOutMemberWatch.liveForWatch(
            visible: ["com.example.b:Item-1", "com.example.b:B0"], listedOnly: ["com.example.b:Item-1"]
        )
        #expect(live == ["com.example.b:B0"])
        // Through the watch's own look at a manager: a listed-only member left out isn't one to restore.
        let manager = AppState().itemManager
        let listed = item("Item-1", x: 980), drawn = item("B0", x: 1352)
        manager.itemCache[.visible] = [listed, drawn]
        // A store of its own: a real walk in another test writes the process's when it finishes (#448).
        TableListedIDs.$scoped.withValue(TableListedIDs()) {
            MenuBarItemAXProvider.tableListedWindowIDs.withLock { $0 = (listed: [listed.windowID: listed.bounds], switchedOff: []) }
            manager.missingRepublishMemo.noteMissing([listed.uniqueIdentifier, drawn.uniqueIdentifier])
            let generation = manager.missingRepublishMemo.startWatch()
            let situation = LeftOutMemberWatch.situation(of: manager, generation: generation, startedAt: .now)
            #expect(situation.liveLeftOutMembers == [drawn.uniqueIdentifier])
        }
    }

    private func item(_ title: String, x: CGFloat) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.b"), title: title, instanceIndex: 0),
            windowID: CGWindowID(x * 10) + 9, ownerPID: 100, sourcePID: 318,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: title, isOnScreen: true
        )
    }
}
