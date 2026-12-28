//
//  RevealLockPresentationHostScanTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing

/// MB-SEC-056, wringer 06#8: every Layout and Rebrab Bar preview host registers its own presentation, every view that
/// draws a locked section reads that host's ID, and every Layout bar edit runs in it. The hosts are windows, popovers
/// and Settings panes, which no test may put on a screen, so this is pinned in the source: a new host, a host that stops
/// registering, or a read that drops the ID fails here.
@Suite("Reveal lock presentation hosts, pinned in the source", .serialized, .scratchDefaults)
struct RevealLockPresentationHostScanTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func source(_ path: String) throws -> String {
        try String(contentsOf: Self.root.appending(path: path), encoding: .utf8)
    }

    /// The text of path from start up to end (or the file's end).
    private func body(_ path: String, from start: String, to end: String? = nil) throws -> Substring {
        let text = try source(path)
        let from = try #require(text.range(of: start), "\(path) has \(start)")
        let rest = text[from.lowerBound...]
        guard let end, let stop = rest.dropFirst(start.count).range(of: end) else { return rest }
        return rest[..<stop.lowerBound]
    }

    /// Every Swift file under Thaw/, by path from the root, read once for all the types mounts(of:in:) looks for.
    private func thawSources() throws -> [String: String] {
        // FileManager can return /private/var for a checkout reached through /var.
        // Compare paths in the same namespace before removing the root prefix.
        let prefix = Self.root.resolvingSymlinksInPath().path + "/"
        let thaw = Self.root.appending(path: "Thaw")
        let enumerator = try #require(FileManager.default.enumerator(at: thaw, includingPropertiesForKeys: nil))
        var sources: [String: String] = [:]
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let path = url.resolvingSymlinksInPath().path
            try #require(path.hasPrefix(prefix))
            sources[String(path.dropFirst(prefix.count))] = try String(contentsOf: url, encoding: .utf8)
        }
        return sources
    }

    /// The sources that construct a view named type.
    private func mounts(of type: String, in sources: [String: String]) throws -> Set<String> {
        let pattern = try Regex("(^|[^A-Za-z0-9_.])\(type)\\(")
        // The plain search rules out nearly every file before the regex runs line by line.
        return Set(sources.filter { _, text in
            text.contains("\(type)(") && text.split(separator: "\n").contains {
                !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") && $0.contains(pattern)
            }
        }.keys)
    }

    @Test("Every Layout bar and preview host registers its own presentation, and nothing else mounts one")
    func everyLayoutBarHostInjectsPresentation() throws {
        // Where each view that can draw a locked section is mounted. A new mount needs a host or to sit inside one.
        let expected: [String: Set<String>] = [
            "MenuBarLayoutSettingsPane": ["Thaw/Settings/SettingsView.swift", "Thaw/Panels/LayoutBar/MenuBarLayoutEditorPanel.swift"],
            "LayoutDashboardView": ["Thaw/Panels/LayoutDashboard/LayoutDashboardWindow.swift"],
            "LayoutBarsSection": ["Thaw/Settings/SettingsPanes/Layout/MenuBarLayoutSettingsPane.swift", "Thaw/Panels/LayoutDashboard/LayoutDashboardView.swift"],
            "FoldedMenuBar": ["Thaw/Settings/SettingsPanes/SimpleModeSettingsPane.swift", "Thaw/Settings/SettingsPanes/Layout/LayoutBarsSection.swift"],
            "LayoutBar": ["Thaw/Settings/SettingsPanes/FoldedMenuBar.swift"],
            "LayoutItemListPane": ["Thaw/Panels/LayoutDashboard/LayoutDashboardView.swift"],
            "ThawBarPreview": ["Thaw/Settings/SettingsPanes/Displays/ThawBarSettingsPane.swift"],
            "LayoutBarLockedPlaceholder": ["Thaw/Panels/LayoutBar/LayoutBar.swift", "Thaw/Settings/SettingsPanes/Displays/ThawBarPreview.swift"],
        ]
        let sources = try thawSources()
        for (type, files) in expected {
            #expect(try mounts(of: type, in: sources) == files, "\(type) is mounted only where a presentation host covers it")
        }

        // The five hosts.
        #expect(try source("Thaw/Settings/SettingsView.swift")
            .contains("MenuBarLayoutSettingsPane(itemManager: appState.itemManager).revealLockPresentation(appState.menuBarManager.revealGate)"))
        // On the page, as SettingsView's is, not on a row a lazy list can unload while the page stays open.
        let host = ".revealLockPresentation(appState.menuBarManager.revealGate)"
        let simple = "Thaw/Settings/SettingsPanes/SimpleModeSettingsPane.swift"
        #expect(try body(simple, from: "    var body: some View {", to: "// MARK: Preview").contains("\n        \(host)\n    }"),
                "Simple Mode's page is a host")
        #expect(try source(simple).components(separatedBy: host).count == 2, "once")
        let barPane = "Thaw/Settings/SettingsPanes/Displays/ThawBarSettingsPane.swift"
        #expect(try body(barPane, from: "    var body: some View {", to: "// MARK: - Display choice").contains("\n        \(host)\n    }"),
                "the Rebrab Bar preview's page is a host")
        #expect(try source(barPane).components(separatedBy: host).count == 2, "once")
        #expect(try !body(barPane, from: "ThawBarPreview(", to: "SettingsPaneTabs(").contains(host), "not on the preview's row")
        let dashboard = "Thaw/Panels/LayoutDashboard/LayoutDashboardWindow.swift"
        let show = try body(dashboard, from: "func show(appState:", to: "func close()")
        #expect(show.contains("revealGate.presentationOpened(presentationID)"), "the Layout window opens its presentation as it's made")
        #expect(show.contains(".environment(\\.revealLockPresentationID, presentationID)"))
        #expect(show.contains("model.selection.presentationID = presentationID"))
        #expect(try body(dashboard, from: "func windowWillClose(", to: "\n}\n").contains("revealGate.presentationClosed(presentationID)"))
        let panel = "Thaw/Panels/LayoutBar/MenuBarLayoutEditorPanel.swift"
        let make = try body(panel, from: "private func makePopover(", to: "return popover")
        #expect(make.contains("revealGate.presentationOpened(presentationID)"), "the Layout popover opens its presentation as it's made")
        #expect(make.contains(".environment(\\.revealLockPresentationID, presentationID)"))
        #expect(try body(panel, from: "private func closePopover()", to: "private func endPresentation()").contains("endPresentation()"))
        let didClose = try body(panel, from: "func popoverDidClose(", to: "anchor.hide()")
        #expect(didClose.contains("endPresentation()"), "every close ends it, not only SwiftUI's disappear")
        #expect(didClose.contains("guard Self.closeEndsPanel(closing: notification.object as? NSPopover, current: popover) else { return }\n"),
                "but an earlier popover's late close ends neither the next one's presentation nor its monitors")
        #expect(try body(panel, from: "private func endPresentation()", to: "// MARK: NSPopoverDelegate").contains("revealGate.presentationClosed(presentationID)"))
        #expect(try !source(panel).contains(".revealLockPresentation("), "the popover registers itself, once")
    }

    @Test("Every view that draws a locked section reads its host's ID, and the placeholder's Unlock needs one")
    func lockedSectionReadersUseTheirHost() throws {
        let layoutBar = try source("Thaw/Panels/LayoutBar/LayoutBar.swift")
        #expect(layoutBar.contains("locked: gate.lockedSections(for: presentationID)"))
        #expect(!layoutBar.contains("gate.lockedSections)"))
        let preview = try source("Thaw/Settings/SettingsPanes/Displays/ThawBarPreview.swift")
        #expect(preview.contains("lockedSections(revealing: shownSection, for: presentationID)"))
        #expect(preview.contains("editing: displayID, presentationID: presentationID)"))
        #expect(!preview.contains(".revealLockPresentation("), "the preview reads the host its pane makes, not one inside itself")
        #expect(try source("Thaw/Panels/ThawBar/ThawBarItems+Listing.swift").contains("gate.lockedSections(revealing: section, for: presentationID)"))
        #expect(try source("Thaw/Panels/LayoutDashboard/LayoutItemListPane.swift").contains("shownScope, presentationID: presentationID)"))
        #expect(try source("Thaw/Panels/LayoutDashboard/LayoutItemList.swift").contains("DisplayedItemInventory.screenedCache(appState: appState, presentationID: presentationID)"))
        #expect(try source("Thaw/Settings/SettingsPanes/FoldedMenuBar.swift").contains("selection.presentationID = presentationID"))
        let placeholder = try source("Thaw/Panels/LayoutBar/LayoutBarLockedPlaceholder.swift")
        #expect(placeholder.contains(".disabled(gate.isAsking || !gate.presentations.isOpen(presentationID))"))
        #expect(placeholder.contains("Self.unlock(sections ?? [section], gate: gate, presentationID: presentationID)"))
        #expect(placeholder.contains(".environment(\\.revealLockPresentationID, id)"))
        let drift = try source("Thaw/Settings/SettingsPanes/Layout/UntitledDriftNotice.swift")
        #expect(drift.contains("let rows = Self.rows(appState.layoutFeedback.untitledDrift, gate: appState.menuBarManager.revealGate)"))
        #expect(drift.contains("_ = gate.screeningRevision\n        let named = "), "the drift notice is worked out again on a screening change (#501)")
        #expect(drift.contains("ForEach(rows.named) { app in") && drift.components(separatedBy: "untitledDrift").count == 2, "it draws only what rows names")
        let folded = try body("Thaw/Settings/SettingsPanes/Layout/UntitledDriftNotice.swift", from: "if rows.screened {", to: "\n                }\n")
        #expect(!folded.contains("action"), "the pill that names no app offers no action")
    }

    /// Code alone: comments and string literals blanked.
    private func code(_ path: String) throws -> String {
        try RevealLockSurfaceScanTests.stripped(source(path))
    }

    /// The files under Thaw/ that call name, by file name, with how often; its definitions don't count.
    private func callers(of name: String) throws -> [String: Int] {
        let enumerator = try #require(FileManager.default.enumerator(at: Self.root.appending(path: "Thaw"), includingPropertiesForKeys: nil))
        var found: [String: Int] = [:]
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let calls = RevealLockSurfaceScanTests.stripped(try String(contentsOf: url, encoding: .utf8))
                .replacingOccurrences(of: "func \(name)(", with: "").components(separatedBy: "\(name)(").count - 1
            if calls > 0 { found[url.lastPathComponent] = calls }
        }
        return found
    }

    /// #499: the host travels from the press to every check, the result is shown and spoken only for the opening pressed, and
    /// only the plan and Capture's own batch read the lease, which one place mints.
    @Test("Capture carries its host to every check, reports only for the opening pressed, and has one minter (#499)")
    func captureCarriesItsHost() throws {
        let button = try code("Thaw/Settings/SettingsPanes/Layout/HiddenItemCaptureButton.swift")
        #expect(button.contains("let host = RevealGate.CaptureHost.pressing(presentationID, in: gate)"))
        #expect(try code("Thaw/Items/Capture/MenuBarItemImageCache+HiddenItemCapture.swift").contains("concealedPrewarm(host: host).captureHiddenItems("))
        let lock = "Thaw/Items/Capture/MenuBarItemImageCache+CaptureRevealLock.swift"
        let prewarm = try body(lock, from: "func concealedPrewarm(host:", to: "private func capturableItems(")
        #expect(prewarm.contains("&& self.appState?.menuBarManager.revealGate.isPressing(host) == true"), "M37")
        #expect(prewarm.contains("displayID: displayID, scale: scale, host: host"))
        #expect(try code(lock).contains("sources.mayReveal = { mayReveal() && gate.isPressing(target.host) }"))
        #expect(try code("Thaw/Items/Capture/MenuBarItemImageCache+Recapture.swift").contains("admittedDisplayID: admittedDisplayID, scale: scale, host: host)"), "M36")

        let task = try #require(button.range(of: "Task {").map { button[$0.lowerBound...] }?.components(separatedBy: "\n        }\n").first)
        let steps = ["await appState.imageCache.captureHiddenItems(retakingAll: retakingAll, host: host)", "guard gate.isPressing(host) else { return }",
                     "Self.message(\n                for: outcome,", "result = message", "AccessibilityAnnouncements.post(message)"]
        let at = steps.map { task.range(of: $0)?.lowerBound }
        #expect(!at.contains(nil) && at.compactMap(\.self) == at.compactMap(\.self).sorted(), "the opening is checked before either sink (M48): \(task)")
        #expect(task.contains("lockedNow: RevealCapturePrewarm.hasLockedSection(gate, for: presentationID),"), "the task asks for its host")
        #expect(task.contains("isScreened: { gate.isScreened($0, for: presentationID) }"), "M58")
        #expect(task.components(separatedBy: "return").count == 2, "one return, the opening's (M54)")
        #expect(!["if let outcome", "guard let outcome", "outcome == nil", "outcome != nil"].contains(where: task.contains), "a nil result still speaks")
        #expect(button.components(separatedBy: "AccessibilityAnnouncements.post(").count == 2)
        let rescreen = try #require(button.range(of: ".onChange(of: appState.menuBarManager.revealGate.screeningRevision) {")
            .map { button[$0.lowerBound...] }?.components(separatedBy: "\n        }\n").first, "the handler observes the screening (M59)")
        #expect(rescreen.contains("result = Self.message(for: last, lockedNow: RevealCapturePrewarm.hasLockedSection(gate, for: presentationID), isScreened: { gate.isScreened($0, for: presentationID) })"), "M55")

        #expect(try callers(of: "isCaptureLeased") == [
            "AppSectionControlContext.swift": 1, "RebrabSectionController+RevealLock.swift": 2,
            "MenuBarItemImageCache+CaptureRevealLock.swift": 1, "RevealGate+CaptureLease.swift": 1,
        ], "only the plan and Capture's own batch read the lease (M52)")
        #expect(try callers(of: "beginCaptureLease") == ["MenuBarItemImageCache+CaptureRevealLock.swift": 1], "one minter (M51)")
        #expect(try callers(of: "presentations.store") == ["RevealGate+CaptureLease.swift": 1], "stored only by the mint")
        #expect(try body("Thaw/MenuBar/RevealGate+CaptureLease.swift", from: "func beginCaptureLease(", to: "func endCaptureLease(").contains("presentations.store(lease)"))
    }

    @Test("The Layout window editor's group controls are disabled as the selection menu's entries are (#502)")
    func editorGroupControlsAskWhatTheMenuAsks() throws {
        let editor = try body("Thaw/Panels/LayoutDashboard/LayoutItemEditor.swift", from: "private struct LayoutSelectionGroupingSection", to: "\n}\n")
        for check in [".disabled(!grouping.mayGroup)", ".disabled(!grouping.mayMakeFolder(appState.groupFolders))", ".disabled(!grouping.mayAdd(to: group))"] {
            #expect(editor.contains(check), "\(check)")
        }
    }

    @Test("Every Layout bar edit runs in its host's scope, automatic work drops it, and only the move check reads it")
    func layoutEditsRunInTheirHostsScope() throws {
        #expect(try body("Thaw/Panels/LayoutBar/LayoutBarPaddingView.swift", from: "override func performDragOperation(", to: "private func performLayoutDrop(")
            .contains("RevealLockPresentationScope.run(in: self)"), "a drop on a bar")
        let keyboard = "Thaw/Panels/LayoutBar/LayoutBarKeyboard.swift"
        #expect(try body(keyboard, from: "override func keyDown(", to: "override func performKeyEquivalent(")
            .contains("RevealLockPresentationScope.run(in: self, { LayoutBarKeyboard.handleKeyDown(event, in: self) })"), "a key on a tile")
        #expect(try body(keyboard, from: "override func performKeyEquivalent(", to: "override func drawFocusRingMask(")
            .contains("RevealLockPresentationScope.run(in: self, { LayoutBarKeyboard.handleKeyEquivalent(event, in: self) })"))
        let itemView = "Thaw/Panels/LayoutBar/LayoutBarItemView.swift"
        let showMenu = try body(itemView, from: "private func showItemMenu(", to: "private func configureObservations(")
        #expect(showMenu.contains("RevealLockPresentationScope.track(menu, in: self) { _ = $0.popUp("), "a tile's menu: each action in its host")
        #expect(!showMenu.contains("RevealLockPresentationScope.run("), "and its tracking in none")
        let voiceOver = try body(itemView, from: "var actions: [NSAccessibilityCustomAction] = [", to: "setAccessibilityCustomActions(actions)")
        #expect(voiceOver.contains("RevealLockPresentationScope.run(in: self) { LayoutBarKeyboard.moveWithinSection(self, direction: .left) }"))
        #expect(voiceOver.contains("RevealLockPresentationScope.run(in: self) { LayoutBarKeyboard.moveWithinSection(self, direction: .right) }"))
        #expect(voiceOver.contains("RevealLockPresentationScope.run(in: self) { MenuBarSearchItemActions.move(item, to: name,"), "VoiceOver's Move to")
        #expect(try body("Thaw/Panels/LayoutBar/LayoutSelectionActions.swift", from: "func performMove(", to: "static func recordMoveUndo(")
            .contains("RevealLockPresentationScope.$activeID.withValue(selection.presentationID)"), "a selection's move, from a bar, the list or a menu")
        #expect(try body("Thaw/Items/Manager/ExplicitLayoutEdit.swift", from: "static func automaticTask(", to: "static func task(")
            .contains("RevealLockPresentationScope.$activeID.withValue(nil)"))

        let thaw = Self.root.appending(path: "Thaw")
        let enumerator = try #require(FileManager.default.enumerator(at: thaw, includingPropertiesForKeys: nil))
        var readers: Set<String> = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            if try String(contentsOf: url, encoding: .utf8).contains("RevealLockPresentationScope.activeID") {
                readers.insert(url.lastPathComponent)
            }
        }
        #expect(readers == ["RevealGate+MoveCapability.swift"], "the host scope widens the move check alone")
    }

    @Test("The gate's global reads never consult a presentation's grant")
    func globalReadsNeverConsultPresentationGrants() throws {
        let types = "Thaw/MenuBar/RevealGate+Types.swift"
        #expect(try !body(types, from: "func isLocked(_ section: MenuBarSectionName) -> Bool {", to: "\n    }\n").contains("presentations"))
        #expect(try !body(types, from: "var lockedSections: Set<MenuBarSectionName> {", to: "\n    }\n").contains("presentations"))
        let lists = "Thaw/MenuBar/RevealGate+Lists.swift"
        #expect(try !body(lists, from: "func isScreened(_ identifier: String) -> Bool {", to: "\n    }\n").contains("presentations"))
        #expect(try !body(lists, from: "func immediateSwapAuthorization()", to: "func authorizeSwap()").contains("presentations"))
        let press = "Thaw/MenuBar/RevealGate+PressAuthorization.swift"
        #expect(try !body(press, from: "func syncCommitState() {", to: "func syncLayoutAssignment()").contains("presentations"))
        #expect(try !body(press, from: "func needsItemGrant(_ identifier: String) -> Bool {", to: "\n    }\n").contains("presentations"))
        let installs = try body("Thaw/MenuBar/RevealGate.swift", from: "func installSectionGrants(", to: "\n    }\n")
        #expect(!installs.contains("presentation"), "a presentation's grant never lands among the global grants")
    }
}
