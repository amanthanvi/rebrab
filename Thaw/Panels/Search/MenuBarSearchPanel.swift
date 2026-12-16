//
//  MenuBarSearchPanel.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AsyncAlgorithms
import Combine
import MenuBarModel
import Observation
import SwiftUI
import ThawCapture
import ThawUI

extension EnvironmentValues {
    @Entry var menuBarSearchPanel: MenuBarSearchPanel?
}

/// The menu bar search, drawn as Floe's launcher. Closes on losing key, an
/// outside click, or a space or display change.
final class MenuBarSearchPanel: NSPanel {
    private static nonisolated let diagLog = DiagLog(category: "MenuBarSearchPanel")

    /// The layout of this showing, adopted in show(query:presentation:). Keyboard tests set it
    /// to exercise the compact faces without showing the panel.
    var presentation: SearchPresentation = .extended

    /// Where this showing opens, adopted in show(query:presentation:); the sizing tests keep the default.
    var placement: SearchPanelPlacement = .centered

    /// The frame the panel last gave itself, so a move to anywhere else is the user's drag.
    var placedFrame: CGRect?

    private(set) weak var appState: AppState?

    private var cancellables = Set<AnyCancellable>()
    private var sessionObservers = [SystemSessionEnd.Observation]()

    /// A click right after a move is that move's tail, not a dismissal.
    private var moveActivity: MoveOperationTracker?

    let model = MenuBarSearchModel()

    /// The apps search can open.
    let appCatalog = SearchAppCatalog()

    var activationState = SearchPanelActivationState()
    var activationEnvironment = SearchPanelActivationEnvironment()
    var itemActionsTracking: [SearchItemActionsTracking] = []
    private let windowNotifications: NotificationCenter

    /// Refreshes the item pictures after the panel shows; cancelled on close.
    private var pictureRefresh: Task<Void, Never>?
    private var listingChanges: AnyCancellable?

    /// The actions button the actions menu hangs from. Weak because the
    /// hosting view owns it.
    weak var itemActionsAnchor: NSView?

    /// While the actions menu tracks, outside clicks and losing key must not
    /// dismiss the panel from under it.
    var isPresentingItemActions: Bool {
        guard let showing = activationState.showing else { return false }
        return itemActionsTracking.contains { $0.showing == showing }
    }

    /// Every face has the action bar, so its "Remember last search" applies to all.
    private var keepsQuery: Bool {
        Defaults.bool(forKey: .rememberSearchQuery)
    }

    private lazy var outsideClickMonitor = EventMonitor.universal(for: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
        guard let self, let appState, event.window !== self, !isPresentingItemActions else {
            return event
        }
        if moveActivity?.occurred(within: .seconds(1)) != true {
            close()
        }
        return event
    }

    /// The panel's keys; see handleKeyDown(_:).
    private lazy var shortcutMonitor = EventMonitor.universal(for: [.keyDown, .flagsChanged]) { [weak self] event in
        Self.monitoredKey(event, panel: self)
    }

    /// Set before the query field is refocused after a rename, so it gets
    /// the insertion point at the end rather than all its text selected.
    var placesQueryCaretAtEnd = false

    /// The search's hosting view, kept across showings and held inside a plain content view; set only by
    /// place(_:on:).
    var hostingView: MenuBarSearchHostingView?

    override var canBecomeKey: Bool {
        true
    }

    init(windowNotifications: NotificationCenter = .default) {
        self.windowNotifications = windowNotifications
        super.init(
            contentRect: .zero,
            styleMask: [
                .titled, .fullSizeContentView, .nonactivatingPanel,
                .utilityWindow,
            ],
            backing: .buffered,
            defer: false
        )
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = false
        animationBehavior = .none
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [
            .fullScreenAuxiliary, .ignoresCycle, .moveToActiveSpace,
        ]
        // The glass draws its own depth inside the margin SearchPanelGeometry
        // leaves; AppKit's shadow would outline the window's square corners.
        hasShadow = false
        backgroundColor = .clear
        isOpaque = false
        windowNotifications.addObserver(
            self,
            selector: #selector(panelResignedKey),
            name: NSWindow.didResignKeyNotification,
            object: self
        )
        windowNotifications.addObserver(
            self,
            selector: #selector(panelMoved),
            name: NSWindow.didMoveNotification,
            object: self
        )
        windowNotifications.addObserver(
            self,
            selector: #selector(searchScreenChanged),
            name: NSWindow.didChangeScreenNotification,
            object: self
        )
    }

    isolated deinit {
        sessionObservers.forEach { $0.cancel() }
        windowNotifications.removeObserver(self)
    }

    @objc private func panelResignedKey(_: Notification) {
        // Only the popup owned by the current showing can defer its key resignation.
        guard !isPresentingItemActions else {
            return
        }
        close()
    }

    func performSetup(
        with appState: AppState,
        displayInvalidations: some Publisher<Void, Never>,
        workspaceNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter,
        distributedNotifications: NotificationCenter = DistributedNotificationCenter.default()
    ) {
        self.appState = appState
        moveActivity = appState.itemManager.moveActivity
        model.notchScopes.providers = { [weak appState] in appState?.notchSuite.searchProviders ?? [] }
        sessionObservers.forEach { $0.cancel() }
        sessionObservers = SystemSessionEnd.observe(workspace: workspaceNotifications, distributed: distributedNotifications) { [weak self] _ in
            guard let self else { return }
            activationState.environmentChanged()
            if self.appState?.navigationState.isSearchPresented == true { close() }
        }

        NSApp.publisher(for: \.effectiveAppearance)
            .sink { [weak self] appearance in self?.appearance = appearance }
            .store(in: &cancellables)

        // A display change closes at the posting, while the frame still belongs to its display.
        DisplayEnvironment.spaceOrDisplayChanges(merging: displayInvalidations, center: workspaceNotifications)
            .sink { [weak self] in
                self?.activationState.environmentChanged()
                self?.close()
            }
            .store(in: &cancellables)
    }

    /// By window when the row knew one, otherwise by tag. Nil for an item behind a lock now: Search neither lists nor
    /// renames nor moves one, even in the turn before its list is screened again (MB-SEC-056, 06#3).
    private func cachedItem(withTag tag: MenuBarItemTag, windowID: CGWindowID?) -> MenuBarItem? {
        guard let appState else {
            return nil
        }
        let itemManager = appState.itemManager
        let item = if let windowID { itemManager.managedItem(withWindowID: windowID) } else { itemManager.managedItem(withTag: tag) }
        return item.flatMap { appState.menuBarManager.revealGate.isScreened($0.uniqueIdentifier) ? nil : $0 }
    }

    /// The item a search list row stands for, if it is still in the cache.
    func cachedItem(for selection: MenuBarSearchModel.ItemID) -> MenuBarItem? {
        guard let tag = selection.tag else {
            return nil
        }
        return cachedItem(withTag: tag, windowID: selection.windowID)
    }

    // MARK: Item actions

    /// The item the highlighted row stands for, if it is still in the cache.
    var selectedItem: MenuBarItem? {
        guard let selection = model.selection else {
            return nil
        }
        return cachedItem(for: selection)
    }

    /// ⌘1 to ⌘3. A disabled section's number does nothing rather than
    /// renumbering the others.
    func moveSelection(toDestinationAt index: Int) {
        guard let appState, let item = selectedItem else {
            return
        }
        let destinations = MenuBarSearchItemActions.moveDestinations(appState: appState)
        guard destinations.indices.contains(index), let section = destinations[index] else {
            return
        }
        MenuBarSearchItemActions.move(item, to: section, appState: appState, recordsUndo: true)
    }

    // MARK: Rename

    func beginRenamingSelection() {
        guard let selection = model.selection, let tag = selection.tag, let item = cachedItem(for: selection) else {
            return
        }
        model.renameSession = .init(tag: tag, windowID: selection.windowID, draft: item.customName ?? "")
    }

    /// An all-whitespace draft removes the custom name.
    func commitRename() {
        guard let session = model.renameSession else {
            return
        }
        model.renameSession = nil

        guard let item = cachedItem(withTag: session.tag, windowID: session.windowID) else {
            Self.diagLog.error("Cannot save custom name, no matching item")
            return
        }
        Self.diagLog.debug("Saving custom name for tag: \(session.tag)")

        var names = Defaults.dictionary(forKey: .menuBarItemCustomNames) as? [String: String] ?? [:]
        let newName = session.draft.trimmingCharacters(in: .whitespaces)
        if newName.isEmpty {
            names.removeValue(forKey: item.uniqueIdentifier)
        } else {
            names[item.uniqueIdentifier] = newName
        }
        Defaults.set(names, forKey: .menuBarItemCustomNames)
        // The results rank by names captured with their inventory; rebuild it.
        model.invalidateCandidates()
        relistResults()
    }

    // MARK: Presentation

    /// What the field holds as the panel opens: the text a link asked for, even when that is none, else
    /// the last query if Remember last search is on, else nothing.
    static func startingText(query: String?, keepsQuery: Bool, current: String) -> String {
        query ?? (keepsQuery ? current : "")
    }

    /// Whether the command rows may be listed and run: the same condition that lets the item list show.
    /// Without Accessibility, or before the bar is read, an empty state covers the rows, so nothing
    /// they stand for may run unseen.
    var canRunCommands: Bool {
        !model.isBarUnreachable && model.isAccessibilityTrusted() && appState?.itemManager.hasNoManagedItems == false && !ScreenLock.isLocked
    }

    /// Presents the panel where the Opens setting says: by default across the screen under the pointer.
    ///
    /// query opens it with that text in the field, as a rebrab://search link asks; nil keeps or clears
    /// the field as the Remember last search switch says. layout overrides the saved layout for this
    /// showing only.
    func show(query: String? = nil, presentation layout: SearchPresentation? = nil) {
        guard let appState, !ScreenLock.isLocked else {
            return
        }
        placement = appState.settings.visibility.menuBarSearchPlacement
        guard let screen = openingScreen else {
            Self.diagLog.error("Missing screen for the search panel")
            return
        }
        presentation = layout ?? appState.settings.visibility.menuBarSearchPresentation
        let showing = activationState.beginShowing(pasteTarget: activationEnvironment.frontmostTarget())

        // A link can replace an open search. Never hand its prefill to an entered scope.
        if model.notchScope != nil { model.dismiss(rememberQuery: false) }
        model.searchText = Self.startingText(query: query, keepsQuery: keepsQuery, current: model.searchText)
        // Browsing items, typing one letter or using a scope never asks for installed apps.
        model.commandSource = { [weak self, weak appState] in
            guard let self, let appState else { return [] }
            appCatalog.refreshIfStale()
            return SearchCommandRunner.commands(appState: appState, apps: appCatalog.apps)
        }
        listingChanges = appState.menuBarManager.sectionController.listingChanges.sink { [weak model] in
            model?.listingRevision &+= 1
        }
        appState.navigationState.isSearchPresented = true

        place(MenuBarSearchRootView(appState: appState, panel: self, presentation: presentation), on: screen)
        guard activationState.showing == showing else { return }
        searchScreenChanged()
        activationEnvironment.presentWindow(self)
        guard activationState.showing == showing else { return }
        // Rows may arrive before or after the window gets the keyboard.
        if !model.isBarUnreachable { model.spotlight.present(identifier: model.highlightedItemIdentity) }

        outsideClickMonitor.start()
        shortcutMonitor.start()

        // Off the opening path, so the panel shows at once and rows fill in.
        pictureRefresh?.cancel()
        guard !model.isBarUnreachable else { return }
        pictureRefresh = Task { [weak appState] in
            guard let appState, !Task.isCancelled else { return }
            await appState.itemManager.cacheItemsIfNeeded()
            guard !Task.isCancelled else { return }
            await appState.imageCache.recaptureIfWarranted()
        }
    }

    func toggle() {
        if isVisible {
            close()
        } else {
            show()
        }
    }

    override func close() {
        activationState.endShowing()
        pictureRefresh?.cancel()
        pictureRefresh = nil
        listingChanges = nil
        appState?.navigationState.isSearchPresented = false
        model.dismiss(rememberQuery: keepsQuery)
        super.close()
        // Hosting view retained deliberately; show() repoints it.
        outsideClickMonitor.stop()
        shortcutMonitor.stop()
        MemoryReclaimer.scheduleRelief(reason: "search panel closed")
    }

    /// Escape backs out one layer at a time: a notch scope, then rename, then query, then panel.
    override func cancelOperation(_: Any?) {
        guard !leaveNotchScope() else { return }
        if model.renameSession != nil {
            model.renameSession = nil
        } else if model.searchText != "", !keepsQuery {
            model.searchText = ""
        } else {
            close()
        }
    }
}

extension AppState {
    /// The sections search groups items under: every one that is turned on.
    var searchSections: [MenuBarSection.Name] {
        MenuBarSection.Name.allCases.filter { menuBarManager.section(withName: $0)?.isEnabled ?? true }
    }
}
