//
//  MenuBarSearchContentView.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel
import SwiftUI
import ThawUI

// MARK: - Hosting

/// Root of the hosted hierarchy. Hands the shared state down the
/// environment, which also keeps the hosting view's content type concrete.
struct MenuBarSearchRootView: View {
    let appState: AppState
    let panel: MenuBarSearchPanel

    /// The layout for this showing, carried as a value so a change of layout
    /// is a change SwiftUI can see.
    let presentation: SearchPresentation

    var body: some View {
        MenuBarSearchContentView(panel: panel, presentation: presentation)
            .environment(appState)
            .environment(appState.itemManager)
            .environment(panel.model)
            .environment(\.menuBarSearchPanel, panel)
    }
}

/// Hosts the search interface. Insets are zeroed because the chromeless
/// panel hands the content the whole frame.
final class MenuBarSearchHostingView: NSHostingView<MenuBarSearchRootView> {
    override var safeAreaInsets: NSEdgeInsets {
        NSEdgeInsets()
    }
}

// MARK: - Content

/// The field and results share the menu bar's appearance.
private struct MenuBarSearchContentView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppState.self) private var appState
    @Environment(MenuBarSearchModel.self) private var model
    @AppStorage(Defaults.Key.showSearchShortcutBar.rawValue) private var showsShortcutBar = Defaults.DefaultValue.showSearchShortcutBar

    /// Bumped to give the search field the keyboard.
    @State private var focusToken = 0
    @State private var focusTask: Task<Void, Never>?

    let panel: MenuBarSearchPanel
    let presentation: SearchPresentation

    /// Collapsed to the field alone: Compact with nothing typed. A rename
    /// keeps its row on screen.
    private var isCollapsed: Bool {
        presentation.isCollapsed(query: model.searchText) && model.renameSession == nil
    }

    var body: some View {
        let isCollapsed = isCollapsed
        let cover = isCollapsed ? nil : panel.listCover
        let look = appState.searchLauncherLook
        let pieces = PanelPieces(
            look: look,
            corners: .rounded,
            heights: SearchPanelGeometry.pieceHeights(isCollapsed: isCollapsed)
        )
        GlassEffectContainer {
            PanelSections(showsContent: !isCollapsed) {
                queryField(inlineClear: cover != .noMatches)
            } content: {
                contentArea(cover: cover)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                MenuBarSearchFooter(panel: panel)
            }
        }
        .frame(
            width: SearchPanelGeometry.fullSize.width,
            height: SearchPanelGeometry.contentSize(isCollapsed: isCollapsed).height,
            alignment: .top
        )
        .modifier(PanelLook(look: look, pieces: pieces))
        .padding(SearchPanelGeometry.margin)
        // The window is resized a moment before or after the content: the field stays at the top meanwhile.
        .frame(maxHeight: .infinity, alignment: .top)
        .disablesAnimations(when: reduceMotion)
        .onChange(of: panel.listInput, initial: true) { previous, current in
            guard let current else {
                focusTask?.cancel()
                return
            }
            if panel.updateResults(from: previous, to: current) { focusQueryField() }
        }
        .onChange(of: model.notchScopes.isSearching) { _, searching in
            if !searching, model.notchScope != nil { panel.announceResults() }
        }
        .onChange(of: model.renameSession == nil) { _, renameEnded in
            // The rename field had the keyboard, and nothing else takes it back.
            panel.placesQueryCaretAtEnd = false
            guard renameEnded, appState.navigationState.isSearchPresented else { return }
            focusQueryField(caretAtEnd: true)
        }
        .onChange(of: isCollapsed) { _, isCollapsed in
            panel.fitFrame(isCollapsed: isCollapsed)
        }
    }

    // MARK: Search field

    private func queryField(inlineClear: Bool) -> some View {
        @Bindable var model = model
        return SearchQueryField(
            prompt: model.notchScopes.prompt ?? String(localized: "Search menu bar items…", defaultValue: "Search menu bar items, apps, actions, and profiles…"),
            text: $model.searchText,
            focusToken: focusToken,
            isLoading: panel.isSearching
        ) {
            if inlineClear, !model.searchText.isEmpty, model.renameSession == nil {
                Button(action: clearQuery) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Clear Search")
                .accessibilityLabel("Clear Search")
            }
            if let scopeTitle = model.notchScopes.activeTitle {
                NotchScopeBadge(title: scopeTitle) { panel.leaveNotchScope() }
            }
            // With the shortcut bar off, ⌘K's menu opens from the field.
            if !showsShortcutBar {
                ItemActionsMenuAnchor(panel: panel)
                    .frame(width: 1, height: 1)
            }
        }
    }

    private func clearQuery() {
        model.searchText = ""
        focusQueryField()
    }

    /// A non-activating panel hands a SwiftUI field the keyboard late, hence the delay.
    /// caretAtEnd leaves the text unselected, so typing appends.
    private func focusQueryField(caretAtEnd: Bool = false) {
        focusTask?.cancel()
        focusTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled, appState.navigationState.isSearchPresented else { return }
            panel.placesQueryCaretAtEnd = caretAtEnd
            focusToken += 1
        }
    }

    // MARK: Content area

    /// The results, with whatever explains their absence laid over them. The
    /// list stays mounted: swapping it out cost the search field the keyboard.
    private func contentArea(cover: MenuBarSearchPanel.ListCover?) -> some View {
        MenuBarSearchList(panel: panel)
            .opacity(cover == nil ? 1 : 0)
            .accessibilityHidden(cover != nil)
            .overlay {
                if let cover { emptyState(for: cover) }
            }
    }

    private func emptyState(for cover: MenuBarSearchPanel.ListCover) -> ThawEmptyState {
        switch cover {
        case .needsAccess:
            return ThawEmptyState(
                systemImage: "hand.raised",
                title: "Accessibility is off",
                caption: "\(Constants.displayName) needs Accessibility to list your menu bar items.",
                actionTitle: "Grant Access",
                action: { appState.permissions.accessibility.performRequest() }
            )
        case .reading:
            return ThawEmptyState(
                systemImage: "menubar.rectangle",
                title: "Reading your menu bar…",
                isLoading: true
            )
        case .noMatches:
            if model.notchScope != nil {
                return .noScopeMatches(clear: clearQuery)
            }
            return .noSearchMatches(clear: clearQuery)
        }
    }
}
