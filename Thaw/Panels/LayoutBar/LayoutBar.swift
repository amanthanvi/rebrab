//
//  LayoutBar.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import MenuBarModel
import SwiftUI
import ThawUI

struct LayoutBar: View {
    private struct Representable: NSViewRepresentable {
        let appState: AppState
        let section: MenuBarSection.Name
        let selection: LayoutSelectionModel?
        let wrapsRows: Bool

        func makeNSView(context _: Context) -> LayoutBarScrollView {
            LayoutBarScrollView(appState: appState, section: section, selection: selection, wrapsRows: wrapsRows)
        }

        func updateNSView(_: LayoutBarScrollView, context _: Context) {
            // LayoutBarScrollView observes shared state itself; this hook needs no updates.
        }

        /// A bar that wraps is as tall as its rows at the offered width.
        func sizeThatFits(_ proposal: ProposedViewSize, nsView: LayoutBarScrollView, context _: Context) -> CGSize? {
            guard wrapsRows, let width = proposal.width, width.isFinite, width > 0 else { return nil }
            return CGSize(width: width, height: nsView.height(forWidth: width))
        }
    }

    /// Whether the bar draws its own surface.
    enum Chrome {
        /// Self-contained sampled-color card with a hairline and shadow, used in the full Layout pane.
        case card
        /// Host-supplied surface lets FoldedMenuBar stack scrolling bars in one container.
        case bare
    }

    @Environment(AppState.self) var appState
    /// The Layout or preview host, whose own Unlock opens this bar's placeholder (06#8).
    @Environment(\.revealLockPresentationID) private var presentationID
    let imageCache: MenuBarItemImageCache

    let section: MenuBarSection.Name
    var chrome: Chrome = .card
    /// The pane's selection, shared by every section's bar.
    var selection: LayoutSelectionModel?
    /// Wraps the items onto as many rows as the width needs, instead of scrolling one row.
    var wrapsRows = false

    private var backgroundShape: some InsettableShape {
        RoundedRectangle(cornerRadius: ThawRadius.card, style: .continuous)
    }

    var body: some View {
        switch chrome {
        case .card: card
        case .bare: bare
        }
    }

    @ViewBuilder private var bare: some View {
        if wrapsRows {
            mainContent
                .frame(maxWidth: .infinity)
        } else {
            mainContent
                .frame(height: LayoutBarScrollView.barHeight)
                .frame(maxWidth: .infinity)
        }
    }

    private var card: some View {
        bare
            .menuBarItemContainer(appState: appState)
            .containerShape(backgroundShape)
            .clipShape(backgroundShape)
            .contentShape([.interaction, .focusEffect], backgroundShape)
            .overlay {
                backgroundShape
                    .strokeBorder(.separator.opacity(0.5), lineWidth: 0.5)
            }
            // Match ThawGlass card depth without glass material over the sampled menu bar color.
            .thawShadow(.raised)
    }

    @ViewBuilder private var mainContent: some View {
        let gate = appState.menuBarManager.revealGate
        let alwaysHiddenEnabled = appState.settings.layout.enableAlwaysHiddenSection
        // No items, previews or drop target while a section the bar draws is locked for this host (MB-SEC-056, 06#8).
        if let covering = Self.coveringLockedSection(section: section, alwaysHiddenEnabled: alwaysHiddenEnabled, locked: gate.lockedSections(for: presentationID)) {
            let drawn = Self.drawnSections(section, alwaysHiddenEnabled: alwaysHiddenEnabled)
            LayoutBarLockedPlaceholder(section: covering, gate: gate, sections: drawn)
                // The bar it replaces lists nothing now: its items leave the selection and the editor (06#1).
                .onAppear { selection?.pruneScreened(in: drawn) }
        } else {
            // Concealed items may lack captures; keep placeholders draggable rather than hiding the interactive bar.
            Representable(appState: appState, section: section, selection: selection, wrapsRows: wrapsRows)
        }
    }

    /// The sections a bar draws: with Always Hidden switched off, Hidden's bar draws its items too, still under its lock.
    static func drawnSections(_ section: MenuBarSectionName, alwaysHiddenEnabled: Bool) -> [MenuBarSectionName] {
        section == .hidden && !alwaysHiddenEnabled ? [.hidden, .alwaysHidden] : [section]
    }

    /// The locked section whose placeholder covers the bar, if any section it draws is locked.
    static func coveringLockedSection(section: MenuBarSectionName, alwaysHiddenEnabled: Bool, locked: Set<MenuBarSectionName>) -> MenuBarSectionName? {
        drawnSections(section, alwaysHiddenEnabled: alwaysHiddenEnabled).first(where: locked.contains)
    }
}
