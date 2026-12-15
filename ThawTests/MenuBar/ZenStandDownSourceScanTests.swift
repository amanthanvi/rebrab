//
//  ZenStandDownSourceScanTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing

/// MB-REV-016: the handlers read the pointer, the screen and live taps, so the order of each Zen check against what it
/// guards is pinned in the source, by position, as PermissionWatchSourceScanTests does.
@Suite("Zen Mode's stand-down, pinned in the source")
struct ZenStandDownSourceScanTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func source(_ path: String) throws -> String {
        try String(contentsOf: Self.root.appending(path: path), encoding: .utf8)
    }

    /// The text of path from the line with start up to the next line with end (or the file's end).
    private func body(_ path: String, from start: String, to end: String? = nil) throws -> Substring {
        let text = try source(path)
        let from = try #require(text.range(of: start), "\(path) has \(start)")
        let rest = text[from.lowerBound...]
        guard let end, let stop = rest.dropFirst(start.count).range(of: end) else { return rest }
        return rest[..<stop.lowerBound]
    }

    /// Whether every needle is in text, each after the one before it.
    private func inOrder(_ text: Substring, _ needles: [String]) -> Bool {
        var cursor = text.startIndex
        for needle in needles {
            guard let found = text[cursor...].range(of: needle) else { return false }
            cursor = found.upperBound
        }
        return true
    }

    @Test("Only MenuBarManager+Zen sets Zen's state; MenuBarManager declares it")
    func zenStateHasOneWriter() throws {
        let allowed: Set = [
            "var isZenModeActive = false",
            "var zenRestoreWaitsForDrag = false",
            "self.isZenModeActive = isZenModeActive",
            "case isZenModeActive = \"zenActive\"",
            "var zenRestore = ZenRestoreRecords()",
        ]
        let pattern = try Regex(#"\b(isZenModeActive|zenRestoreWaitsForDrag)\s*(=(?!=)|\.formUnion|\.insert|\.remove|\.toggle|\.subtract|\.formSubtract|\.formIntersection|\.formSymmetricDifference)"#)
        // What Zen's end restores (#416): the records, and the panel restore being made.
        let restore = try Regex(#"\bzenRestore\s*=(?!=)|\bzenRestore\.(begin|drop|takeForRestore)\(|\bzenRestore\.pendingPanel\s*=(?!=)"#)
        let enumerator = try #require(FileManager.default.enumerator(at: Self.root.appending(path: "Thaw"), includingPropertiesForKeys: nil))
        var writers: [String] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" && url.lastPathComponent != "MenuBarManager+Zen.swift" {
            for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.contains(pattern) || trimmed.contains(restore), !allowed.contains(trimmed) { writers.append("\(url.lastPathComponent): \(trimmed)") }
            }
        }
        #expect(writers.isEmpty, "Zen's state is set outside MenuBarManager+Zen: \(writers)")
    }

    @Test("Zen's start tells the reveal gate, abandons armed gestures and closes a folder")
    func activateStandsGesturesDown() throws {
        let activate = try body("Thaw/MenuBar/MenuBarManager+Zen.swift", from: "func activateZenMode()", to: "static func closesForZen")
        #expect(inOrder(activate, ["isZenModeActive = true", "revealGate.noteZenStarted()", "abandonRevealGestures()", "closesForZen(", "panel.close()"]))
    }

    @Test("show() stands a gesture down before it owns anything")
    func showChecksFirst() throws {
        let show = try body("Thaw/MenuBar/MenuBarSection.swift", from: "func show(triggeredByHotkey", to: "menuBarManager.rehideController?.revealed()")
        #expect(inOrder(show, ["if standsDownForZen(origin) { onResolved?(false); return }", "noteUserRevealOwnership()", "isHoverReveal = false"]))
    }

    @Test("An armed hover and a scroll up read Zen before they touch the rehide or reveal")
    func hoverAndScrollReadZen() throws {
        let hover = try body("Thaw/Input/Events/HIDEventManager+Hover.swift", from: "private func armHoverShow(", to: "Arms a hide once")
        #expect(inOrder(hover, ["guard !appState.menuBarManager.isZenModeActive", "self.cancelSmartRehide()", "origin: .gesture", "self.isHoverReveal = true"]))
        let scroll = try body("Thaw/Input/Events/HIDEventManager+Hover.swift", from: "func handleShowOnScroll(")
        #expect(inOrder(scroll, ["if direction == .reveal {", "guard !appState.menuBarManager.isZenModeActive", "cancelSmartRehide()", "origin: .gesture"]))
    }

    @Test("A click: ⌃ keeps its menu, then Zen stops the guard arming, and the refusal comes first in revealSection")
    func clickOrder() throws {
        let click = try body("Thaw/Input/Events/HIDEventManager+ShowOnClick.swift", from: "func handleShowOnClick(", to: "private func rememberPendingMenuBarClick")
        #expect(inOrder(click, ["modifierFlags.contains(.control)", "!appState.menuBarManager.isZenModeActive else", "revealSection(.hidden)", "armShowOnClickGuard(screen:"]))
        let reveal = try body("Thaw/Input/Events/HIDEventManager+ClickReveal.swift", from: "func revealSection(")
        #expect(inOrder(reveal, ["Self.clickReveals(", "cancelSmartRehide()", "isHoverReveal = false", "noteUserRevealOwnership()", "section.show(origin: .request)"]))
    }

    @Test("The guard tap decides through guardSignal, with Zen, before it shows anything")
    func guardTapUsesSignal() throws {
        let tap = try body("Thaw/Input/Events/HIDEventManager+ActiveTaps.swift", from: "func handleShowOnClickGuard(", to: "func handleClockActivationTap")
        #expect(inOrder(tap, ["Self.guardSignal(", "isZenModeActive: appState.menuBarManager.isZenModeActive", "case .revealAlwaysHidden:", "alwaysHiddenSection?.show(origin: .request)"]))
    }

    @Test("A ⌘-drag passes Zen to its reveal decision, and its stop runs a restore Zen's end held")
    func dragReadsZen() throws {
        let drag = "Thaw/Input/Events/HIDEventManager+MenuBarItemDrag.swift"
        #expect(inOrder(try body(drag, from: "func handleMenuBarItemDragStart("), ["Self.dragRevealsSections(", "isZenModeActive: appState.menuBarManager.isZenModeActive", ".show(forcingInline: true)"]))
        #expect(inOrder(try body(drag, from: "func handleMenuBarItemDragStop()"), ["isDraggingMenuBarItem = false", "itemManager.noteDragStopped()", "finishZenRestoreIfPending()"]))
        let ended = try body("Thaw/Items/Manager/MenuBarItemManager+ManualMembership.swift", from: "func noteUserMenuBarDragEnded()", to: "func noteDragStopped()")
        #expect(inOrder(ended, ["Self.dropVisibility(", "recorded: dragMembership.alwaysHiddenShownAtDrop", "dragMembership.alwaysHiddenShownAtDrop = nil", "alwaysHiddenShownAtDrop: alwaysHiddenShownAtDrop"]))
    }

    @Test("Requests let in before Zen check it again where they show: an item's reveal link, Search with text, an open")
    func requestsCheckAgain() throws {
        let reveal = try body("Thaw/App/AppDelegate+ModuleHolds.swift", from: "private func handleRevealItemRequest(", to: "private func handleReleaseItemRequest(")
        #expect(inOrder(reveal, ["revealGate.admitItemPress(", "guard !appState.menuBarManager.isZenModeActive else", "beginTemporaryItemReveal(identifier"]))
        let search = try body("Thaw/App/AppDelegate+AppRoutes.swift", from: "case let .searchPrefilled(query):", to: "default:")
        #expect(inOrder(search, ["guard !appState.menuBarManager.isZenModeActive else", "searchPanel.show(query:"]))
        let open = try body("Thaw/MenuBar/MenuBarManager+MissingItem.swift", from: "func openItem(withIdentifier", to: "func announceMissingItem(")
        #expect(inOrder(open, ["Task {", "if refusingDuringZen, zenRefusesOpen(identifier) { return }", "activate(item: item"]))
        let stop = try body("Thaw/App/AppDelegate.swift", from: "case let .stop(_, code):", to: "case .authorizedOnly:")
        #expect(!stop.contains("absoluteString"), "a refusal's log carries no query a sender chose")
    }

    @Test("The icon watcher hands the live Zen state to its decision")
    func alertWatcherForwardsZen() throws {
        let forward = try body("Thaw/Items/Capture/MenuBarItemAlertRevealWatcher.swift", from: "private func process(_ images:", to: "func process(")
        #expect(forward.contains("isZenModeActive: appState?.menuBarManager.isZenModeActive ?? false"))
    }

    @Test("A link's action, a Control Center command and the reveal intents ask the Zen table before they run")
    func triggersAskFirst() throws {
        let url = try body("Thaw/App/AppDelegate.swift", from: "private func handleURL(", to: "private func handleDumpItemsRequest")
        #expect(url.contains("case let .action(action):"))
        #expect(url.contains("performLinkAction(action)"))
        #expect(!url.contains("hotkeyAction?.perform"), "the .action arm runs the action itself")
        #expect(inOrder(try body("Thaw/App/AppDelegate+Zen.swift", from: "func performLinkAction("), ["ZenTriggerRefusal.refusesNow(.link(action)", "hotkeyAction?.perform"]))
        #expect(inOrder(try body("Thaw/App/ControlCommandObserver.swift", from: "static func dispatch("), ["ZenTriggerRefusal.refusesNow(.controlCenter(command)", "switch command {", "perform(command.action, appState)", "dispatchToggleHidden("]))
        let intents = "Thaw/App/Intents/ThawActionIntents.swift"
        #expect(inOrder(try body(intents, from: "struct ToggleHiddenSectionIntent"), ["refuseDuringZen(.toggleHidden", "HotkeyAction.toggleHiddenSection.perform"]))
        #expect(inOrder(try body(intents, from: "struct ToggleAlwaysHiddenSectionIntent"), ["refuseDuringZen(.toggleAlwaysHidden", "HotkeyAction.toggleAlwaysHiddenSection.perform"]))
        let snippet = "Thaw/App/Intents/HiddenItemsSnippetIntents.swift"
        #expect(inOrder(try body(snippet, from: "struct HiddenMenuBarItemsSnippet"), ["refuseDuringZen(.showHiddenItems", "Self.listing(in: appState)"]))
        #expect(inOrder(try body(snippet, from: "struct RevealMenuBarItemIntent"), ["refuseDuringZen(.revealItem", "admitItemPress(", "beginTemporaryItemReveal(", "show(origin: .request)"]))
        #expect(inOrder(try body(snippet, from: "struct RevealHiddenSectionIntent"), ["refuseDuringZen(.revealHiddenSection", "section.show(origin: .request)"]))
        #expect(inOrder(try body("Thaw/App/Intents/ActivateMenuBarItemIntent.swift", from: "struct ActivateMenuBarItemIntent"), [
            "ZenTriggerRefusal.itemIsShown(item.id, items: appState.itemManager.managedItems, controller: manager.sectionController)",
            "refuseDuringZen(.openItem, wouldOpen: !isShown",
            "performActivation(identifier: item.id)",
            "if manager.zenRefusesOpen(identifier) { throw ThawIntentError.zenModeIsOn }",
            "activateItem(",
        ]))
    }

    @Test("A swap request reads Zen before it asks for Touch ID or swaps")
    func swapReadsZenFirst() throws {
        let swap = try body("Thaw/MenuBar/MenuBarManager+Sections.swift", from: "func requestSwap(")
        // The swap asks through its own per-operation authorization (wringer 01#8): Zen is read before the immediate
        // authorization, the Touch ID dialog or the swap that either one starts.
        #expect(inOrder(swap, [
            "if isZenModeActive, !isSwapped {", "return requestSwapAuthorized {",
            "revealGate.immediateSwapAuthorization()", "return start(authorization)",
            "revealGate.authorizeSwap()", "_ = start(authorization)",
        ]))
    }
}
