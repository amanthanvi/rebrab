//
//  MenuBarItemManager+OpenOverflow.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControlCore
import MenuBarModel

/// An overflow click first brings the target back to a real, verified seat.
/// A press at the stack's shared frame could open a different app.
extension MenuBarItemManager {
    func canOpenFoldedItem(_ item: MenuBarItem, on displayID: CGDirectDisplayID?) -> Bool {
        guard let displayID, let controller = rulesController as? RebrabSectionController,
              canPresentOverflow(item, on: displayID, controller: controller)
        else { return false }
        if automaticOverflowIdentifiers(on: displayID).contains(item.canonicalIdentifier) { return true }
        guard let appState, appState.settings.layout.makeRoomForOverflow,
              case let .current(matches, _)? = appState.nativeOverflowPresence.listings[displayID]
        else { return false }
        return matches[item.canonicalIdentifier] != nil
    }

    private func canPresentOverflow(
        _ item: MenuBarItem, on displayID: CGDirectDisplayID, controller: RebrabSectionController
    ) -> Bool {
        guard let appState, !Task.isCancelled, !screenLockTransitions.isLocked,
              controller === appState.menuBarManager.sectionController, !controller.isEndingSession,
              controller.isHidingAvailable, controller.recordHold == nil,
              !controller.hider.isPerApp, !appState.settings.layout.enableNativeAppHiding,
              !appState.hidEventManager.isDraggingMenuBarItem,
              controller.authoredSection(for: item.uniqueIdentifier) == .visible,
              !item.isControlItem, !item.isNativeOverflowControl,
              displayID == Self.currentActiveMenuBarDisplayID, displayID == itemDisplayID
        else { return false }
        return true
    }

    /// The enclosing click owns the reveal token on every exit. On failure it
    /// ends the presentation immediately. On delivery the menu monitor owns it.
    func openFoldedItem(
        _ item: MenuBarItem,
        on displayID: CGDirectDisplayID,
        mouseButton: CGMouseButton,
        modifiers: ItemClickModifiers,
        authorization: PressAuthorization,
        priorSiblings: SiblingIdentityContext,
        mintedItemGrantID: UInt64?,
        revealToken: inout UInt64?,
        trigger: ItemActivationTrigger
    ) async -> MenuBarItemActivationOutcome {
        guard authorization.isStillAuthorized, canOpenFoldedItem(item, on: displayID),
              let controller = rulesController as? RebrabSectionController,
              let room = await openingRoom(for: item, on: displayID, controller: controller),
              authorization.isStillAuthorized, canOpenFoldedItem(item, on: displayID)
        else { return .activationFailed }

        let token = controller.beginTemporaryItemReveal(item.uniqueIdentifier, grantID: mintedItemGrantID)
        revealToken = token
        controller.reserveOverflowRoom(room, for: item.canonicalIdentifier, token: token)
        await controller.applyNow()
        let before = ownerMenuWindowIDs(item)
        guard let target = await drawnOverflowTarget(
            item, on: displayID, controller: controller, authorization: authorization, priorSiblings: priorSiblings
        ), controller.activeTemporaryReveals[item.canonicalIdentifier]?.contains(where: { $0.token == token }) == true
        else {
            if trigger == .interactive, authorization.isStillAuthorized, !Task.isCancelled {
                RebrabHUD.show(symbol: "chevron.right.2", text: "Open it from macOS's » menu", displayDuration: .seconds(3))
            }
            return .activationFailed
        }
        let outcome = await clickVisibleItemAtFrame(
            target,
            with: mouseButton,
            modifiers: modifiers,
            authorization: authorization,
            controller: controller,
            priorSiblings: priorSiblings,
            trigger: trigger
        )
        if case .completed = outcome {
            menusOpenedByClick[item.canonicalIdentifier] = ownerMenuWindowIDs(target).subtracting(before)
            controller.scheduleTemporaryItemConceal(item.uniqueIdentifier, token: token)
        }
        return outcome
    }

    /// Only a fresh fold (or this display's own automatic set) can request
    /// room. A process-only match can request room but never authorizes a press.
    private func openingRoom(
        for item: MenuBarItem, on displayID: CGDirectDisplayID, controller: RebrabSectionController
    ) async -> [MenuBarItem]? {
        let automatic = automaticOverflowIdentifiers(on: displayID).contains(item.canonicalIdentifier)
        let display = CGDisplayBounds(displayID)
        let snapshot: MenuBarSnapshot
        if automatic {
            guard let current = await BarObservation.shared.refresh()?.snapshot else { return nil }
            snapshot = current
        } else {
            let visible = managedItems.filter { controller.authoredSection(for: $0.uniqueIdentifier) == .visible }
            let fresh = await NativeOverflowSignals.freshMatches(among: visible, pid: resolvedPID)
            guard let read = fresh.read, let match = fresh.matches[item.canonicalIdentifier],
                  match == appState?.nativeOverflowPresence.matches(on: displayID)[item.canonicalIdentifier]
            else { return nil }
            snapshot = read
        }
        guard let folded = OverflowPlacement.foldedWidths(in: snapshot, on: display) else { return nil }
        guard appState?.settings.layout.makeRoomForOverflow == true else { return automatic ? [] : nil }
        let stackWidth = folded.reduce(CGFloat.zero) { $0 + OverflowDeficits.budgetWidth(forMeasuredWidth: $1) + 8 }
        let itemWidth = OverflowDeficits.budgetWidth(forMeasuredWidth: item.bounds.width) + 8
        let required = automatic ? stackWidth + itemWidth : max(stackWidth, itemWidth)
        return overflowRoomCandidates(for: item, width: required, snapshot: snapshot, display: display, controller: controller)
    }

    private func overflowRoomCandidates(
        for item: MenuBarItem, width: CGFloat, snapshot: MenuBarSnapshot, display: CGRect, controller: RebrabSectionController
    ) -> [MenuBarItem] {
        let groups = Self.groupPolicySet(for: managedItems, appState: appState)
        let eligible = OverflowBudget.candidates(among: managedItems, controller: controller, groups: groups)
        let drawn = eligible.filter { candidate in
            candidate.tag.namespace != item.tag.namespace && !controller.isEffectivelyConcealed(candidate)
                && OverflowPlacement.hasSeat(
                    owner: resolvedPID(for: candidate), frame: candidate.bounds, on: display, after: display.minX, in: snapshot
                )
        }.sorted { $0.bounds.minX < $1.bounds.minX }
        let chosen = OverflowPlacement.room(
            for: width,
            in: drawn.map { .init(key: $0.uniqueIdentifier, width: $0.bounds.width) },
            groups: groups.groups
        )
        return drawn.filter { chosen.contains($0.uniqueIdentifier) }
    }

    /// The first settled frame often predates the assertion. Bound the waits
    /// and re-check identity, the display, the grant and the bar after each.
    private func drawnOverflowTarget(
        _ item: MenuBarItem,
        on displayID: CGDirectDisplayID,
        controller: RebrabSectionController,
        authorization: PressAuthorization,
        priorSiblings: SiblingIdentityContext
    ) async -> MenuBarItem? {
        for delay in [Constants.MenuBarTuning.thawBarRevealSettle, .milliseconds(100), .milliseconds(200)] {
            await eventSleep(for: delay)
            guard authorization.isStillAuthorized, canPresentOverflow(item, on: displayID, controller: controller) else { return nil }
            guard let fresh = await ClickBoundsRead.ownApp(of: item),
                  let read = await BarObservation.shared.refresh()?.snapshot,
                  let screen = NSScreen.screen(for: displayID),
                  let appState
            else { continue }
            let context = siblingIdentityContext(for: item, merging: priorSiblings)
            let display = CGDisplayBounds(displayID)
            let notch = screen.frameOfNotch.map { $0.maxX + MenuBarCapacitySnapshot.notchGap } ?? display.minX
            let reserved = appState.notchSuite.reservedBounds(on: displayID).map(\.maxX).max() ?? display.minX
            let boundary = max(notch, reserved)
            guard let target = ClickBoundsRead.pressTarget(
                for: item, among: fresh, hasKnownSiblings: context.hasKnownSiblings, hasDuplicateSiblingTitle: context.hasDuplicateSiblingTitle
            ), OverflowPlacement.hasSeat(
                owner: resolvedPID(for: target), frame: target.bounds, on: display, after: boundary, in: read
            ) else { continue }
            guard authorization.isStillAuthorized, canPresentOverflow(item, on: displayID, controller: controller),
                  controller.unlockedPresenting.contains(item.canonicalIdentifier)
            else { return nil }
            return target
        }
        return nil
    }
}
