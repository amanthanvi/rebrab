//
//  MoveCompletionGeometryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// Seated-endpoint completed-move verification, 2D multi-display / stacked-display matching,
/// parked peer preservation in `between`, and post-buffer preflight refresh (wringer 02#7, Carbon 6).
@MainActor
@Suite("Move completion geometry and preflight", .serialized, .scratchDefaults)
struct MoveCompletionGeometryTests {
    private let planner = RebrabLayoutPlanner()
    private let mainDisplay = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let leftDisplay = CGRect(x: -1440, y: 0, width: 1440, height: 900)
    private let lowerDisplay = CGRect(x: 0, y: 1080, width: 1440, height: 900)

    private func item(
        _ name: String,
        x: CGFloat,
        y: CGFloat = 4,
        width: CGFloat = 24,
        height: CGFloat = 24
    ) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.\(name)"), title: name, windowID: 1, instanceIndex: 0),
            windowID: 1,
            ownerPID: 100,
            sourcePID: 100,
            bounds: CGRect(x: x, y: y, width: width, height: height),
            title: name,
            isOnScreen: x != -1 && width > 0
        )
    }

    private func control(
        _ tag: MenuBarItemTag,
        x: CGFloat,
        y: CGFloat = 4,
        width: CGFloat = 24,
        height: CGFloat = 24
    ) -> MenuBarItem {
        MenuBarItem(
            tag: tag,
            windowID: 2,
            ownerPID: 50,
            sourcePID: 50,
            bounds: CGRect(x: x, y: y, width: width, height: height),
            title: tag.title,
            isOnScreen: x != -1
        )
    }

    // MARK: Parked endpoint refusal (M17, M18)

    @Test("Parked moving item or target is refused in leftward, rightward, and visibleControlRestoreMove fixtures")
    func parkedEndpointRefusedInLeftwardRightwardAndVisibleControlRestore() {
        let displays = [mainDisplay]
        let anchor = item("Anchor", x: 900)

        // Parked moving item (width == 0, x == -1, or off-band y = 1400) on BOTH leftward and rightward moves.
        let parkedMovingItems = [
            item("Moving", x: 870, y: 4, width: 0),
            item("Moving", x: -1, y: 4, width: 24),
            item("Moving", x: 870, y: 1400, width: 24),
        ]
        for parked in parkedMovingItems {
            #expect(
                !planner.liveOrderSatisfiesDestination(
                    items: [parked, anchor],
                    item: parked,
                    destination: .leftOfItem(anchor),
                    experimentalSystemItemHiding: false,
                    displays: displays
                )
            )
            let rightAnchor = item("Anchor", x: 840)
            let parkedRight = item("Moving", x: parked.bounds.origin.x == -1 ? -1 : 900, y: parked.bounds.origin.y, width: parked.bounds.width)
            #expect(
                !planner.liveOrderSatisfiesDestination(
                    items: [rightAnchor, parkedRight],
                    item: parkedRight,
                    destination: .rightOfItem(rightAnchor),
                    experimentalSystemItemHiding: false,
                    displays: displays
                )
            )
        }

        // Parked ordinary target (width == 0, x == -1, or off-band y = 1400) refused on BOTH directions.
        let movingLeft = item("Moving", x: 840)
        let movingRight = item("Moving", x: 960)
        let parkedTargets = [
            item("Target", x: 900, y: 4, width: 0),
            item("Target", x: -1, y: 4, width: 24),
            item("Target", x: 900, y: 1400, width: 24),
        ]
        for parkedTarget in parkedTargets {
            #expect(
                !planner.liveOrderSatisfiesDestination(
                    items: [movingLeft, parkedTarget],
                    item: movingLeft,
                    destination: .leftOfItem(parkedTarget),
                    experimentalSystemItemHiding: false,
                    displays: displays
                )
            )
            #expect(
                !planner.liveOrderSatisfiesDestination(
                    items: [parkedTarget, movingRight],
                    item: movingRight,
                    destination: .rightOfItem(parkedTarget),
                    experimentalSystemItemHiding: false,
                    displays: displays
                )
            )
        }

        // Parked Visible control item triggers visibleControlRestoreMove instead of returning nil.
        let parkedControlCases = [
            control(.visibleControlItem, x: 930, y: 4, width: 0),
            control(.visibleControlItem, x: -1, y: 4, width: 24),
            control(.visibleControlItem, x: 930, y: 1400, width: 24),
        ]
        for parkedControl in parkedControlCases {
            let restore = planner.visibleControlRestoreMove(
                items: [anchor, parkedControl],
                desiredOrder: [anchor.uniqueIdentifier, parkedControl.uniqueIdentifier],
                experimentalSystemItemHiding: false,
                displays: displays
            )
            #expect(restore != nil, "parked visible control must trigger restore move")
        }
    }

    // MARK: Collapsed divider exception, negative X, stacked displays, parked peers in between (Carbon 6)

    @Test("Collapsed on-band boundary divider and negative left-display X succeed; stacked/cross-display and parked peers behave strictly")
    func collapsedOnBandBoundaryDividerAllowedAndNegativeMultiDisplayXPreserved() {
        let multiDisplays = [mainDisplay, leftDisplay, lowerDisplay]

        // 1. Collapsed zero-width section-boundary divider seated on bar band succeeds as target.
        let collapsedDivider = control(.hiddenControlItem, x: 900, y: 4, width: 0)
        let seatedItem = item("Alpha", x: 910, y: 4, width: 24)
        #expect(
            planner.liveOrderSatisfiesDestination(
                items: [collapsedDivider, seatedItem],
                item: seatedItem,
                destination: .rightOfItem(collapsedDivider),
                experimentalSystemItemHiding: false,
                displays: multiDisplays
            )
        )

        // 2. Legitimate negative X on secondary left display succeeds (only x == -1 is rejected).
        let leftItem = item("LeftA", x: -420, y: 4, width: 24)
        let leftTarget = item("LeftB", x: -380, y: 4, width: 24)
        #expect(
            planner.liveOrderSatisfiesDestination(
                items: [leftItem, leftTarget],
                item: leftItem,
                destination: .leftOfItem(leftTarget),
                experimentalSystemItemHiding: false,
                displays: multiDisplays
            )
        )

        // 3. Vertically stacked displays (2D matching): lower display y = 1084 belongs to lowerDisplay, not mainDisplay.
        let lowerItem = item("LowerA", x: 900, y: 1084, width: 24)
        let lowerTarget = item("LowerB", x: 940, y: 1084, width: 24)
        #expect(
            planner.liveOrderSatisfiesDestination(
                items: [lowerItem, lowerTarget],
                item: lowerItem,
                destination: .leftOfItem(lowerTarget),
                experimentalSystemItemHiding: false,
                displays: multiDisplays
            )
        )

        // 4. Cross-display adjacency (mainDisplay vs lowerDisplay) is refused.
        let mainItem = item("MainA", x: 900, y: 4, width: 24)
        #expect(
            !planner.liveOrderSatisfiesDestination(
                items: [mainItem, lowerTarget],
                item: mainItem,
                destination: .leftOfItem(lowerTarget),
                experimentalSystemItemHiding: false,
                displays: multiDisplays
            )
        )

        // 5. Off-band parked peer (y = 1400 on mainDisplay's X) stays IN `between` (returns false, Opus #14 + Carbon 6).
        let mainA = item("MainA", x: 860, y: 4, width: 24)
        let mainB = item("MainB", x: 940, y: 4, width: 24)
        let offBandParkedPeer = item("ParkedPeer", x: 900, y: 1400, width: 24)
        #expect(
            !planner.liveOrderSatisfiesDestination(
                items: [mainA, offBandParkedPeer, mainB],
                item: mainA,
                destination: .leftOfItem(mainB),
                experimentalSystemItemHiding: false,
                displays: [mainDisplay]
            )
        )

        // 6. Peer positively seated on *another* display's bar band is excluded from `between`.
        let lowerBarPeer = item("LowerBarPeer", x: 900, y: 1084, width: 24)
        #expect(
            planner.liveOrderSatisfiesDestination(
                items: [mainA, lowerBarPeer, mainB],
                item: mainA,
                destination: .leftOfItem(mainB),
                experimentalSystemItemHiding: false,
                displays: multiDisplays
            )
        )
    }

    // MARK: Post-buffer preflight refresh & zero-wait guard (M18, Carbon 6 #3)

    @Test("Preflight refreshes after buffer wait, bypasses early-success on refresh failure, and skips zero-wait")
    func preflightRefreshesOrBypassesEarlySuccessAfterBufferWait() async throws {
        let manager = MenuBarItemManager()
        let itemA = item("A", x: 860, y: 4)
        let itemB = item("B", x: 900, y: 4)
        let parkedA = item("A", x: 860, y: 1400)

        // 1. Item parks during buffer wait -> refreshed preflight exposes parkedA so early-success is false.
        // The user's own move; an automatic pass refuses the parked item (MovePreflightGuardTests).
        var refreshCalls = 0
        let refreshedPreflight = try await manager.resolvePostBufferMovePreflight(
            preWaitItems: [itemA, itemB],
            originalDestination: .leftOfItem(itemB),
            item: itemA,
            options: ItemMoveOptions(isUserInitiated: true),
            didWaitForBuffer: true,
            generationBeforeWait: manager.layoutPublication.generation
        ) {
            refreshCalls += 1
            return [parkedA, itemB]
        }
        #expect(refreshCalls == 1)
        #expect(refreshedPreflight.allowsEarlySuccess)
        #expect(
            !planner.liveOrderSatisfiesDestination(
                items: refreshedPreflight.liveItems,
                item: itemA,
                destination: refreshedPreflight.destination,
                experimentalSystemItemHiding: false,
                displays: [mainDisplay]
            )
        )

        // 2. Refresh returns nil after wait -> allowsEarlySuccess == false (bypasses pre-wait shortcut).
        let failedRefresh = try await manager.resolvePostBufferMovePreflight(
            preWaitItems: [itemA, itemB],
            originalDestination: .leftOfItem(itemB),
            item: itemA,
            didWaitForBuffer: true,
            generationBeforeWait: manager.layoutPublication.generation
        ) {
            nil
        }
        #expect(!failedRefresh.allowsEarlySuccess)

        // 3. No wait and unchanged generation -> reuses preWaitItems with zero redundant AX walk.
        var noWaitRefreshes = 0
        let noWaitPreflight = try await manager.resolvePostBufferMovePreflight(
            preWaitItems: [itemA, itemB],
            originalDestination: .leftOfItem(itemB),
            item: itemA,
            didWaitForBuffer: false,
            generationBeforeWait: manager.layoutPublication.generation
        ) {
            noWaitRefreshes += 1
            return nil
        }
        #expect(noWaitRefreshes == 0)
        #expect(noWaitPreflight.allowsEarlySuccess)

        // 4. Zero-wait guard in waitForMoveOperationBuffer(): elapsed > 25 ms returns false without suspending.
        manager.moveActivity.noteMoveOperation()
        try await Task.sleep(for: .milliseconds(35))
        let waitedAfterGap = try await manager.waitForMoveOperationBuffer()
        #expect(!waitedAfterGap, "elapsed > 25 ms must not suspend or trigger a redundant refresh")
    }
}
