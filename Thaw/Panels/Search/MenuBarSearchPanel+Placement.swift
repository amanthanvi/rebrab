//
//  MenuBarSearchPanel+Placement.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

extension MenuBarSearchPanel {
    /// A full-screen app on a secondary display has no local menu bar in a shared Space.
    static func cannotReachBar(separateSpaces: Bool, primary: Bool, fullScreen: Bool) -> Bool {
        !separateSpaces && !primary && fullScreen
    }

    @objc func searchScreenChanged() {
        guard let appState, appState.navigationState.isSearchPresented, let screen else { return }
        let unreachable = Self.cannotReachBar(
            separateSpaces: NSScreen.screensHaveSeparateSpaces,
            primary: screen == NSScreen.screens.first,
            fullScreen: appState.activeSpace.isFullscreen
        )
        guard model.isBarUnreachable != unreachable else { return }
        model.isBarUnreachable = unreachable
        if unreachable {
            model.spotlight.dismiss()
        } else {
            model.spotlight.present(identifier: model.highlightedItemIdentity)
        }
    }

    /// Hosts this showing's view and gives the panel its frame on screen. Only this and fitFrame(isCollapsed:) size
    /// the panel: as the content view the hosting view could resize it after layout too, and the two could
    /// disagree until AppKit gave up the constraint pass (the M1 gate's HUD), so it sits inside PanelContent.
    func place(_ rootView: MenuBarSearchRootView, on screen: NSScreen) {
        // Reuse the hosting view, since a new SwiftUI graph per show
        // accumulates (see ThawBarHostingView.update).
        if let hostingView {
            hostingView.rootView = rootView
        } else {
            let host = MenuBarSearchHostingView(rootView: rootView)
            contentView = PanelContent(hosting: host)
            hostingView = host
        }
        // Only Where you left it lets the panel be dragged by its glass; the drag is saved in panelMoved(_:).
        isMovableByWindowBackground = placement == .saved
        setPlacedFrame(frame(isCollapsed: rootView.presentation.isCollapsed(query: model.searchText), on: screen))
    }

    /// Resizes the window for the panel collapsing to its field or opening,
    /// keeping the field where it is.
    func fitFrame(isCollapsed: Bool) {
        guard screen != nil else {
            return
        }
        setPlacedFrame(SearchPanelGeometry.resized(frame, isCollapsed: isCollapsed), display: true)
    }

    /// The frame for this showing's placement on screen.
    func frame(isCollapsed: Bool, on screen: NSScreen) -> CGRect {
        SearchPanelGeometry.frame(
            isCollapsed: isCollapsed,
            placement: placement,
            on: SearchPanelDisplay(screen),
            pointer: NSEvent.mouseLocation,
            saved: Self.savedPosition
        )
    }

    /// The screen this showing opens on, as SearchPanelGeometry.openingDisplayIndex picks it, else the main one.
    var openingScreen: NSScreen? {
        let screens = NSScreen.screens
        let index = SearchPanelGeometry.openingDisplayIndex(
            placement: placement,
            pointer: NSEvent.mouseLocation,
            saved: Self.savedPosition,
            in: screens.map(SearchPanelDisplay.init)
        )
        return index.map { screens[$0] } ?? NSScreen.main
    }

    /// Where the panel was last dragged, if it has been.
    static var savedPosition: SearchPanelSavedPosition? {
        Defaults.dictionary(forKey: .menuBarSearchSavedPosition).flatMap(SearchPanelSavedPosition.init(stored:))
    }

    private func setPlacedFrame(_ frame: CGRect, display: Bool = false) {
        placedFrame = frame
        setFrame(frame, display: display)
    }

    /// Saves where the user dragged the panel, for Where you left it. The panel's own placing isn't a drag.
    @objc func panelMoved(_: Notification) {
        guard placement == .saved, isVisible, frame != placedFrame, let screen,
              let position = SearchPanelGeometry.savedPosition(for: frame, on: SearchPanelDisplay(screen))
        else {
            return
        }
        placedFrame = frame
        Defaults.set(position.stored, forKey: .menuBarSearchSavedPosition)
    }
}

extension SearchPanelDisplay {
    init(_ screen: NSScreen) {
        self.init(
            uuid: Bridging.getDisplayUUIDString(for: screen.displayID),
            frame: screen.frame,
            visibleFrame: screen.visibleFrame
        )
    }
}
