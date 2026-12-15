//
//  ItemOwnershipTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// B05 (#416, r3 §4.1): a hold's presentation of an item is its own token on the real section controller, so an
/// independent open keeps its own token, timer and grant, and the hold's last release ends only the hold's.
@MainActor
@Suite("An item's hold and its independent opens own their own presentations (B05)", .serialized, .scratchDefaults)
struct ItemOwnershipTests {
    /// The controller's context: a short temporary-show interval, a menu the test opens and closes, and the
    /// presentations it was told ended.
    @MainActor
    final class Context: SectionControlContext {
        var liveItems: [MenuBarItem] = []
        var savedSectionOrder: [String: [String]] = [:]
        var tempShowInterval: TimeInterval = 1
        var isOrderApplyPending = false
        var menuOpen = false
        var ended: [(key: String, grantID: UInt64?)] = []
        func isMenuOpen(forItem _: String) async -> Bool { menuOpen }
        func hidingDidChange() { /* Not used. */ }
        func revealWillStart(alreadyRevealed _: Bool) { /* Not used. */ }
        func restoreOrder(revealing _: MenuBarSectionName) async { /* Not used. */ }
        func orderDidCommit() { /* Not used. */ }
        func presentationEnded(_ key: String, grantID: UInt64?) { ended.append((key, grantID)) }
    }

    /// A hider that applies every plan and shows nothing.
    private final class Hider: SectionHiding {
        var unavailableReason: String?
        var isPerApp = false
        var perAppHidden: Set<String> = []
        var perAppUntracked: Set<String> = []
        var perAppChangedExternally: Set<String> = []
        func userWantsHidden(_: Set<String>) { /* Nothing to hide. */ }
        func apply(_ plan: HidingPlan, presenting _: Set<String>) async -> HidingApplyOutcome { .applied(plan) }
    }

    private let tag = MenuBarItemTag(namespace: .string("com.example.alert"), title: "A", instanceIndex: 0)
    private var identifier: String { tag.tagIdentifier }
    private var key: String { SectionLayoutRecord.key(identifier) }

    /// The holds read the manager weakly: each test's app states live as long as the test does (Swift Testing makes one
    /// suite value per test).
    @MainActor
    private final class Kept {
        var states: [AppState] = []
    }

    private let kept = Kept()

    private func world() -> (AppState, RebrabSectionController, Context, HeldItemReveals) {
        let context = Context()
        let controller = RebrabSectionController(context: context, hider: Hider())
        controller.setSection(.hidden, identifier: identifier)
        let appState = AppState()
        kept.states.append(appState)
        appState.menuBarManager.sectionController = controller
        let holds = HeldItemReveals.make(for: appState.menuBarManager)
        // The app's holds, as every path that conceals by itself reads them.
        holds.makeCurrent()
        return (appState, controller, context, holds)
    }

    private func entries(_ controller: RebrabSectionController) -> [(token: UInt64, grantID: UInt64?, timed: Bool)] {
        controller.activeTemporaryReveals[key, default: []].map { ($0.token, $0.grantID, $0.concealTask != nil) }
    }

    private static func glyph(red: CGFloat) -> MenuBarItemGlyphCapture {
        let context = CGContext(
            data: nil, width: 6, height: 6, bitsPerComponent: 8, bytesPerRow: 24,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: red, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 6, height: 6))
        return MenuBarItemGlyphCapture(cgImage: context.makeImage()!, scale: 1)
    }

    // MARK: Regressions

    @Test("An icon change under a hold opens its own presentation with its own timer, in either order", arguments: [true, false])
    func alertRevealKeepsItsTimerUnderAHold(holdFirst: Bool) async throws {
        let (_, controller, _, holds) = world()
        MenuBarItemAlertReveals.setEnabled(true, for: identifier)
        let watcher = MenuBarItemAlertRevealWatcher()
        let start = ContinuousClock.now
        watcher.process([tag: Self.glyph(red: 1)], sectionController: controller, isZenModeActive: false, now: start)
        if holdFirst { holds.hold(identifier, for: "com.example.trigger") }
        watcher.process([tag: Self.glyph(red: 0.2)], sectionController: controller, isZenModeActive: false, now: start)
        if !holdFirst { holds.hold(identifier, for: "com.example.trigger") }
        let opened = entries(controller)
        #expect(opened.count == 2, "the hold's and the icon change's")
        #expect(opened.filter(\.timed).count == 1, "the icon change's open has its timer under the hold")

        // Its timer ends its own presentation only; the hold keeps the item shown.
        #expect(await wait { self.entries(controller).count == 1 })
        #expect(controller.presenting.contains(key))
        #expect(entries(controller).first?.timed == false, "what is left is the hold's")
    }

    @Test("The last holder's release ends only the hold's presentation; an independent open and its grant stay", arguments: [true, false])
    func releaseLeavesTheIndependentOpen(holdFirst: Bool) throws {
        let (_, controller, context, holds) = world()
        var independent: UInt64 = 0
        if holdFirst { holds.hold(identifier, for: "com.example.trigger") }
        independent = controller.beginTemporaryItemReveal(identifier, grantID: 77)
        if !holdFirst { holds.hold(identifier, for: "com.example.trigger") }
        #expect(entries(controller).count == 2)

        holds.release(identifier, for: "com.example.trigger")
        let left = entries(controller)
        #expect(left.map(\.token) == [independent] && left.first?.grantID == 77, "the independent open and its grant")
        #expect(controller.presenting.contains(key))
        #expect(!context.ended.contains { $0.grantID == 77 }, "its grant didn't end")

        // And the independent open's own end then ends its grant, with no hold left to keep the item.
        controller.endTemporaryItemReveal(identifier, token: independent)
        #expect(entries(controller).isEmpty && !controller.presenting.contains(key))
        #expect(context.ended.contains { $0.key == key && $0.grantID == 77 })
    }

    // MARK: Controls

    @Test("An independent open's timer and its menu-close hand-back end it alone while a hold remains")
    func independentTimerAndMenuCloseEndItAlone() async throws {
        let (_, controller, context, holds) = world()
        holds.hold(identifier, for: "com.example.trigger")
        // The timer path, as a click, Search or a snippet schedules it.
        let timed = controller.beginTemporaryItemReveal(identifier, grantID: 5)
        controller.scheduleTemporaryItemConceal(identifier, token: timed)
        #expect(await wait { self.entries(controller).count == 1 })
        #expect(context.ended.contains { $0.grantID == 5 } && controller.presenting.contains(key))

        // The menu-close path: the open lasts while its menu is open and ends when it closes.
        context.menuOpen = true
        let menu = controller.beginTemporaryItemReveal(identifier, grantID: 6)
        controller.scheduleTemporaryItemConceal(identifier, token: menu)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(entries(controller).count == 2, "its menu is open")
        context.menuOpen = false
        #expect(await wait { self.entries(controller).count == 1 })
        #expect(context.ended.contains { $0.grantID == 6 } && controller.presenting.contains(key))
    }

    @Test("A failed press's own end leaves the hold; a late end for a superseded open ends nothing")
    func failedPressAndLateCallback() throws {
        let (_, controller, _, holds) = world()
        holds.hold(identifier, for: "com.example.trigger")
        let pressed = controller.beginTemporaryItemReveal(identifier, grantID: 9)
        controller.endTemporaryItemReveal(identifier, token: pressed)
        #expect(entries(controller).count == 1 && controller.presenting.contains(key))
        controller.endTemporaryItemReveal(identifier, token: pressed)
        #expect(entries(controller).count == 1, "a second, late end finds nothing to end")
    }

    @Test("A hold made while suppressed owns no presentation, and its release during suppression ends nothing")
    func suppressedHoldOwnsNothing() throws {
        let context = Context()
        let controller = RebrabSectionController(context: context, hider: Hider())
        let appState = AppState()
        kept.states.append(appState)
        appState.menuBarManager.sectionController = controller
        appState.menuBarManager.isZenModeActive = true
        let holds = HeldItemReveals.make(for: appState.menuBarManager)
        let independent = controller.beginTemporaryItemReveal(identifier, grantID: 3)
        holds.hold(identifier, for: "com.example.trigger")
        #expect(entries(controller).map(\.token) == [independent], "a suppressed hold shows nothing")
        holds.release(identifier, for: "com.example.trigger")
        #expect(entries(controller).map(\.token) == [independent], "and ends nothing")
        appState.menuBarManager.isZenModeActive = false
    }

    @Test("A replaced controller's tokens are its own: the hold's release ends nothing there")
    func replacedControllerKeepsItsTokens() throws {
        let (appState, controller, _, holds) = world()
        holds.hold(identifier, for: "com.example.trigger")
        let replacement = RebrabSectionController(context: Context(), hider: Hider())
        appState.menuBarManager.sectionController = replacement
        let theirs = replacement.beginTemporaryItemReveal(identifier, grantID: 1)
        holds.release(identifier, for: "com.example.trigger")
        #expect(replacement.activeTemporaryReveals[key, default: []].map(\.token) == [theirs])
        _ = controller
    }

    @Test("A handle is bound to its controller's installation, not its address: a controller installed since ends nothing (#480)")
    func handleIsBoundToTheInstallation() throws {
        let (appState, controller, _, holds) = world()
        holds.hold(identifier, for: "com.example.trigger")
        let held = entries(controller).map(\.token)
        #expect(held.count == 1)
        // Another controller, then the first again: the stand-in for a later controller at a freed one's address.
        appState.menuBarManager.sectionController = RebrabSectionController(context: Context(), hider: Hider())
        appState.menuBarManager.sectionController = controller
        holds.release(identifier, for: "com.example.trigger")
        #expect(entries(controller).map(\.token) == held, "the release ends nothing on a controller installed since")
    }

    private func wait(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0 ..< 400 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}
