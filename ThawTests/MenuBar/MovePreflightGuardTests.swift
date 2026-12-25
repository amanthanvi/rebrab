//
//  MovePreflightGuardTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// The move's read after its buffer wait (wringer 02#7, #461): the automatic-pass refusals run again on it (N4), a
/// publication during the wait alone is reason to read again, and whether the anchor was found comes from the read the
/// move goes on with.
@MainActor
@Suite("Move preflight after the buffer wait (#461)", .serialized, .scratchDefaults)
struct MovePreflightGuardTests {
    private typealias Preflight = MenuBarItemManager.PostBufferMovePreflight

    private let display = CGRect(x: 0, y: 0, width: 1440, height: 900)

    private func item(_ name: String, x: CGFloat, y: CGFloat = 4, width: CGFloat = 24) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.\(name)"), title: name, windowID: 1, instanceIndex: 0),
            windowID: 1,
            ownerPID: 100,
            sourcePID: 100,
            bounds: CGRect(x: x, y: y, width: width, height: 24),
            title: name,
            isOnScreen: x != -1 && width > 0
        )
    }

    /// The preflight after a wait that suspended, whose read is refreshed.
    private func afterWait(
        _ manager: MenuBarItemManager,
        item: MenuBarItem,
        to destination: MoveDestination,
        options: ItemMoveOptions = ItemMoveOptions(),
        preWait: [MenuBarItem],
        refreshed: [MenuBarItem]?
    ) async throws -> Preflight {
        try await manager.resolvePostBufferMovePreflight(
            preWaitItems: preWait,
            originalDestination: destination,
            item: item,
            options: options,
            displays: [display],
            didWaitForBuffer: true,
            generationBeforeWait: manager.layoutPublication.generation
        ) { refreshed }
    }

    /// Whether body refused the move as an automatic pass's refusals do (EventError.cannotComplete).
    private func refuses(_ body: () async throws -> Preflight) async -> Bool {
        do {
            _ = try await body()
            return false
        } catch MenuBarItemManager.EventError.cannotComplete {
            return true
        } catch {
            Issue.record("unexpected error \(error)")
            return false
        }
    }

    @Test("N4: an item that parks during the buffer wait isn't moved by an automatic pass; the user's drag still unparks it")
    func itemParkedDuringTheWaitIsRefused() async {
        let manager = MenuBarItemManager()
        let seated = item("A", x: 860), anchor = item("B", x: 900), parked = item("A", x: 860, y: 400)
        let destination = MoveDestination.leftOfItem(anchor)

        #expect(await refuses { try await afterWait(manager, item: seated, to: destination, preWait: [seated, anchor], refreshed: [parked, anchor]) })
        var user = ItemMoveOptions()
        user.isUserInitiated = true
        #expect(await refuses { try await afterWait(manager, item: seated, to: destination, options: user, preWait: [seated, anchor], refreshed: [parked, anchor]) } == false)
        var allowed = ItemMoveOptions()
        allowed.allowParkedOffMenuBarSource = true
        #expect(await refuses { try await afterWait(manager, item: seated, to: destination, options: allowed, preWait: [seated, anchor], refreshed: [parked, anchor]) } == false)
        // Control: still seated after the wait.
        #expect(await refuses { try await afterWait(manager, item: seated, to: destination, preWait: [seated, anchor], refreshed: [seated, anchor]) } == false)
    }

    @Test("N4: an item whose place reads x = -1 after the wait is refused for an automatic pass, except in the rescue direction")
    func itemUnplacedDuringTheWaitIsRefused() async {
        let manager = MenuBarItemManager()
        let seated = item("A", x: 860), anchor = item("B", x: 900), unplaced = item("A", x: -1)

        // The parked-band refusal is waived, so only x = -1's can refuse.
        var allowedParked = ItemMoveOptions()
        allowedParked.allowParkedOffMenuBarSource = true
        #expect(
            await refuses {
                try await afterWait(manager, item: seated, to: .leftOfItem(anchor), options: allowedParked, preWait: [seated, anchor], refreshed: [unplaced, anchor])
            }
        )
        #expect(
            await refuses {
                try await afterWait(manager, item: seated, to: .rightOfItem(anchor), options: allowedParked, preWait: [seated, anchor], refreshed: [unplaced, anchor])
            } == false,
            "rightward is the rescue direction"
        )
    }

    @Test("A publication during the wait alone is reason to read again; with neither, the pre-wait read stands unread")
    func publicationAloneRefreshes() async throws {
        let manager = MenuBarItemManager()
        let seated = item("A", x: 860), anchor = item("B", x: 900), parked = item("A", x: 860, y: 400)
        var refreshes = 0
        let published = try await manager.resolvePostBufferMovePreflight(
            preWaitItems: [seated, anchor],
            originalDestination: .leftOfItem(anchor),
            item: seated,
            options: { var options = ItemMoveOptions(); options.isUserInitiated = true; return options }(),
            displays: [display],
            didWaitForBuffer: false,
            generationBeforeWait: manager.layoutPublication.generation &+ 1
        ) {
            refreshes += 1
            return [parked, anchor]
        }
        #expect(refreshes == 1, "the generation moved during the wait")
        #expect(published.liveItems == [parked, anchor])

        let unchanged = try await manager.resolvePostBufferMovePreflight(
            preWaitItems: [seated, anchor],
            originalDestination: .leftOfItem(anchor),
            item: seated,
            displays: [display],
            didWaitForBuffer: false,
            generationBeforeWait: manager.layoutPublication.generation
        ) {
            refreshes += 1
            return [parked, anchor]
        }
        #expect(refreshes == 1, "no wait and no publication: no second walk, and no refusal from a read not taken")
        #expect(unchanged.liveItems == [seated, anchor])
        #expect(unchanged.allowsEarlySuccess)
    }

    @Test("Whether the anchor was found comes from the read the move goes on with")
    func anchorResolutionFollowsThePostWaitRead() async throws {
        let manager = MenuBarItemManager()
        let seated = item("A", x: 860), anchor = item("B", x: 900), other = item("C", x: 940)

        let found = try await manager.resolvePostBufferMovePreflight(
            preWaitItems: [seated, other],
            originalDestination: .leftOfItem(anchor),
            preWaitAnchorResolved: false,
            item: seated,
            displays: [display],
            didWaitForBuffer: true,
            generationBeforeWait: manager.layoutPublication.generation
        ) { [seated, anchor, other] }
        #expect(found.anchorResolved, "the anchor came back on the post-wait read")

        let lost = try await manager.resolvePostBufferMovePreflight(
            preWaitItems: [seated, anchor, other],
            originalDestination: .leftOfItem(anchor),
            preWaitAnchorResolved: true,
            item: seated,
            displays: [display],
            didWaitForBuffer: true,
            generationBeforeWait: manager.layoutPublication.generation
        ) { [seated, other] }
        #expect(!lost.anchorResolved, "and left on it")

        let unread = try await manager.resolvePostBufferMovePreflight(
            preWaitItems: [seated, other],
            originalDestination: .leftOfItem(anchor),
            preWaitAnchorResolved: false,
            item: seated,
            displays: [display],
            didWaitForBuffer: false,
            generationBeforeWait: manager.layoutPublication.generation
        ) { [seated, anchor, other] }
        #expect(!unread.anchorResolved, "with no second read the pre-wait answer stands")
    }
}
