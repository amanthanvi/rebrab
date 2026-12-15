//
//  PublishedSiblingSnapshotTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

// MARK: - Doubles

@MainActor
private final class Hider: SectionHiding {
    var unavailableReason: String?
    var isPerApp = false
    var perAppHidden: Set<String> = []
    var perAppUntracked: Set<String> = []
    var perAppChangedExternally: Set<String> = []
    func userWantsHidden(_: Set<String>) { /* Not asked here. */ }
    func apply(_ plan: HidingPlan, presenting _: Set<String>) async -> HidingApplyOutcome {
        .applied(plan)
    }
}

@MainActor
private final class Context: SectionControlContext {
    var liveItems: [MenuBarItem] = []
    var savedSectionOrder: [String: [String]] = [:]
    var tempShowInterval: TimeInterval = 1
    func isMenuOpen(forItem _: String) async -> Bool {
        false
    }

    func hidingDidChange() { /* Nothing follows. */ }
    func revealWillStart(alreadyRevealed _: Bool) { /* Nothing follows. */ }
    func restoreOrder(revealing _: MenuBarSectionName) async { /* Nothing follows. */ }
    func orderDidCommit() { /* Nothing follows. */ }
}

// MARK: - The sibling count

/// A press's sibling count (`PositiveItemIdentity`, wringer 02#5) reads the retained snapshots only as the controller
/// publishes them (`publishedRetainedSnapshots`), so the retained store leaves the controller only through publication
/// (#231). A snapshot of an app that quit, whose PID another app now holds (#263), is published with no process, and is
/// no sibling of that app's item; a snapshot whose own process still runs is published as it is, and still counts.
///
/// `MenuBarItemManager` keeps its failure ledger in `Defaults`, so the suite writes to a scratch store.
@MainActor
@Suite("A press counts retained siblings as the controller publishes them", .serialized, .scratchDefaults)
struct PublishedSiblingSnapshotTests {
    private nonisolated static let quitBundle = "com.example.siblingquit"
    private nonisolated static let pressedBundle = "com.example.siblingpressed"
    private nonisolated static let pid: pid_t = 4300
    private let suites = ScratchSuites(prefix: "PublishedSiblingSnapshot")

    private static func item(bundle: String, title: String, windowID: CGWindowID) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(bundle), title: title, instanceIndex: 0),
            windowID: windowID,
            ownerPID: pid,
            sourcePID: pid,
            bounds: CGRect(x: 50, y: 0, width: 24, height: 24),
            title: title,
            isOnScreen: true
        )
    }

    /// A controller whose retained store holds snapshots, written before it starts, and whose latest pass read
    /// `pid` running as the pressed app.
    private func controller(retaining snapshots: [MenuBarItem]) throws -> RebrabSectionController {
        let defaults = try #require(suites.make())
        let keys = snapshots.map(\.canonicalIdentifier)
        SectionLayoutRecord(savedOrder: ["hidden": keys]).save(to: defaults)
        RetainedSnapshots.save(Dictionary(uniqueKeysWithValues: zip(keys, snapshots)), to: defaults)
        let controller = RebrabSectionController(context: Context(), hider: Hider(), defaults: defaults, ownBundleIDs: [])
        controller.ownerlessInputs.concealed = { [] }
        controller.noteRunning(.make([.init(pid: Self.pid, bundleIdentifier: Self.pressedBundle, localizedName: "Pressed")]))
        return controller
    }

    private func context(for item: MenuBarItem, under controller: RebrabSectionController) -> MenuBarItemManager.SiblingIdentityContext {
        let manager = MenuBarItemManager(barSettling: BarSettling())
        return RulesController.$override.withValue(.init(controller: controller)) {
            manager.siblingIdentityContext(for: item)
        }
    }

    @Test("A quit app's snapshot whose PID the pressed app now holds is no sibling; the pressed app's own still is")
    func reusedPIDIsNoSibling() throws {
        let pressed = Self.item(bundle: Self.pressedBundle, title: "Item-0", windowID: 31)
        let stale = Self.item(bundle: Self.quitBundle, title: "Item-0", windowID: 32)

        let reused = try controller(retaining: [stale])
        #expect(reused.retained.count == 1, "the store holds the quit app's snapshot")
        let published = reused.publishedRetainedSnapshots
        #expect(published.map(\.canonicalIdentifier) == [stale.canonicalIdentifier])
        #expect(published.allSatisfy { $0.ownerPID == 0 && $0.sourcePID == nil }, "published with no process")
        let stored = Array(reused.retained.values)
        #expect(PositiveItemIdentity.hasKnownSiblings(for: pressed, liveItems: [], retainedSnapshots: stored), "as stored, it names the pressed app's process")
        #expect(PositiveItemIdentity.hasDuplicateSiblingTitle(for: pressed, liveItems: [], retainedSnapshots: stored))
        let viaPress = context(for: pressed, under: reused)
        #expect(!viaPress.hasKnownSiblings)
        #expect(!viaPress.hasDuplicateSiblingTitle)
        #expect(viaPress.retainedSnapshots == published)

        let running = try controller(retaining: [stale, Self.item(bundle: Self.pressedBundle, title: "Item-1", windowID: 33)])
        #expect(context(for: pressed, under: running).hasKnownSiblings, "a snapshot whose process runs is published as it is")
    }
}
