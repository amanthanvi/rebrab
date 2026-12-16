//
//  LayoutHoldScanTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing

/// #474: every Layout move entry asks `LayoutHeldRefusal.refuses` first, before it writes the bar, registers an undo, asks
/// for Touch ID or hands the move on, pinned in the source by position, as ZenStandDownSourceScanTests does. A new caller
/// of a move in Layout's files has to be named here, as an entry or as plumbing an entry reaches.
@Suite("Layout's moves while the saved layout is held, pinned in the source")
struct LayoutHoldScanTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let check = "LayoutHeldRefusal.refuses("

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

    /// Whether every needle is in text, each after the one before it.
    private func inOrder(_ text: Substring, _ needles: [String]) -> Bool {
        var cursor = text.startIndex
        for needle in needles {
            guard let found = text[cursor...].range(of: needle) else { return false }
            cursor = found.upperBound
        }
        return true
    }

    @Test("A drop on a bar, an item's or a group handle's, is refused before Layout's drop runs")
    func barDrops() throws {
        // A drag this bar doesn't take (06#4) is left alone; one it takes is refused whole before it seats.
        let drop = try body("Thaw/Panels/LayoutBar/LayoutBarPaddingView.swift", from: "override func performDragOperation(", to: "private func performLayoutDrop(")
        #expect(inOrder(drop, ["takesDrag(from: sender.draggingSource) &&", "!refusesDropWhileLayoutHeld(sender) &&", "performLayoutDrop(sender)"]))
        let refusal = try body("Thaw/Panels/LayoutBar/LayoutBarPaddingView+LayoutHold.swift", from: "func refusesDropWhileLayoutHeld(")
        #expect(inOrder(refusal, [Self.check, "restoreAfterGroupDrop(handle)", "finishDrag(view"]))
    }

    @Test("A selection drag is refused before its token is read or taken: a bar's, the list's and a folder row's")
    func dragTokens() throws {
        let bar = "Thaw/Panels/LayoutBar/LayoutBarScrollView.swift"
        let entered = try body(bar, from: "override func draggingEntered(", to: "override func draggingUpdated(")
        #expect(inOrder(entered, [Self.check, "draggedSelection(sender, consuming: false)", "draggedIDs = ids"]))
        let dropped = try body(bar, from: "override func performDragOperation(", to: "private func selectionDragOperation(")
        #expect(inOrder(dropped, [Self.check, "draggedSelection(sender, consuming: true)", "dropDraggedItems("]))
        let list = "Thaw/Panels/LayoutDashboard/LayoutItemListActions.swift"
        let finish = try body(list, from: "static func finish(", to: "static func afterMouseUp(")
        #expect(inOrder(finish, ["editableTarget() == target", Self.check, "sessions.consume(", "await perform("]))
        let rows = try source("Thaw/Panels/LayoutDashboard/LayoutItemListRowView.swift")
        let loads = rows.components(separatedBy: "LayoutItemListDrop.load(").dropFirst()
        #expect(loads.count == 2 && loads.allSatisfy { call in call.prefix { $0 != "\n" }.contains("appState: appState") }, "each list drop passes its app state")
        let groups = try body("Thaw/Panels/LayoutDashboard/LayoutGroupNavigation.swift", from: "override func performDragOperation(", to: "private func draggedIDs(")
        #expect(inOrder(groups, ["refusesDrop?() != true", "draggedIDs(sender, consuming: true)", "perform?(ids)"]))
        let folder = try body("Thaw/Panels/LayoutDashboard/LayoutGroupNavigation.swift", from: "func refusesDropWhileLayoutHeld(", to: "/// What the pane says")
        #expect(folder.contains("refusesWhileLayoutHeld()"))
        let row = try body("Thaw/Settings/SettingsPanes/Layout/MenuBarLayoutGroupsSection.swift", from: "LayoutGroupDropTarget(", to: "navigation.add(ids, to: group)")
        #expect(row.contains("refusesDrop: { navigation.refusesDropWhileLayoutHeld(on: group) }"))
    }

    @Test("Sort, Organize, the selection's moves and the keyboard's ask first")
    func sortSelectionAndKeyboard() throws {
        let sort = try body("Thaw/Items/Manager/MenuBarItemManager+AlphabeticalOrder.swift", from: "func sortItems(", to: "OverflowOrderPolicy.commitPaneOrder(")
        #expect(sort.contains(Self.check))
        let selection = try body("Thaw/Panels/LayoutBar/LayoutSelectionActions.swift", from: "func performMove(", to: "static func recordMoveUndo(")
        #expect(inOrder(selection, [Self.check, "moveRestoringUnmoved(", "recordMoveUndo("]))
        let organize = try body("Thaw/Panels/LayoutDashboard/LayoutDashboardModel.swift", from: "static func organize(", to: "/// The profile in use")
        #expect(inOrder(organize, [Self.check, "feedback.isOrganizing = true", "await run("]), "Organize")
        let keyboard = "Thaw/Panels/LayoutBar/LayoutBarKeyboard.swift"
        let within = try body(keyboard, from: "static func moveWithinSection(", to: "static func moveAcrossSection(")
        #expect(inOrder(within, [Self.check, "applySectionOrder("]))
        let across = try body(keyboard, from: "private static func moveToSection(", to: "// MARK: Order commit")
        #expect(inOrder(across, [Self.check, "MenuBarSearchItemActions.move(", "performSectionMove("]))
    }

    @Test("Each Move to that a tile, its VoiceOver actions or Layout's hints offer asks first")
    func searchPathCallers() throws {
        for path in [
            "Thaw/Panels/LayoutBar/LayoutBarItemMenu.swift",
            "Thaw/Panels/LayoutBar/LayoutBarItemView.swift",
            "Thaw/Settings/SettingsPanes/Layout/MenuBarLayoutSettingsPane.swift",
        ] {
            // The check on the line itself, before the move, or on the line before it.
            let lines = try source(path).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.contains("MenuBarSearchItemActions.move(") {
                let asks = line.components(separatedBy: "MenuBarSearchItemActions.move(")[0].contains(Self.check)
                    || (index > 0 && lines[index - 1].contains("guard !\(Self.check)"))
                #expect(asks, "\(path):\(index + 1) moves without asking first")
            }
        }
        let folded = try body("Thaw/Settings/SettingsPanes/Layout/OutOfRoomWarning.swift", from: "return Task { @MainActor in", to: "/// The targets still folded")
        #expect(inOrder(folded, [Self.check, "stillFolded(", "MenuBarSearchItemActions.move("]))
    }

    @Test("Every move in Layout's files is an entry pinned here, or plumbing only an entry reaches")
    func everyCallerIsNamed() throws {
        let pattern = try Regex(#"MenuBarSearchItemActions\.move\(|LayoutBarKeyboard\.applySectionOrder\(|\bapplySectionOrder\(|performSectionMove\(|\.performMove\(|LayoutDropCommit\.perform\(|\.sortItems\(|selectionActions\?\.move\(|actions\.move\(|\)\.move\(to:|moveRestoringUnmoved\(|dropDraggedItems\(|LayoutItemListDrop\.(load|move)\(|navigation\.add\(|organizeNow\("#)
        let named: [String: String] = [
            "LayoutBarItemMenu.swift": "a tile's Move to (searchPathCallers)",
            "LayoutBarItemView.swift": "a tile's VoiceOver Move to and nudges (searchPathCallers, moveWithinSection)",
            "LayoutBarKeyboard.swift": "the keyboard's moves (sortSelectionAndKeyboard)",
            "LayoutSelectionActions.swift": "performMove (sortSelectionAndKeyboard)",
            "LayoutSelectionModel.swift": "the mover performMove runs",
            "LayoutBarContainer+Selection.swift": "the bars' selection menus and drags, through performMove",
            "LayoutBarScrollView.swift": "a bar's selection drop, before its token (dragTokens)",
            "LayoutItemListRowView.swift": "the list's drops, refused in finish before the token (dragTokens)",
            "MenuBarLayoutGroupsSection.swift": "a Groups row's drop, refused on a folder before the token (dragTokens)",
            "LayoutItemListActions.swift": "the Layout window's list, through performMove",
            "LayoutItemVisibility.swift": "the list's show and hide, through performMove",
            "LayoutDropCommit+Live.swift": "the batch executor's drop, which performMove and rebrab:// refuse before",
            "LayoutReorderUndo.swift": "the undo of a reorder that landed, which can't exist from a held launch",
            "LayoutSectionMoveUndo.swift": "the undo of a move that landed, which can't exist from a held launch",
            "FoldedMenuBar.swift": "Sort's menu, through sortItems (sortSelectionAndKeyboard)",
            "LayoutDashboardModel.swift": "Organize (sortSelectionAndKeyboard)",
            "MenuBarLayoutSettingsPane.swift": "the behind-the-notch hint (searchPathCallers)",
            "OutOfRoomWarning.swift": "the folded items' Move to Hidden (searchPathCallers)",
        ]
        var unnamed: [String] = []
        for folder in ["Thaw/Panels/LayoutBar", "Thaw/Panels/LayoutDashboard", "Thaw/Panels/LayoutEditor", "Thaw/Settings/SettingsPanes"] {
            let enumerator = try #require(FileManager.default.enumerator(at: Self.root.appending(path: folder), includingPropertiesForKeys: nil))
            for case let url as URL in enumerator where url.pathExtension == "swift" && named[url.lastPathComponent] == nil {
                let text = try String(contentsOf: url, encoding: .utf8)
                if text.contains(pattern) { unnamed.append(url.lastPathComponent) }
            }
        }
        #expect(unnamed.isEmpty, "Layout moves this scan doesn't name: \(unnamed)")
    }
}
