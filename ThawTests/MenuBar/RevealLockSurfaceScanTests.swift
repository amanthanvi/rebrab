//
//  RevealLockSurfaceScanTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing

/// MB-SEC-056, wringer 01#5, 06#1, 06#3, 02#2: every list, editor, label and notice reads the screened inventory
/// (`DisplayedItemInventory.screenedCache`, `LayoutDisplayedItems.screenedItems`) or screens what it read itself. The
/// surfaces are windows, popovers, menus and Settings panes, which no test may put on a screen, so the reads are pinned in
/// the source: a new unscreened read anywhere under these folders, or one more in a file allowed some, fails here, and so
/// does an allowance a file no longer uses.
@Suite("Reveal lock: lists read the screened inventory, pinned in the source")
struct RevealLockSurfaceScanTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Walked whole, every `.swift` file below them.
    static let folders = [
        "Thaw/Panels", "Thaw/Settings/SettingsPanes", "Thaw/App/Intents", "Thaw/Notch", "Thaw/Input/Hotkeys",
        "Thaw/Settings/Process/Features", "Thaw/Items/Spacers", "Thaw/UI",
    ]

    /// Read one by one, outside those folders.
    static let namedFiles = [
        "Thaw/Items/Capture/RevealCapturePrewarm.swift",
        "Thaw/Items/Capture/MenuBarItemImageCache+HiddenItemCapture.swift",
        "Thaw/Items/Capture/MenuBarItemImageCache+Recapture.swift",
        "Thaw/Items/Capture/MenuBarItemImageCache+CaptureRevealLock.swift",
    ]

    /// Every file in this folder whose name starts so.
    static let namedPrefix = (folder: "Thaw/System", name: "SettingsURIHandler")

    /// A read of the inventory as it is, whatever reads it: the raw cache, one item of it by tag or window, its tags, the
    /// published listing, or the facade's own unscreened forms.
    static let forbidden = [
        #"\.itemCache\b"#,
        #"\.managedItems\b"#,
        #"\bmanagedItem\(with"#,
        #"\.(managedItemTags|itemsNotShownOnBarTags)\b"#,
        #"\bpublishedListing\("#,
        #"\bDisplayedItemInventory\.cache\("#,
        #"\bLayoutDisplayedItems\.(items|editorItems)\("#,
    ]

    /// Each file allowed unscreened reads: exactly how many, and why each is safe. Kept to the count, so a new read in an
    /// allowed file fails as a new file would, and a read taken away must take its allowance with it.
    static let allowed: [String: (count: Int, reason: String)] = [
        // The facade itself, and lists that read it or screen what they read.
        "Thaw/Panels/LayoutEditor/LayoutDisplayedItems.swift": (3, "the facade: screenedItems wraps these"),
        "Thaw/Panels/LayoutDashboard/LayoutItemList.swift": (1, "editorItems from DisplayedItemInventory.screenedCache"),
        "Thaw/Panels/LayoutBar/LayoutSelectionGrouping.swift": (2, "an edit's members; names and refusals for the selection's host"),
        "Thaw/Panels/LayoutBar/LayoutBarContainer+RevealLock.swift": (1, "groupEditItems, a menu's members; it names and refuses for the host"),
        "Thaw/Panels/LayoutDashboard/LayoutItemEditor.swift": (1, "the group row's members; its name and menu screen for the host"),
        "Thaw/Panels/LayoutDashboard/LayoutItemListRowView.swift": (1, "a row menu's members; the menu names and refuses for the host"),
        "Thaw/Panels/Search/MenuBarSearchPanel.swift": (2, "cachedItem, which drops an item behind a lock"),
        "Thaw/Panels/LayoutBar/LayoutAppSiblings.swift": (1, "of(_:in:) reads the cache it is given; listed passes screenedCache"),
        "Thaw/Panels/Search/MenuBarSearchRecents.swift": (1, "resolve(in:) reads the screened inventory the model passes"),
        "Thaw/Items/Spacers/GroupFolders+Labels.swift": (2, "folderName and shownName name only members isScreened lets through"),
        "Thaw/Input/Hotkeys/HotkeyOwnerNames.swift": (1, "item names, screened by the isScreened it carries"),
        "Thaw/Settings/SettingsPanes/HotkeysSettingsPane.swift": (2, "an .onChange key, and rows rebuildRows screens"),
        "Thaw/Settings/SettingsPanes/Advanced/AlertRevealItemList.swift": (1, "rows() drops screened rows"),
        "Thaw/Settings/SettingsPanes/Layout/MenuBarLayoutGroupsSection.swift": (2, "an .onChange key and live items; memberName and the badge screen"),
        "Thaw/Settings/SettingsPanes/Layout/OutOfRoomWarning.swift": (4, "unlockedItems and isScreened screen the names and moves"),
        "Thaw/Settings/SettingsPanes/Layout/MenuBarLayoutSettingsPane.swift": (5, "two occupancy reads and their .onChange key, unlockedItems for the notch hint, a Little Snitch check"),
        "Thaw/Settings/SettingsPanes/Profiles/ProfilePreviewView.swift": (1, "pictures by key; the rows screen with isScreened"),
        "Thaw/Settings/SettingsPanes/Profiles/ProfileChangesSection.swift": (1, "an .onChange key for those pictures"),
        "Thaw/App/Intents/ListMenuBarItemsIntent.swift": (3, "a not-ready check; listedItems with unlockedItems"),
        "Thaw/App/Intents/ActivateMenuBarItemIntent.swift": (2, "suggestions screened by unlockedItems; a Zen shown check"),
        "Thaw/System/SettingsURIHandler+Launcher.swift": (1, "launcherItems with unlockedItems"),
        "Thaw/Notch/UnderTheNotch/NotchSuiteController+UnderTheNotch.swift": (3, "a presence read and a move; rows screen with isScreened"),
        // Structural invalidation: what is read is thrown away, the views read the screened inventory.
        "Thaw/Panels/LayoutBar/LayoutBarContainer.swift": (1, "Observations key; rebuildViews reads screenedItems"),
        "Thaw/Panels/LayoutDashboard/LayoutItemListPane.swift": (1, "observation read; the list reads screenedCache"),
        "Thaw/Panels/Search/MenuBarSearchPanel+Results.swift": (1, "a change key. relistResults reads screenedCache"),
        // Moves read the full inventory: a lock refuses them at the commit (RevealGate.allowsMove), not by hiding items.
        "Thaw/Panels/LayoutBar/LayoutBarPaddingView.swift": (7, "drop and move sources, the spacer and Visible geometry"),
        "Thaw/Panels/LayoutBar/LayoutBarPaddingView+CrossSectionDrop.swift": (2, "a cross-section drop's source"),
        "Thaw/Panels/LayoutBar/LayoutBarPaddingView+SpacerDrop.swift": (1, "a spacer drop's members"),
        "Thaw/Panels/LayoutEditor/LayoutDropCommit+Live.swift": (1, "a drop commit's source"),
        "Thaw/Panels/LayoutDashboard/LayoutGroupNavigation.swift": (1, "a list group drop's section items"),
        "Thaw/Panels/LayoutBar/LayoutSectionMoveUndo.swift": (3, "an undone or redone move's items, by tag"),
        "Thaw/Panels/LayoutBar/LayoutSelectionActions.swift": (2, "alert-reveal IDs; a refusal's name, screened for the host"),
        "Thaw/Panels/Search/MenuBarSearchItemActions.swift": (2, "a move's landing and a menu's order, names screened"),
        "Thaw/Panels/Search/MenuBarSearchItemActions+Moving.swift": (2, "a move's source and its apps' keys, used only to withhold a doubtful success"),
        "Thaw/Items/Spacers/GroupFolders+PriorSections.swift": (2, "a folder's moves and their absent siblings"),
        "Thaw/Items/Spacers/GroupFolders+Setting.swift": (1, "a folder's joining siblings"),
        "Thaw/Items/Spacers/GroupFolders+Transaction.swift": (1, "a folder transaction's plan"),
        // Geometry, counts and the bar's own control item: nothing named.
        "Thaw/Panels/Appearance/MenuBarOverlayPanel.swift": (2, "overlay geometry"),
        "Thaw/Panels/ControlItemPanel/ControlItemPanel.swift": (1, "the control item's frame"),
        "Thaw/Items/Spacers/OverflowSpacer.swift": (1, "a log of the spacer's own state"),
        "Thaw/Settings/SettingsPanes/CaptureInspectorSection.swift": (1, "a count"),
        "Thaw/Settings/SettingsPanes/Layout/HidingMethodSection.swift": (1, "a count of apps"),
        "Thaw/Settings/SettingsPanes/Tools/MacOSChecklistSection.swift": (1, "bundle IDs for a checklist"),
        "Thaw/Settings/SettingsPanes/Layout/LayoutBarsLoading.swift": (1, "a log's count"),
        "Thaw/Panels/ArrivalPrompt/ArrivalPrompt.swift": (1, "a new item's own placement question (MB-SEC-042)"),
        // The settings process's trusted mirror: the app's inventory as it is, which every view there screens.
        "Thaw/Settings/Process/Features/SettingsLink+Items.swift": (3, "the items relay"),
        "Thaw/Settings/Process/Features/SettingsLink+ItemsMirror.swift": (1, "the mirror's write"),
        "Thaw/Settings/Process/Features/SettingsLink+Hotkeys.swift": (2, "IDs given a hotkey; the mirror follows items"),
        // The Rebrab Bar: its listing is screened for the panel's host where it's built (`ThawBarItems.items`), and a
        // relock closes a panel showing a locked section or a folder with a locked member.
        "Thaw/Panels/ThawBar/ThawBar.swift": (2, "the control item's frame; a hiding experiment's refresh, which names nothing"),
        "Thaw/Panels/ThawBar/ThawBarItems.swift": (2, "published IDs, which only keep the listing to what was published"),
        "Thaw/Panels/ThawBar/ThawBarItems+Listing.swift": (3, "geometry's tags; a folder's members and the listing, which items screens for the host"),
        "Thaw/Panels/ThawBar/ThawBarKeyboardFocus+View.swift": (1, "whether an item opens at its frame"),
        "Thaw/Panels/ThawBar/ThawBarContentView.swift": (1, "a log's count"),
        // The capture pipeline: Capture Hidden Items' prewarm reads the screened inventory, and its batches are screened
        // again before the screenshot and before they publish (`MenuBarItemImageCache+CaptureRevealLock`).
        "Thaw/Items/Capture/MenuBarItemImageCache+Recapture.swift": (3, "whether a section has items; tags to keep captures and volatility by"),
    ]

    /// The source with comments and string literals blanked, lines kept, so neither a doc comment nor a log line counts. The
    /// code inside a string's `\( … )` is kept, nested strings blanked in turn, so a read made there counts. A raw string
    /// (`#"…"#`) isn't understood: its quotes and any `\(` in it are read as a plain string's. That can count more, or
    /// less: an odd number of quotes inside one hides the rest of its line. No walked file has a raw string today.
    static func stripped(_ source: String) -> String {
        var stripper = Stripper(source: Array(source))
        stripper.code(closingInterpolation: false)
        return stripper.out
    }

    private struct Stripper {
        let source: [Character]
        var index = 0
        var out = ""

        func at(_ prefix: String) -> Bool {
            var next = index
            for character in prefix {
                guard next < source.count, source[next] == character else { return false }
                next += 1
            }
            return true
        }

        /// Copies code to the end or, inside an interpolation, through the `)` that closes it.
        mutating func code(closingInterpolation: Bool) {
            var depth = 0
            while index < source.count {
                if at("//") {
                    while index < source.count, source[index] != "\n" { index += 1 }
                } else if at("/*") {
                    var nesting = 0
                    repeat {
                        if at("/*") || at("*/") {
                            nesting += at("/*") ? 1 : -1
                            index += 2
                        } else {
                            if source[index] == "\n" { out.append("\n") }
                            index += 1
                        }
                    } while nesting > 0 && index < source.count
                } else if at("\"") {
                    string()
                } else {
                    let character = source[index]
                    index += 1
                    if closingInterpolation, character == "(" { depth += 1 }
                    if closingInterpolation, character == ")" {
                        if depth == 0 {
                            out.append(")")
                            return
                        }
                        depth -= 1
                    }
                    out.append(character)
                }
            }
        }

        /// Blanks a string literal, single- or multi-line, keeping its line breaks and its interpolations' code.
        mutating func string() {
            let quote = at("\"\"\"") ? "\"\"\"" : "\""
            index += quote.count
            out.append("\"\"")
            while index < source.count, !at(quote) {
                if quote == "\"", source[index] == "\n" { return }
                if at("\\(") {
                    index += 2
                    out.append("(")
                    code(closingInterpolation: true)
                    continue
                }
                // An escape is skipped whole; a line it continues still counts as a line.
                if source[index] == "\\" { index += 1 }
                if index < source.count {
                    if source[index] == "\n" { out.append("\n") }
                    index += 1
                }
            }
            index += quote.count
        }
    }

    /// How many unscreened reads source makes, outside its comments and strings.
    static func violations(in source: String) throws -> Int {
        let code = stripped(source)
        return try forbidden.reduce(0) { total, pattern in
            // ASCII word boundaries: Unicode's keep `a.itemCache.managedItems` one word.
            try total + code.matches(of: Regex(pattern).wordBoundaryKind(.simple)).count
        }
    }

    /// Every file the scan reads, by path from the root.
    private static func scannedFiles() throws -> [String] {
        let manager = FileManager.default
        var paths: [String] = []
        for folder in folders {
            let url = root.appending(path: folder)
            let enumerator = try #require(manager.enumerator(at: url, includingPropertiesForKeys: nil), "\(folder) exists")
            for case let file as URL in enumerator where file.pathExtension == "swift" {
                paths.append(String(file.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1)))
            }
        }
        for file in namedFiles {
            #expect(manager.fileExists(atPath: root.appending(path: file).path), "\(file) exists")
            paths.append(file)
        }
        let system = try manager.contentsOfDirectory(atPath: root.appending(path: namedPrefix.folder).path)
            .filter { $0.hasPrefix(namedPrefix.name) && $0.hasSuffix(".swift") }
        #expect(!system.isEmpty, "the settings URI handler's files exist")
        paths += system.map { "\(namedPrefix.folder)/\($0)" }
        return Array(Set(paths)).sorted()
    }

    @Test("Every list, editor and label reads the screened inventory, but the reads allowed by count")
    func everyReadIsScreenedOrAllowed() throws {
        let files = try Self.scannedFiles()
        #expect(files.count > 300, "the walk reached the folders (\(files.count) files)")
        var found: [String: Int] = [:]
        for file in files {
            let count = try Self.violations(in: String(contentsOf: Self.root.appending(path: file), encoding: .utf8))
            if count > 0 { found[file] = count }
        }
        for (file, count) in found.sorted(by: { $0.key < $1.key }) {
            let allowance = Self.allowed[file]
            #expect(allowance != nil, "\(file) reads the inventory unscreened \(count) time(s): read DisplayedItemInventory.screenedCache or LayoutDisplayedItems.screenedItems")
            if let allowance {
                #expect(count == allowance.count, "\(file) reads the inventory unscreened \(count) time(s), allowed \(allowance.count) (\(allowance.reason))")
            }
        }
        for file in Self.allowed.keys.sorted() where found[file] == nil {
            Issue.record("\(file) is allowed reads it no longer makes: take its allowance out")
        }
    }

    @Test("The scan counts each unscreened read, whatever reads it, and none of the screened facade, comments or strings")
    func scanCountsWhatItShould() throws {
        #expect(try Self.violations(in: "let a = manager.itemCache") == 1)
        #expect(try Self.violations(in: "let a = itemManager?.managedItems ?? []") == 1)
        #expect(try Self.violations(in: "for item in cache.managedItems(for: .hidden) {}") == 1)
        #expect(try Self.violations(in: "let l = itemManager.publishedListing(hider: h)") == 1)
        #expect(try Self.violations(in: "let c = DisplayedItemInventory.cache(appState: appState)") == 1)
        #expect(try Self.violations(in: "let i = LayoutDisplayedItems.items(in: .visible, appState: appState)") == 1)
        #expect(try Self.violations(in: "let i = LayoutDisplayedItems.editorItems(in: .visible, from: c, appState: appState)") == 1)
        #expect(try Self.violations(in: "a.itemCache.managedItems") == 2, "each read counts")

        #expect(try Self.violations(in: "let i = itemManager.managedItem(withTag: tag)?.displayName") == 1)
        #expect(try Self.violations(in: "let i = itemManager.managedItem(withWindowID: id)") == 1)
        #expect(try Self.violations(in: ".onChange(of: itemManager.managedItemTags) {}") == 1)
        #expect(try Self.violations(in: "let n = itemManager.itemsNotShownOnBarTags") == 1)

        #expect(try Self.violations(in: "let c = DisplayedItemInventory.screenedCache(appState: appState, presentationID: id)") == 0)
        #expect(try Self.violations(in: "let i = LayoutDisplayedItems.screenedItems(in: .visible, appState: appState, presentationID: id)") == 0)
        #expect(try Self.violations(in: "let c = x.itemCacheRevision; let m = x.managedItemsByTag") == 0, "whole names only")
        #expect(try Self.violations(in: "// reads manager.itemCache\n/* and cache.managedItems /* nested */ too */") == 0)
        #expect(try Self.violations(in: #"log("itemCache.managedItems is \(n)")"#) == 0)
        #expect(try Self.violations(in: "let s = \"\"\"\n  manager.itemCache\n  \"\"\"\nlet t = manager.itemCache") == 1, "after a multi-line string")
        #expect(Self.stripped("a // b\nc /* d\ne */ f \"g\\\"h\" i").split(separator: "\n").count == 3, "lines are kept")
    }

    @Test("The scan counts a read made inside a string's interpolation, however nested, and keeps the lines")
    func scanCountsReadsInsideInterpolations() throws {
        #expect(try Self.violations(in: #"Text("\(appState.itemManager.managedItems.first?.displayName ?? "")")"#) == 1)
        #expect(try Self.violations(in: #"log("count: \(manager.itemCache.count)")"#) == 1)
        #expect(try Self.violations(in: #"let s = "\(f("itemCache.managedItems")) \(g(h(1)), a.managedItems)""#) == 1, "nested strings and parentheses")
        #expect(try Self.violations(in: "log(\"\"\"\n  a \\(m.itemCache) \\\n  b\n  \"\"\")\nlet t = manager.itemCache") == 2, "in a multi-line string")
        #expect(Self.stripped("let s = \"\"\"\n  a \\\n  \\(x)\n  \"\"\"\nend").split(separator: "\n", omittingEmptySubsequences: false).count == 5, "a continued line still counts")
    }
}
