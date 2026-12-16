//
//  SettingsSearchAnchor.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

extension View {
    /// Marks the row a settings search result opens: search scrolls it into
    /// view and flashes it. id is the result's SearchEntry id.
    func settingsSearchAnchor(_ id: String) -> some View {
        modifier(SettingsSearchAnchor(id: id))
    }
}

/// The row's scroll id and its flash.
private struct SettingsSearchAnchor: ViewModifier {
    /// Optional: rows are also hosted outside Settings, where there is nothing to flash.
    @Environment(AppState.self) private var appState: AppState?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHighlighted = false

    let id: String

    func body(content: Content) -> some View {
        content
            .id(id)
            .background {
                RoundedRectangle(cornerRadius: ThawRadius.control, style: .continuous)
                    .fill(Color.accentColor.opacity(isHighlighted ? SettingsSearchFlash.opacity : 0))
                    .padding(-SettingsSearchFlash.outset)
                    .allowsHitTesting(false)
            }
            .onChange(of: appState?.navigationState.highlightedSettingsRow, initial: true) { _, row in
                guard row == id else { return }
                flash()
            }
    }

    private func flash() {
        withAnimation(SettingsSearchFlash.animation(reduceMotion: reduceMotion, appearing: true)) {
            isHighlighted = true
        }
        Task { @MainActor in
            try? await Task.sleep(for: SettingsSearchFlash.duration)
            withAnimation(SettingsSearchFlash.animation(reduceMotion: reduceMotion, appearing: false)) {
                isHighlighted = false
            }
            if appState?.navigationState.highlightedSettingsRow == id {
                appState?.navigationState.highlightedSettingsRow = nil
            }
        }
    }
}

/// How a found row flashes: a short accent wash that fades, or simply shows
/// and hides under Reduce Motion.
enum SettingsSearchFlash {
    static let opacity = 0.18
    static let outset: CGFloat = 6
    static let duration = Duration.milliseconds(1400)

    static func animation(reduceMotion: Bool, appearing: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        return appearing ? .easeOut(duration: 0.15) : .easeInOut(duration: 0.6)
    }
}

/// Scrolls a search result's row into view once its page and tab have
/// switched, then hands it the flash and reads it to VoiceOver.
struct SettingsSearchScroller: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let navigationState: AppNavigationState
    /// The search whose results, while they show, hold the detail column: a request waits them out.
    let searchModel: SearchModel?
    @State private var disarm = SettingsSearchDisarm()

    init(navigationState: AppNavigationState, searchModel: SearchModel? = nil) {
        self.navigationState = navigationState
        self.searchModel = searchModel
    }

    /// The page and its tab render a beat after the selection changes.
    private static let settle = Duration.milliseconds(150)

    private var isShowingResults: Bool {
        !(searchModel?.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    /// Whether a row request is spent now: when it's still the request and no search results show, which would take the
    /// scroll. While they show it waits, and goes once they're gone (GRP-010's Edit Spacer…).
    static func spends(_ row: String, requested: String?, showingResults: Bool) -> Bool {
        requested == row && !showingResults
    }

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            // Initial too: a request made as Settings opens, as a spacer tile's Edit Spacer… makes, is there before this is.
            content
                .onChange(of: navigationState.requestedSettingsRow, initial: true) { _, row in
                    guard let row else { return }
                    reveal(row, with: proxy)
                }
                .onChange(of: isShowingResults) { _, showing in
                    guard !showing, let row = navigationState.requestedSettingsRow else { return }
                    reveal(row, with: proxy)
                }
        }
    }

    private func reveal(_ row: String, with proxy: ScrollViewProxy) {
        // The child keeps the request for the handoff. Only the window
        // that actually hosts the pane should spend it and announce it.
        let pane = navigationState.settingsNavigationIdentifier.rawValue
        if SettingsProcessApp.isRequested, !SettingsProcessRoute.ownProcessPanes.contains(pane) { return }
        Task { @MainActor in
            try? await Task.sleep(for: Self.settle)
            guard Self.spends(row, requested: navigationState.requestedSettingsRow, showingResults: isShowingResults) else { return }
            navigationState.requestedSettingsRow = nil
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                proxy.scrollTo(row, anchor: .center)
            }
            navigationState.highlightedSettingsRow = row
            if NSWorkspace.shared.isVoiceOverEnabled, let entry = SearchIndex.entry(withID: row) {
                AccessibilityAnnouncements.post(String(localized: entry.titleKey))
            }
            // A row that never rendered can't disarm the highlight itself, and would flash whenever it later appears.
            disarm.schedule(row, on: navigationState)
        }
    }
}

/// Clears a search jump's highlight once its flash is over. A newer jump cancels the pending
/// clear, so jumping to the same row again keeps its whole flash.
@MainActor
final class SettingsSearchDisarm {
    private var pending: Task<Void, Never>?

    func schedule(_ row: String, on navigationState: AppNavigationState, after delay: Duration = SettingsSearchFlash.duration) {
        pending?.cancel()
        pending = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, navigationState.highlightedSettingsRow == row else { return }
            navigationState.highlightedSettingsRow = nil
        }
    }
}
