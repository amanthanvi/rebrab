//
//  GroupFolders.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Observation

/// Folder groups move members to Hidden and open them in a dedicated Thaw Bar; their Thaw-owned icons cannot hide individually.
/// Turning a folder off puts its members back where they were (FolderPriorSections, GroupFolders+PriorSections).
/// Folder state stays outside MenuBarItemGroup to preserve the section controller's layout.
@MainActor
@Observable
final class GroupFolders {
    struct Style: Equatable {
        static let defaultSymbol = "folder"

        /// Public SF Symbols legible at menu bar size, with folder-like shapes first.
        static let symbols = [
            "folder", "folder.fill", "tray.full", "archivebox", "shippingbox",
            "briefcase", "bag", "star", "heart", "bolt", "flag", "tag",
            "bookmark", "bell", "gearshape", "hammer", "paintbrush", "music.note",
            "gamecontroller", "cloud", "leaf", "circle.grid.2x2", "square.stack",
        ]

        var symbol = defaultSymbol
        /// nil draws the icon as a template, in the menu bar's own color.
        var color: NSColor?
        /// A short text or emoji drawn instead of the symbol (GRP-003), cleaned and capped by folderText(_:).
        var text: String?
        /// One of GroupFolderIcons' own pictures, by file name only, drawn instead of the text or symbol.
        var imageName: String?
    }

    /// Thaw.Proxy. excludes folder icons from new-item relocation and search.
    static nonisolated let autosavePrefix = "Thaw.Proxy.Folder."
    /// Autosave name to the folder's name, readable off the main actor for
    /// MenuBarItem.displayName.
    static nonisolated let labelsKey = "MenuBarItemGroupManager.folderLabels"
    static let foldersKey = "MenuBarItemGroupManager.folderGroups"
    static let stylesKey = "MenuBarItemGroupManager.folderStyles"

    /// The three folder stores, for health and logs.
    enum FolderStore: String, CaseIterable, Sendable {
        case list
        case styles
        case notes
    }

    @ObservationIgnored let diagLog = DiagLog(category: "GroupFolders")
    @ObservationIgnored private(set) weak var appState: AppState?
    @ObservationIgnored private(set) weak var groupManager: MenuBarItemGroupManager?
    /// The folder stores that couldn't be read in full at launch, until the user sets them aside (GroupFolders+SetAside).
    private(set) var unreadableStores: Set<FolderStore>

    /// A partially read folder store may still supply styles to the UI. Writes wait for a readable store.
    var canWrite: Bool {
        unreadableStores.isEmpty && groupManager?.loadState != .unreadable
    }

    private(set) var folderIDs: Set<UUID>
    /// Each folder's members' sections from before it (#291), saved under their own key.
    @ObservationIgnored var priorSections: FolderPriorSections
    /// Dissolves waiting for their authorization (GroupFolders+Dissolve, #300).
    @ObservationIgnored var dissolveWaits: [FolderDissolveWait] = []
    /// Reads the bar again after a folder's moves; tests count it instead.
    @ObservationIgnored var refreshCache: @MainActor (AppState) -> Void = { appState in
        Task { await appState.itemManager.cacheItemsRegardless(skipRecentMoveCheck: true) }
    }
    private var styles: [UUID: Style]
    /// Each style entry as it's stored, with what this build doesn't use (FolderStyleEntries). Kept in memory when a
    /// folder goes off, as its style is, so undoing that puts every field back.
    @ObservationIgnored private var storedStyles: [UUID: [String: Any]]
    /// The groups whose style entries were stored when they weren't folders: written back as stored while their group
    /// exists (FolderStyleEntries.store). A group turned into a folder leaves it, so its style stays for an undo.
    @ObservationIgnored private var foreignStyleIDs: Set<UUID>
    @ObservationIgnored private(set) var statusItems: [UUID: NSStatusItem] = [:]
    @ObservationIgnored private var observationTask: Task<Void, Never>?
    @ObservationIgnored private var labelsTask: Task<Void, Never>?
    /// Where folder pictures live; tests pass a scratch folder.
    @ObservationIgnored let iconDirectory: URL

    init(iconDirectory: URL = GroupFolderIcons.directory, groupManager: MenuBarItemGroupManager? = nil) {
        self.iconDirectory = iconDirectory
        self.groupManager = groupManager
        let ids = Self.loadFolderIDs()
        let styles = FolderStyleEntries.load(Defaults.store.object(forKey: Self.stylesKey))
        let notes = FolderPriorSections.load()
        folderIDs = ids.values
        self.styles = styles.styles
        storedStyles = styles.stored
        foreignStyleIDs = Set(styles.stored.keys).subtracting(ids.values)
        priorSections = notes.values
        let complete: [FolderStore: Bool] = [.list: ids.complete, .styles: styles.complete, .notes: notes.complete]
        unreadableStores = Set(FolderStore.allCases.filter { complete[$0] == false })
        // Which store, by a fixed word: nothing it holds is logged. With one of them unreadable no folder or group edit is made.
        if !ids.complete { diagLog.error("The saved folder list can't be read in full, so folder and group edits are off") }
        if !styles.complete { diagLog.error("The saved folder styles can't be read in full, so folder and group edits are off") }
        if !notes.complete { diagLog.error("The saved folder notes can't be read in full, so folder and group edits are off") }
    }

    func style(for id: UUID) -> Style {
        styles[id] ?? Style()
    }

    func setStyle(_ style: Style, for id: UUID) {
        guard canWrite else { return }
        let old = styles[id]?.imageName
        styles[id] = style == Style() ? nil : style
        persist()
        // A picture replaced or cleared is deleted unless a stored style still names it; only Rebrab's own files are
        // (GroupFolderIcons.remove).
        if let old, old != style.imageName, !referencedPictureNames().contains(old) {
            GroupFolderIcons.remove(old, in: iconDirectory)
        }
        applyStyle(to: id)
    }

    func importImage(from source: URL, for id: UUID) throws {
        guard canWrite else { return }
        var updated = style(for: id)
        updated.imageName = try GroupFolderIcons.importImage(from: source, into: iconDirectory)
        setStyle(updated, for: id)
    }

    private static func loadFolderIDs() -> (values: Set<UUID>, complete: Bool) {
        guard let saved = Defaults.store.object(forKey: foldersKey) else { return ([], true) }
        guard let entries = saved as? [Any] else { return ([], false) }
        let ids = entries.compactMap { ($0 as? String).flatMap(UUID.init(uuidString:)) }
        return (Set(ids), ids.count == entries.count)
    }

    func performSetup(with appState: AppState) {
        self.appState = appState
        groupManager = appState.itemGroupManager
        appState.itemGroupManager.folders = self
        guard appState.itemGroupManager.loadState != .unreadable else { return }
        startReconciling()
    }

    /// Setup's part that needs readable groups: unnamed pictures go, and every change to the groups is reconciled. A
    /// Set Aside of unreadable groups runs it then (GroupFolders+SetAside).
    func startReconciling() {
        guard let groupManager, observationTask == nil else { return }
        if canWrite {
            GroupFolderIcons.removeUnreferenced(keeping: referencedPictureNames(), in: iconDirectory)
        }
        observationTask = Task { @MainActor [weak self, groupManager] in
            for await _ in Observations({ groupManager.groupSet }) {
                self?.reconcile()
            }
        }
        // A folder's label names its members, so a lock or a move behind one names it again (02#2). Labels only:
        // reconcile's pruning follows the groups alone.
        labelsTask = Task { @MainActor [weak self, gate = appState?.menuBarManager.revealGate] in
            guard let gate else { return }
            for await _ in Observations({ gate.screeningRevision }).dropFirst() {
                self?.refreshFolderLabels()
            }
        }
    }

    static nonisolated func label(for tag: MenuBarItemTag) -> String? {
        guard tag.isThawOwnedNamespace, tag.title.hasPrefix(autosavePrefix) else { return nil }
        let labels = Defaults.store.dictionary(forKey: labelsKey) as? [String: String]
        return labels?[tag.title]
    }

    func isFolder(_ origin: MenuBarItemGroupOrigin) -> Bool {
        guard case let .user(id) = origin else { return false }
        return folderIDs.contains(id)
    }

    /// Marks a group a folder or not, with its icon.
    func markFolder(_ id: UUID, _ isFolder: Bool) {
        guard canWrite else { return }
        if isFolder {
            folderIDs.insert(id)
            // This build's folder from here: off, its style stays in memory for an undo rather than going with its group.
            foreignStyleIDs.remove(id)
        } else {
            folderIDs.remove(id)
        }
        persist()
        reconcile()
        diagLog.info("Group \(id.uuidString) is \(isFolder ? "now" : "no longer") a folder")
    }

    func ownsWindowID(_ windowID: CGWindowID) -> Bool {
        statusItems.values.contains { $0.button?.window?.windowServerID == windowID }
    }

    /// Whether the pointer is on a folder icon, so the panel's outside-click
    /// dismissal leaves that icon's own toggle to it.
    func iconContainsPointer() -> Bool {
        guard let itemManager = appState?.itemManager, let pointer = MouseHelpers.locationCoreGraphics else {
            return false
        }
        return statusItems.keys.contains { id in
            itemManager.barBounds(ofThawItemNamed: Self.autosaveName(for: id))?.contains(pointer) == true
        }
    }

    private func persist() {
        guard canWrite else { return }
        Defaults.store.set(folderIDs.map(\.uuidString).sorted(), forKey: Self.foldersKey)
        let entries = FolderStyleEntries.store(styles: styles, stored: storedStyles, folders: folderIDs, foreign: foreignStyleIDs)
        for id in folderIDs {
            storedStyles[id] = entries[id]
        }
        Defaults.store.set(Dictionary(uniqueKeysWithValues: entries.map { ($0.key.uuidString, $0.value) }), forKey: Self.stylesKey)
    }

    private func applyStyle(to id: UUID) {
        guard let button = statusItems[id]?.button else { return }
        button.image = OwnStatusItemSpacing.padded(Self.iconImage(for: style(for: id), in: iconDirectory))
    }

    private func pruneAbsentFolders(in groups: [MenuBarItemGroup], loadState: MenuBarItemGroupManager.LoadState) {
        guard canWrite else { return }
        let live = Set(groups.map(\.id))
        let pruned = folderIDs.subtracting(live)
        if !pruned.isEmpty {
            // Only an edit that doesn't come through the restore gets here: a profile's groups, or a launch whose stored
            // groups are absent or lost a group to their checks (#300).
            diagLog.notice("pruned \(pruned.count) folder(s): their groups are gone (load: \(loadState.logToken))")
            folderIDs.formIntersection(live)
            // As before #460, with a plain group's stored style kept while its group exists.
            forgetStyles(keeping: folderIDs.union(foreignStyleIDs.intersection(live)))
        } else if !foreignStyleIDs.isSubset(of: live) {
            // A plain group's stored style goes with its group (#460). A dissolved folder's style stays for its undo.
            forgetStyles(keeping: Set(styles.keys).union(storedStyles.keys).subtracting(foreignStyleIDs.subtracting(live)))
        }
        forgetPriorSections(keeping: live)
    }

    func reconcile() {
        guard let appState, appState.itemGroupManager.loadState != .unreadable else { return }
        let groups = appState.itemGroupManager.groupSet.groups
        pruneAbsentFolders(in: groups, loadState: appState.itemGroupManager.loadState)
        for (id, statusItem) in statusItems where !folderIDs.contains(id) {
            OwnStatusBar.remove(statusItem)
            statusItems[id] = nil
        }
        for group in groups where folderIDs.contains(group.id) && statusItems[group.id] == nil {
            _ = makeStatusItem(for: group.id)
        }
        refreshFolderLabels()
    }

    static func autosaveName(for id: UUID) -> String {
        autosavePrefix + id.uuidString
    }

    private func makeStatusItem(for id: UUID) -> NSStatusItem {
        let name = Self.autosaveName(for: id)
        // Through Defaults.store, as the spacers' are: the app's own defaults in the app, a test's scratch store in a test (#478).
        // AppKit, the only reader of these keys, reads `.standard`, which is Defaults.store in the app.
        Defaults.store.set(true, forKey: "NSStatusItem Visible \(name)")
        Defaults.store.set(true, forKey: "NSStatusItem VisibleCC \(name)")
        let statusItem = OwnStatusBar.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = name
        statusItem.button?.setAccessibilityIdentifier(name)
        statusItem.button?.identifier = NSUserInterfaceItemIdentifier(id.uuidString)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(iconClicked(_:))
        statusItems[id] = statusItem
        applyStyle(to: id)
        assertWindowTitle(name, for: id, attempt: 0)
        diagLog.info("Created the folder icon for group \(id.uuidString)")
        return statusItem
    }

    /// Without the window title the item cache tags a new icon as a generic
    /// Item-0; the button window often appears only after creation.
    private func assertWindowTitle(_ name: String, for id: UUID, attempt: Int) {
        guard let statusItem = statusItems[id] else { return }
        if let window = statusItem.button?.window {
            window.title = name
        } else if attempt < 20 {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                self?.assertWindowTitle(name, for: id, attempt: attempt + 1)
            }
        }
    }

    @objc private func iconClicked(_ sender: NSStatusBarButton) {
        guard let appState,
              let raw = sender.identifier?.rawValue,
              let id = UUID(uuidString: raw),
              let group = appState.itemGroupManager.groupSet.groups.first(where: { $0.id == id })
        else { return }
        let panel = appState.menuBarManager.thawBarPanel
        if Self.closeIfShowing(group.memberIdentifiers, panel: panel) { return }
        guard let screen = sender.window?.screen ?? NSScreen.activeMenuBarScreenOrMain else { return }
        panel.show(
            section: .hidden,
            on: screen,
            presentation: .folder,
            folderMembers: group.memberIdentifiers,
            openedFrom: appState.itemManager.barBounds(ofThawItemNamed: Self.autosaveName(for: id))
        )
    }

    /// A second click on an open folder's own icon closes it, by hand: a hold that waits behind the folder stays closed
    /// (#416). Returns whether panel showed that folder.
    static func closeIfShowing(_ members: [String], panel: ThawBarPanel) -> Bool {
        guard panel.isVisible, panel.presentation == .folder, panel.folderMemberIdentifiers == members else { return false }
        HeldSectionReveals.current?.closedByHand()
        panel.close()
        return true
    }
}

/// Which folder pictures are still named, and the styles of groups that are gone (#460): a picture any stored style
/// names, in a field this build doesn't know included, is never deleted.
extension GroupFolders {
    /// Drops the styles of groups that are gone, with their stored entries, deleting their pictures unless a style kept
    /// still names them.
    func forgetStyles(keeping ids: Set<UUID>) {
        guard canWrite else { return }
        let forgotten = Set(styles.keys).union(storedStyles.keys).subtracting(ids)
        var names = Set(forgotten.compactMap { styles[$0]?.imageName })
        for id in forgotten {
            if let entry = storedStyles[id] { names.formUnion(FolderStyleEntries.pictureNames(in: entry)) }
        }
        styles = styles.filter { ids.contains($0.key) }
        storedStyles = storedStyles.filter { ids.contains($0.key) }
        foreignStyleIDs.formIntersection(ids)
        persist()
        for name in names.subtracting(referencedPictureNames()) {
            GroupFolderIcons.remove(name, in: iconDirectory)
        }
    }

    /// Every picture a style names: in memory, and anywhere in a stored entry, fields this build doesn't know included.
    func referencedPictureNames() -> Set<String> {
        storedStyles.values.reduce(into: Set(styles.values.compactMap(\.imageName))) { $0.formUnion(FolderStyleEntries.pictureNames(in: $1)) }
    }

    /// Only once a Set Aside's copy has been read back (GroupFolders+SetAside): the folder stores are saved as read, and
    /// edits are saved again.
    func saveAsReadAfterSetAside() {
        unreadableStores = []
        persist()
    }
}

extension NSColor {
    /// #RRGGBB in sRGB, for storing a color in defaults.
    var hexString: String? {
        guard let rgb = usingColorSpace(.sRGB) else { return nil }
        let components = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
            .map { Int(($0 * 255).rounded()).clamped(to: 0 ... 255) }
        return String(format: "#%02X%02X%02X", components[0], components[1], components[2])
    }

    convenience init?(hexString: String) {
        let hex = hexString.hasPrefix("#") ? String(hexString.dropFirst()) : hexString
        guard hex.count == 6, let value = Int(hex, radix: 16) else { return nil }
        self.init(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension MenuBarItemManager {
    /// Where one of Thaw's own status items is on the bar, by autosave name. On macOS 27 its
    /// window has no real frame, so the item cache's accessibility bounds are the only measure.
    func barBounds(ofThawItemNamed autosaveName: String) -> CGRect? {
        managedItems.first { $0.tag.isThawOwnedNamespace && $0.tag.title == autosaveName }?.bounds
    }
}
